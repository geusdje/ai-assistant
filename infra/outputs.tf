output "website_url" {
  value = "http://${aws_lb.app.dns_name}"
}

output "github_connection" {
  description = "Made once by hand and kept across destroys: Developer Tools > Settings > Connections"
  value       = data.aws_codestarconnections_connection.github.arn
}

output "database_address" {
  description = "Private address: reachable only from inside the VPC (the ingestion reads DATABASE_URL from SSM)"
  value       = aws_db_instance.db.address
}
