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
