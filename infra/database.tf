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
