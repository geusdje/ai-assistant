# ai-assistant on AWS: CodePipeline -> CodeBuild -> CodeDeploy to an auto scaling
# EC2 group behind a load balancer, reading a PostgreSQL + pgvector database (RDS).
# Run from this folder: terraform init / plan / apply / destroy

terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random" # generates the database password
      version = "~> 3.0"
    }
  }

  # State is kept in S3 (bucket created once by hand); the lock file stops two runs at once
  backend "s3" {
    bucket                   = "ai-assistant-tfstate-665651551684"
    key                      = "ai-assistant.tfstate"
    region                   = "us-east-2"
    use_lockfile             = true
    shared_credentials_files = ["../.secrets/aws-credentials"]
    profile                  = "ai-assistant"
  }
}

# Credentials come from the git-ignored .secrets folder (run terraform from this infra folder)
provider "aws" {
  region                   = "us-east-2"
  shared_credentials_files = ["../.secrets/aws-credentials"]
  profile                  = "ai-assistant"
}

# ---------- 0. System image: latest Amazon Linux 2023 ----------
data "aws_ami" "al2023" {
  owners      = ["amazon"]
  most_recent = true

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-kernel-*-x86_64"]
  }
}

# ---------- 1. Network: one VPC, two public and two private subnets in different AZs ----------
data "aws_availability_zones" "available" {
  state = "available"
}

resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_hostnames = true
  tags                 = { Name = "ai-assistant" }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
}

resource "aws_subnet" "a" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.1.0/24"
  availability_zone       = data.aws_availability_zones.available.names[0]
  map_public_ip_on_launch = true
}

resource "aws_subnet" "b" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.2.0/24"
  availability_zone       = data.aws_availability_zones.available.names[1]
  map_public_ip_on_launch = true
}

# Send all internet-bound traffic through the internet gateway
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }
}

resource "aws_route_table_association" "a" {
  subnet_id      = aws_subnet.a.id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table_association" "b" {
  subnet_id      = aws_subnet.b.id
  route_table_id = aws_route_table.public.id
}

# Two private subnets for the database (RDS needs two AZs). They use the VPC's default route
# table, which only routes inside the VPC: nothing on the internet can reach them
resource "aws_subnet" "private_a" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = "10.0.11.0/24"
  availability_zone = data.aws_availability_zones.available.names[0]
}

resource "aws_subnet" "private_b" {
  vpc_id            = aws_vpc.main.id
  cidr_block        = "10.0.12.0/24"
  availability_zone = data.aws_availability_zones.available.names[1]
}

# ---------- 2. Firewalls ----------
resource "aws_security_group" "alb" {
  name        = "ai-assistant-alb"
  description = "Load balancer - HTTP from anywhere"
  vpc_id      = aws_vpc.main.id

  ingress {
    protocol    = "tcp"
    from_port   = 80
    to_port     = 80
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    protocol    = "-1"
    from_port   = 0
    to_port     = 0
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_security_group" "instance" {
  name        = "ai-assistant-instance"
  description = "Instances - HTTP from the load balancer only, no SSH"
  vpc_id      = aws_vpc.main.id

  ingress {
    protocol        = "tcp"
    from_port       = 80
    to_port         = 80
    security_groups = [aws_security_group.alb.id]
  }

  # Outbound is needed to install Docker and pull images (Terraform doesn't add it by default)
  egress {
    protocol    = "-1"
    from_port   = 0
    to_port     = 0
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_security_group" "db" {
  name        = "ai-assistant-db"
  description = "Database - PostgreSQL from the instances only"
  vpc_id      = aws_vpc.main.id

  ingress {
    protocol        = "tcp"
    from_port       = 5432
    to_port         = 5432
    security_groups = [aws_security_group.instance.id]
  }
  # No egress: the database only answers connections, it never opens its own
}

# ---------- 3. Storage: Docker images and pipeline files ----------
resource "aws_ecr_repository" "app" {
  name         = "ai-assistant" # must match ECR_REPO in buildspec.yml
  force_delete = true
}

resource "aws_ecr_lifecycle_policy" "app" {
  repository = aws_ecr_repository.app.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep the last 10 images"
      selection    = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 10 }
      action       = { type = "expire" }
    }]
  })
}

resource "aws_s3_bucket" "artifacts" {
  bucket_prefix = "ai-assistant-artifacts-"
  force_destroy = true
}

# ---------- 4. Permissions (IAM roles instead of SSH keys) ----------
# EC2 instances: pull images, read deploy bundles and app settings, shell via Session Manager
resource "aws_iam_role" "instance" {
  name = "ai-assistant-instance"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ec2.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy_attachment" "instance_ecr" {
  role       = aws_iam_role.instance.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
}

resource "aws_iam_role_policy_attachment" "instance_ssm" {
  role       = aws_iam_role.instance.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "instance" {
  role = aws_iam_role.instance.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:Get*", "s3:List*"]
        Resource = [aws_s3_bucket.artifacts.arn, "${aws_s3_bucket.artifacts.arn}/*"]
      },
      {
        # scripts/start.sh reads every /ai-assistant/... parameter (section 5) into the container
        Effect   = "Allow"
        Action   = "ssm:GetParametersByPath"
        Resource = "arn:aws:ssm:us-east-2:665651551684:parameter/ai-assistant*"
      },
    ]
  })
}

resource "aws_iam_instance_profile" "instance" {
  name = "ai-assistant-instance"
  role = aws_iam_role.instance.name
}

# CodeDeploy: manage the auto scaling group and the load balancer
resource "aws_iam_role" "codedeploy" {
  name = "ai-assistant-codedeploy"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "codedeploy.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy_attachment" "codedeploy" {
  role       = aws_iam_role.codedeploy.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AWSCodeDeployRole"
}

resource "aws_iam_role_policy" "codedeploy" {
  role = aws_iam_role.codedeploy.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      # The group launches instances from a launch template
      { Effect = "Allow", Action = ["ec2:RunInstances", "ec2:CreateTags"], Resource = "*" },
      { Effect = "Allow", Action = "iam:PassRole", Resource = aws_iam_role.instance.arn },
    ]
  })
}

# CodeBuild: write logs, read/write pipeline files, push images
resource "aws_iam_role" "codebuild" {
  name = "ai-assistant-codebuild"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "codebuild.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy" "codebuild" {
  role = aws_iam_role.codebuild.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "*"
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:GetObjectVersion", "s3:PutObject", "s3:GetBucketAcl", "s3:GetBucketLocation"]
        Resource = [aws_s3_bucket.artifacts.arn, "${aws_s3_bucket.artifacts.arn}/*"]
      },
      { Effect = "Allow", Action = "ecr:GetAuthorizationToken", Resource = "*" },
      {
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability",
          "ecr:InitiateLayerUpload",
          "ecr:UploadLayerPart",
          "ecr:CompleteLayerUpload",
          "ecr:PutImage",
          "ecr:BatchGetImage",
          "ecr:GetDownloadUrlForLayer",
        ]
        Resource = aws_ecr_repository.app.arn
      },
    ]
  })
}

# CodePipeline: use the GitHub connection, start builds and deployments
resource "aws_iam_role" "pipeline" {
  name = "ai-assistant-pipeline"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "codepipeline.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy" "pipeline" {
  role = aws_iam_role.pipeline.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:GetObjectVersion", "s3:PutObject", "s3:GetBucketVersioning", "s3:GetBucketAcl", "s3:GetBucketLocation"]
        Resource = [aws_s3_bucket.artifacts.arn, "${aws_s3_bucket.artifacts.arn}/*"]
      },
      {
        Effect   = "Allow"
        Action   = ["codestar-connections:UseConnection", "codeconnections:UseConnection"]
        Resource = aws_codestarconnections_connection.github.arn
      },
      {
        Effect   = "Allow"
        Action   = ["codebuild:StartBuild", "codebuild:BatchGetBuilds"]
        Resource = [aws_codebuild_project.app.arn, aws_codebuild_project.check.arn]
      },
      {
        Effect = "Allow"
        Action = [
          "codedeploy:CreateDeployment",
          "codedeploy:GetApplication",
          "codedeploy:GetApplicationRevision",
          "codedeploy:GetDeployment",
          "codedeploy:GetDeploymentConfig",
          "codedeploy:RegisterApplicationRevision",
        ]
        Resource = "*"
      },
    ]
  })
}

# ---------- 5. Database and app settings ----------
# PostgreSQL + pgvector in the private subnets. The ingestion repo (ai-assistant-ingest) creates the
# extension and the table (its schema.sql) and writes the rows; the app only reads them
resource "random_password" "db" {
  length  = 32
  special = false # it goes inside DATABASE_URL, so letters and digits only
}

resource "aws_db_subnet_group" "db" {
  name       = "ai-assistant"
  subnet_ids = [aws_subnet.private_a.id, aws_subnet.private_b.id]
}

resource "aws_db_instance" "db" {
  identifier             = "ai-assistant"
  engine                 = "postgres"
  engine_version         = "17"           # same major version as the local pgvector/pgvector:pg17
  instance_class         = "db.t4g.micro" # the only size the free plan offers
  allocated_storage      = 20
  storage_encrypted      = true
  db_name                = "ai_assistant"
  username               = "app"
  password               = random_password.db.result
  db_subnet_group_name   = aws_db_subnet_group.db.name
  vpc_security_group_ids = [aws_security_group.db.id]
  publicly_accessible    = false
  apply_immediately      = true
  skip_final_snapshot    = true # destroy deletes the data too: run the ingestion again to refill it
}

# App settings, read by scripts/start.sh at every deploy: /ai-assistant/NAME becomes NAME in the container.
# LLM_API_KEY is the one setting not made here: create it once by hand (SecureString), so the key
# never lands in this file or the Terraform state, and survives a destroy
resource "aws_ssm_parameter" "database_url" {
  name  = "/ai-assistant/DATABASE_URL"
  type  = "SecureString" # encrypted, because it contains the password
  value = "postgresql://app:${random_password.db.result}@${aws_db_instance.db.address}:5432/ai_assistant?sslmode=require"
}

resource "aws_ssm_parameter" "llm_provider" {
  name  = "/ai-assistant/LLM_PROVIDER"
  type  = "String"
  value = "openai" # any OpenAI-compatible API; here Gemini, through the URL below
}

resource "aws_ssm_parameter" "llm_base_url" {
  name  = "/ai-assistant/LLM_BASE_URL"
  type  = "String"
  value = "https://generativelanguage.googleapis.com/v1beta/openai/"
}

resource "aws_ssm_parameter" "llm_model" {
  name  = "/ai-assistant/LLM_MODEL"
  type  = "String"
  value = "gemini-3.5-flash-lite"
}

# ---------- 6. Load balancer: one fixed address in front of all instances ----------
resource "aws_lb_target_group" "app" {
  name                 = "ai-assistant"
  vpc_id               = aws_vpc.main.id
  protocol             = "HTTP"
  port                 = 80
  deregistration_delay = 30 # when an instance is taken out, wait 30s (default 300s) for open requests

  health_check {
    path              = "/health"
    interval          = 10
    healthy_threshold = 2
  }
}

resource "aws_lb" "app" {
  name            = "ai-assistant"
  subnets         = [aws_subnet.a.id, aws_subnet.b.id]
  security_groups = [aws_security_group.alb.id]
  depends_on      = [aws_internet_gateway.main]
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.app.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

# ---------- 7. Instances: launch template, auto scaling group, CPU scaling ----------
resource "aws_launch_template" "app" {
  name                   = "ai-assistant"
  image_id               = data.aws_ami.al2023.id
  instance_type          = "c7i-flex.large" # 2 vCPU, 4 GB: room for the bge-m3 model (~2-3 GB)
  vpc_security_group_ids = [aws_security_group.instance.id]

  iam_instance_profile {
    arn = aws_iam_instance_profile.instance.arn
  }

  metadata_options {
    http_tokens = "required"
  }

  # 30 GB system disk (default 8 GB): Docker images with torch, plus the downloaded model
  block_device_mappings {
    device_name = "/dev/xvda" # the system disk on Amazon Linux 2023
    ebs {
      volume_size = 30
      volume_type = "gp3"
    }
  }

  # Runs once on first boot: add swap, install Docker and the CodeDeploy agent
  user_data = base64encode(<<-EOT
    #!/bin/bash
    set -euxo pipefail
    # 2 GB swap: spare memory while the model loads, so a peak doesn't get the app killed
    dd if=/dev/zero of=/swapfile bs=1M count=2048
    chmod 600 /swapfile
    mkswap /swapfile
    swapon /swapfile
    echo '/swapfile swap swap defaults 0 0' >> /etc/fstab
    dnf install -y docker ruby wget
    systemctl enable --now docker
    cd /tmp
    wget -q https://aws-codedeploy-us-east-2.s3.us-east-2.amazonaws.com/latest/install
    chmod +x install
    ./install auto
    systemctl enable --now codedeploy-agent
  EOT
  )
}

resource "aws_autoscaling_group" "app" {
  name                      = "ai-assistant"
  vpc_zone_identifier       = [aws_subnet.a.id, aws_subnet.b.id]
  min_size                  = 1
  max_size                  = 2
  target_group_arns         = [aws_lb_target_group.app.arn]
  health_check_type         = "EC2" # replace an instance when the machine itself fails
  health_check_grace_period = 300
  # No desired_capacity on purpose: the scaling policy below decides how many run

  launch_template {
    id      = aws_launch_template.app.id
    version = aws_launch_template.app.latest_version
  }

  tag {
    key                 = "Name"
    value               = "ai-assistant"
    propagate_at_launch = true
  }

  # The boot script needs internet access
  depends_on = [aws_route_table_association.a, aws_route_table_association.b]
}

# Add instances when average CPU is above 70%, remove them when it drops below
resource "aws_autoscaling_policy" "cpu" {
  name                      = "cpu-70"
  autoscaling_group_name    = aws_autoscaling_group.app.name
  policy_type               = "TargetTrackingScaling"
  estimated_instance_warmup = 300

  target_tracking_configuration {
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
    target_value = 70
  }
}

# ---------- 8. CodeDeploy: update the group one instance at a time ----------
resource "aws_codedeploy_app" "app" {
  name             = "ai-assistant"
  compute_platform = "Server"
}

resource "aws_codedeploy_deployment_group" "app" {
  app_name               = aws_codedeploy_app.app.name
  deployment_group_name  = "ai-assistant-dg"
  service_role_arn       = aws_iam_role.codedeploy.arn
  autoscaling_groups     = [aws_autoscaling_group.app.name] # new instances get the latest version too
  deployment_config_name = "CodeDeployDefault.OneAtATime"

  deployment_style {
    deployment_type   = "IN_PLACE"
    deployment_option = "WITH_TRAFFIC_CONTROL" # take each instance out of the load balancer while updating
  }

  load_balancer_info {
    target_group_info {
      name = aws_lb_target_group.app.name
    }
  }

  auto_rollback_configuration {
    enabled = true
    events  = ["DEPLOYMENT_FAILURE"]
  }

  depends_on = [aws_iam_role_policy_attachment.codedeploy]
}

# ---------- 9. Pipeline: GitHub -> CodeBuild -> CodeDeploy -> health check from outside ----------
# A bad version: failing tests stop it in Build, so nothing is deployed;
# a failed deploy (validate.sh or load balancer health) is rolled back by CodeDeploy (section 8)
resource "aws_codestarconnections_connection" "github" {
  name          = "ai-assistant-github" # starts PENDING: approve it once in the console
  provider_type = "GitHub"
}

resource "aws_codebuild_project" "app" {
  name          = "ai-assistant-build"
  service_role  = aws_iam_role.codebuild.arn
  build_timeout = 15

  source {
    type = "CODEPIPELINE" # uses buildspec.yml from the repo
  }

  artifacts {
    type = "CODEPIPELINE"
  }

  environment {
    type            = "LINUX_CONTAINER"
    compute_type    = "BUILD_GENERAL1_SMALL"
    image           = "aws/codebuild/standard:7.0"
    privileged_mode = true # needed for docker build
  }
}

# After every instance is deployed: run tests/smoke against the site from outside, through the
# load balancer, the same path a user takes (load balancer -> firewall -> instance -> container)
resource "aws_codebuild_project" "check" {
  name          = "ai-assistant-check"
  service_role  = aws_iam_role.codebuild.arn
  build_timeout = 10

  source {
    type      = "CODEPIPELINE"
    buildspec = <<-EOT
      version: 0.2
      phases:
        install:
          runtime-versions:
            python: 3.12
          commands:
            - pip install -q -r requirements-dev.txt
        build:
          commands:
            - python -m pytest -q tests/smoke
    EOT
  }

  artifacts {
    type = "CODEPIPELINE"
  }

  environment {
    type         = "LINUX_CONTAINER"
    compute_type = "BUILD_GENERAL1_SMALL"
    image        = "aws/codebuild/standard:7.0"

    environment_variable {
      name  = "WEBSITE_URL"
      value = "http://${aws_lb.app.dns_name}"
    }
  }
}

resource "aws_codepipeline" "app" {
  name           = "ai-assistant-pipeline"
  pipeline_type  = "V2"
  execution_mode = "SUPERSEDED" # a newer push replaces an older run that hasn't finished
  role_arn       = aws_iam_role.pipeline.arn

  artifact_store {
    type     = "S3"
    location = aws_s3_bucket.artifacts.bucket
  }

  stage {
    name = "Source"
    action {
      name             = "GitHub"
      category         = "Source"
      owner            = "AWS"
      provider         = "CodeStarSourceConnection"
      version          = "1"
      output_artifacts = ["Source"]
      configuration = {
        ConnectionArn    = aws_codestarconnections_connection.github.arn
        FullRepositoryId = "geusdje/ai-assistant"
        BranchName       = "main"
      }
    }
  }

  stage {
    name = "Build"
    action {
      name             = "TestAndBuild"
      category         = "Build"
      owner            = "AWS"
      provider         = "CodeBuild"
      version          = "1"
      input_artifacts  = ["Source"]
      output_artifacts = ["Bundle"]
      configuration    = { ProjectName = aws_codebuild_project.app.name }
    }
  }

  stage {
    name = "Deploy"
    action {
      name            = "DeployToInstances"
      category        = "Deploy"
      owner           = "AWS"
      provider        = "CodeDeploy"
      version         = "1"
      input_artifacts = ["Bundle"]
      configuration = {
        ApplicationName     = aws_codedeploy_app.app.name
        DeploymentGroupName = aws_codedeploy_deployment_group.app.deployment_group_name
      }
    }

    # run_order 2: starts only after every instance has been deployed
    # If it fails the pipeline just turns red: CodeDeploy already succeeded, so nothing rolls back.
    # Roll back by hand (Deploy stage > Start rollback), or add on_failure { result = "ROLLBACK" } to this stage
    action {
      name            = "HealthCheckFromOutside"
      category        = "Test"
      owner           = "AWS"
      provider        = "CodeBuild"
      version         = "1"
      run_order       = 2
      input_artifacts = ["Source"] # the repo, for tests/smoke
      configuration   = { ProjectName = aws_codebuild_project.check.name }
    }
  }
}

# ---------- 10. Outputs ----------
output "website_url" {
  value = "http://${aws_lb.app.dns_name}"
}

output "github_connection" {
  description = "Approve once in the console: Developer Tools > Settings > Connections"
  value       = aws_codestarconnections_connection.github.arn
}

output "database_address" {
  description = "Private address: reachable only from inside the VPC (the ingestion reads DATABASE_URL from SSM)"
  value       = aws_db_instance.db.address
}
