# ai-assistant on AWS: CodePipeline -> CodeBuild -> CodeDeploy to an auto scaling
# EC2 group behind a load balancer, reading a PostgreSQL + pgvector database (RDS).
# Terraform reads every .tf file in this folder as one configuration:
#   providers.tf  Terraform, state backend, AWS credentials
#   network.tf    VPC, subnets, firewalls
#   servers.tf    load balancer, instances, auto scaling, instance permissions
#   database.tf   PostgreSQL + pgvector (RDS)
#   settings.tf   app settings in SSM Parameter Store (the file changed most often)
#   pipeline.tf   GitHub -> CodeBuild -> CodeDeploy, image storage, their permissions
#   outputs.tf    addresses printed after apply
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
