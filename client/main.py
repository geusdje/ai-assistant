"""Command-line client for the ai-assistant server (a test shell until the web client exists).

Usage: python client/main.py [server_url]   (default: http://localhost:8000)
"""
import sys

import httpx


def main():
    url = sys.argv[1] if len(sys.argv) > 1 else "http://localhost:8000"
    session_id = None  # given by the server, sent back so follow-up questions keep context
    print(f"Connected to {url}. Type a question, or 'exit' to quit.")

    with httpx.Client(base_url=url, timeout=60) as http:
        while True:
            try:
                question = input("> ").strip()
            except (EOFError, KeyboardInterrupt):
                break
            if question in ("exit", "quit"):
                break
            if not question:
                continue

            try:
                resp = http.post("/chat", json={"question": question, "session_id": session_id})
                resp.raise_for_status()
            except httpx.HTTPStatusError as e:
                print(f"Server error {e.response.status_code}: {e.response.text}")
                continue
            except httpx.HTTPError as e:
                print(f"Cannot reach server: {e}")
                continue

            data = resp.json()
            session_id = data["session_id"]
            if not data["grounded"]:
                print("(No matching documents - general answer)")
            print(data["answer"])
            for i, src in enumerate(data["sources"], 1):
                print(f"  [{i}] {src['source']} (score {src['score']:.2f})")


if __name__ == "__main__":
    main()
