from typing import Literal

from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    """Read from environment variables (or a local .env file)."""

    model_config = SettingsConfigDict(env_file=".env", extra="ignore")

    # LLM: "openai" = third-party OpenAI-compatible API (OpenAI, Gemini...), "vllm" = our own vLLM machine
    llm_provider: Literal["openai", "vllm"] = "openai"
    llm_base_url: str | None = None  # vllm: required, e.g. http://10.0.1.25:8000/v1; openai: empty = OpenAI
    llm_model: str | None = None     # the API's model name, or the model vLLM serves
    llm_api_key: str | None = None   # required for openai; vllm only if started with --api-key

    # Embedding: "local" = load bge-m3 inside this server, "remote" = call a TEI service
    embedding_mode: Literal["local", "remote"] = "local"
    embedding_base_url: str | None = None  # remote only, e.g. http://localhost:8002/v1
    embedding_api_key: str | None = None   # remote only, if TEI was started with an API key
    # Fixed: model, version and size must match the ingestion repo (ai-assistant-ingest, ingest.py)
    embedding_model: str = "BAAI/bge-m3"
    embedding_revision: str = "5617a9f61b028005a4858fdac845db406aefb181"  # pinned model version
    embedding_dim: int = 1024

    # Vector store: PostgreSQL + pgvector, table owned by the ingestion repo. Skipped while empty.
    database_url: str | None = None        # e.g. postgresql://app:app@localhost:5432/ai_assistant
    retrieval_top_k: int = 5
    retrieval_min_score: float = 0.5       # cosine similarity; chunks below this are dropped


settings = Settings()
