from typing import Literal

from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    """Read from environment variables (or a local .env file)."""

    model_config = SettingsConfigDict(env_file=".env", extra="ignore")

    # LLM: "openai" = third-party API, "vllm" = our own vLLM machine
    llm_provider: Literal["openai", "vllm"] = "openai"
    llm_base_url: str | None = None  # required for vllm, e.g. http://10.0.1.25:8000/v1
    llm_model: str | None = None     # OpenAI model name, or the model vLLM serves
    llm_api_key: str | None = None   # required for openai; vllm only if started with --api-key


settings = Settings()
