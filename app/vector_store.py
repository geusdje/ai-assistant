"""Reads document chunks from PostgreSQL + pgvector.

The ingestion repo (ai-assistant-ingest) writes the rows; the table is defined in its schema.sql.
"""
import asyncio

import asyncpg
from pgvector.asyncpg import register_vector

# <=> is cosine distance, so 1 - distance is cosine similarity (1 = same meaning)
SEARCH_SQL = """
    SELECT content, source, 1 - (embedding <=> $1) AS score
    FROM chunks
    ORDER BY embedding <=> $1
    LIMIT $2
"""


class VectorStore:
    def __init__(self, database_url: str):
        self.database_url = database_url
        self._pool = None
        self._lock = asyncio.Lock()

    async def _get_pool(self) -> asyncpg.Pool:
        # Connect on first use, so the server starts even while the database is down
        async with self._lock:
            if self._pool is None:
                self._pool = await asyncpg.create_pool(self.database_url, init=register_vector,
                                                       min_size=1, max_size=5)
        return self._pool

    async def search(self, vector: list[float], top_k: int) -> list[tuple[str, str, float]]:
        pool = await self._get_pool()
        rows = await pool.fetch(SEARCH_SQL, vector, top_k)  # register_vector turns the list into a vector
        return [(row["content"], row["source"], float(row["score"])) for row in rows]
