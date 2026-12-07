import os
from typing import Annotated

from fastapi import FastAPI
from pydantic import BaseModel, StringConstraints

from app.chat_service import ChatService, SessionMemory
from app.config import settings

app = FastAPI(title="ai-assistant")
service = ChatService(SessionMemory(), settings)


class ChatRequest(BaseModel):
    question: Annotated[str, StringConstraints(strip_whitespace=True, min_length=1, max_length=2000)]
    session_id: str | None = None


class Source(BaseModel):
    source: str
    score: float


class ChatResponse(BaseModel):
    answer: str
    sources: list[Source]
    session_id: str
    grounded: bool  # False: no document matched, so this is a general answer


@app.get("/")
def root():
    return {"service": "ai-assistant", "version": os.getenv("APP_VERSION", "dev")}


@app.get("/health")
def health():
    return {"status": "ok"}


@app.post("/chat")
async def chat(req: ChatRequest) -> ChatResponse:
    result = await service.ask(req.question, req.session_id)
    return ChatResponse(
        answer=result.answer,
        sources=[Source(source=c.source, score=c.score) for c in result.sources],
        session_id=result.session_id,
        grounded=result.grounded,
    )
