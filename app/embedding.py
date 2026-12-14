"""Text -> vectors with BAAI/bge-m3, either inside this server ("local")
or through a TEI service ("remote", see embedding/start-embedding.sh)."""
import asyncio
import threading

import httpx

from app.config import Settings


class LocalEmbedder:
    """Loads the model into this process on first use (needs ~2-3 GB of RAM)."""

    def __init__(self, model_name: str, revision: str):
        self.model_name = model_name
        self.revision = revision
        self._model = None
        self._lock = threading.Lock()

    def _encode(self, texts: list[str]) -> list[list[float]]:
        with self._lock:
            if self._model is None:
                from sentence_transformers import SentenceTransformer  # heavy import, only when used
                self._model = SentenceTransformer(self.model_name, revision=self.revision)
        return self._model.encode(texts, normalize_embeddings=True).tolist()

    async def embed(self, texts: list[str]) -> list[list[float]]:
        # The model is synchronous and CPU-bound: run it in a thread so other requests aren't blocked
        return await asyncio.to_thread(self._encode, texts)


class RemoteEmbedder:
    """Calls a TEI service through its OpenAI-compatible /v1/embeddings API."""

    def __init__(self, base_url: str, model_name: str, api_key: str | None):
        headers = {"Authorization": f"Bearer {api_key}"} if api_key else {}
        self.client = httpx.AsyncClient(base_url=base_url, headers=headers, timeout=30)
        self.model_name = model_name

    async def embed(self, texts: list[str]) -> list[list[float]]:
        resp = await self.client.post("/embeddings", json={"model": self.model_name, "input": texts})
        resp.raise_for_status()
        return [item["embedding"] for item in resp.json()["data"]]


def build_embedder(settings: Settings) -> LocalEmbedder | RemoteEmbedder:
    if settings.embedding_mode == "remote":
        if not settings.embedding_base_url:
            raise ValueError("EMBEDDING_MODE=remote needs EMBEDDING_BASE_URL, e.g. http://<host>:8002/v1")
        return RemoteEmbedder(settings.embedding_base_url, settings.embedding_model, settings.embedding_api_key)
    return LocalEmbedder(settings.embedding_model, settings.embedding_revision)
