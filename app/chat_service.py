"""Chat orchestration: session memory -> retrieval -> LLM.

Retrieval and the LLM call are placeholders until pgvector and OpenAI are wired in.
"""
import uuid
from collections import deque
from dataclasses import dataclass

NO_CONTEXT_ANSWER = "I couldn't find anything relevant in the documents."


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
    def __init__(self, memory: SessionMemory):
        self.memory = memory

    async def ask(self, question: str, session_id: str | None) -> ChatResult:
        session_id = session_id or uuid.uuid4().hex
        history = self.memory.history(session_id)

        chunks = await self.retrieve(question)
        if chunks:
            answer = await self.generate(question, chunks, history)
        else:
            # Nothing relevant found: answer directly instead of calling the LLM
            answer = NO_CONTEXT_ANSWER

        self.memory.add(session_id, question, answer)
        return ChatResult(answer, chunks, session_id)

    async def retrieve(self, question: str) -> list[Chunk]:
        # Placeholder until embeddings + pgvector exist
        return []

    async def generate(self, question: str, chunks: list[Chunk], history: list[Turn]) -> str:
        # Placeholder until the LLM call exists
        return f"(placeholder) {len(chunks)} chunks, {len(history)} earlier turns: {question}"
