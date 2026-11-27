import os
import uuid
from typing import Annotated

from fastapi import FastAPI
from pydantic import BaseModel, StringConstraints

app = FastAPI(title="ai-assistant")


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


@app.get("/")
def root():
    return {"service": "ai-assistant", "version": os.getenv("APP_VERSION", "dev")}


@app.get("/health")
def health():
    return {"status": "ok"}


@app.post("/chat")
async def chat(req: ChatRequest) -> ChatResponse:
    # Placeholder until retrieval + LLM exist: echo the question back
    session_id = req.session_id or uuid.uuid4().hex
    return ChatResponse(answer=f"You asked: {req.question}", sources=[], session_id=session_id)
