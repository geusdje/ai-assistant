# ---------- System image: latest Amazon Linux 2023 ----------

data "aws_ami" "al2023" {
  owners      = ["amazon"]
  most_recent = true

  filter {
    name   = "name"
    values = ["al2023-ami-2023.*-kernel-*-x86_64"]
  }
}

# ---------- Load balancer: one fixed address in front of all instances ----------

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

# ---------- Instances: launch template, auto scaling group, CPU scaling ----------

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

# ---------- Permissions: what the instances may do (IAM role instead of SSH keys) ----------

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
        # scripts/start.sh reads every /ai-assistant/... parameter (settings.tf) into the container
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
