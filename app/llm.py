"""LLM client and prompts. OpenAI and vLLM share the same OpenAI-compatible API."""
from langchain_core.prompts import ChatPromptTemplate, MessagesPlaceholder
from langchain_openai import ChatOpenAI

from app.config import Settings

# Used when retrieval found relevant documents
SYSTEM_RULES = """You answer questions using only the numbered context below.
If the context does not contain the answer, say you don't know.
Cite the sources you used like [1] or [2]. Answer in the same language as the question.

Context:
{context}"""

# Used when no document matched: general answers only, never guessed company facts
GENERAL_RULES = """No company documents matched this question, so answer without them.
You may answer general-knowledge questions, small talk, and follow-ups on the conversation so far.
Do not guess company-specific facts such as policies, numbers, names or procedures:
say they were not found in the documents. Answer in the same language as the question."""

PROMPT = ChatPromptTemplate.from_messages([
    ("system", SYSTEM_RULES),
    MessagesPlaceholder("history"),
    ("human", "{question}"),
])

GENERAL_PROMPT = ChatPromptTemplate.from_messages([
    ("system", GENERAL_RULES),
    MessagesPlaceholder("history"),
    ("human", "{question}"),
])


def build_llm(settings: Settings) -> ChatOpenAI:
    if not settings.llm_model:
        raise ValueError("Set LLM_MODEL")

    if settings.llm_provider == "vllm":
        if not settings.llm_base_url:
            raise ValueError("LLM_PROVIDER=vllm needs LLM_BASE_URL, e.g. http://<vllm-host>:8000/v1")
        # Same client, pointed at our own machine; vLLM ignores the key unless it was started with one
        return ChatOpenAI(base_url=settings.llm_base_url, model=settings.llm_model,
                          api_key=settings.llm_api_key or "none")

    if not settings.llm_api_key:
        raise ValueError("LLM_PROVIDER=openai needs LLM_API_KEY")
    return ChatOpenAI(model=settings.llm_model, api_key=settings.llm_api_key)
