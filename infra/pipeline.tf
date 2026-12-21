# ---------- Storage: Docker images and pipeline files ----------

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

# ---------- Permissions: IAM roles for CodeDeploy, CodeBuild and CodePipeline ----------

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
        Resource = data.aws_codestarconnections_connection.github.arn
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

# ---------- CodeDeploy: update the group one instance at a time ----------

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

# ---------- Pipeline: GitHub -> CodeBuild -> CodeDeploy -> health check from outside ----------

# A bad version: failing tests stop it in Build, so nothing is deployed;
# a failed deploy (validate.sh or load balancer health) is rolled back by CodeDeploy (section above)
#
# The GitHub connection is made once by hand and kept outside this configuration, so a destroy
# doesn't delete it: a new pipeline only reacts to pushes if its connection is already approved.
# Developer Tools > Settings > Connections > Create connection, GitHub, name ai-assistant; in the
# GitHub step install the "AWS Connector for GitHub" app on the repo: it is what sends push events
data "aws_codestarconnections_connection" "github" {
  name = "ai-assistant"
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

  # Start on every push to main (works only if the connection was approved before the pipeline was made)
  trigger {
    provider_type = "CodeStarSourceConnection"
    git_configuration {
      source_action_name = "GitHub" # the Source action below
      push {
        branches {
          includes = ["main"]
        }
      }
    }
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
        ConnectionArn    = data.aws_codestarconnections_connection.github.arn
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
