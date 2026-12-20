"""Chat orchestration: session memory -> retrieval (embedding + pgvector) -> LLM."""
import uuid
from collections import deque
from dataclasses import dataclass

from langchain_core.messages import AIMessage, HumanMessage

from app.config import Settings
from app.embedding import build_embedder
from app.llm import GENERAL_PROMPT, PROMPT, build_llm
from app.vector_store import VectorStore


@dataclass
class Turn:
    question: str
    answer: str


@dataclass
class Chunk:
    text: str
    source: str
    score: float


@dataclass
class ChatResult:
    answer: str
    sources: list[Chunk]
    session_id: str
    grounded: bool  # True if the answer is based on retrieved documents


class SessionMemory:
    """Keeps the last few turns of each session in process memory."""

    def __init__(self, max_turns: int = 5):
        self.max_turns = max_turns
        self._sessions: dict[str, deque[Turn]] = {}

    def history(self, session_id: str) -> list[Turn]:
        return list(self._sessions.get(session_id, []))

    def add(self, session_id: str, question: str, answer: str) -> None:
        turns = self._sessions.setdefault(session_id, deque(maxlen=self.max_turns))
        turns.append(Turn(question, answer))


class ChatService:
    def __init__(self, memory: SessionMemory, settings: Settings):
        self.memory = memory
        self.settings = settings
        self._llm = None  # built on first use, so the app runs before LLM settings exist
        self.embedder = build_embedder(settings)  # cheap: a local model only loads on first use
        self.store = VectorStore(settings.database_url) if settings.database_url else None

    async def warm_up(self) -> None:
        """Load the local embedding model now, so the first question doesn't wait 1-3 minutes for it."""
        if self.store is not None and self.settings.embedding_mode == "local":
            await self.embedder.embed(["warm up"])

    @property
    def llm(self):
        if self._llm is None:
            self._llm = build_llm(self.settings)
        return self._llm

    async def ask(self, question: str, session_id: str | None) -> ChatResult:
        session_id = session_id or uuid.uuid4().hex
        history = self.memory.history(session_id)

        # No relevant documents still gets an answer, from the general prompt, marked not grounded
        chunks = await self.retrieve(question)
        answer = await self.generate(question, chunks, history)

        self.memory.add(session_id, question, answer)
        return ChatResult(answer, chunks, session_id, grounded=bool(chunks))

    async def retrieve(self, question: str) -> list[Chunk]:
        if self.store is None:
            return []  # no database configured yet: same as "nothing found"

        [vector] = await self.embedder.embed([question])
        if len(vector) != self.settings.embedding_dim:
            raise ValueError(f"Embedding has {len(vector)} dimensions, the table expects {self.settings.embedding_dim}")

        rows = await self.store.search(vector, self.settings.retrieval_top_k)
        return [Chunk(text, source, score) for text, source, score in rows
                if score >= self.settings.retrieval_min_score]

    async def generate(self, question: str, chunks: list[Chunk], history: list[Turn]) -> str:
        past = []
        for turn in history:
            past += [HumanMessage(turn.question), AIMessage(turn.answer)]

        if chunks:
            context = "\n\n".join(f"[{i}] ({c.source}) {c.text}" for i, c in enumerate(chunks, 1))
            messages = PROMPT.format_messages(context=context, history=past, question=question)
        else:
            messages = GENERAL_PROMPT.format_messages(history=past, question=question)
        reply = await self.llm.ainvoke(messages)
        return reply.content
