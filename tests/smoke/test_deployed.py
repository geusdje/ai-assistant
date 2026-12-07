"""Checks the deployed site from outside, through the load balancer (the pipeline runs it after every deploy).

Usage: WEBSITE_URL=http://<load balancer address> python -m pytest -q tests/smoke
Skipped when WEBSITE_URL is not set, e.g. in the Docker test stage or a plain local pytest run.
"""
import os
import time

import httpx
import pytest

URL = os.getenv("WEBSITE_URL")
pytestmark = pytest.mark.skipif(not URL, reason="set WEBSITE_URL to check a deployed site")


def get(path: str, attempts: int = 10, delay: int = 5) -> httpx.Response:
    # A just-created load balancer can take a moment to answer, so retry before giving up
    for _ in range(attempts - 1):
        try:
            resp = httpx.get(URL + path, timeout=10)
            if resp.status_code == 200:
                return resp
        except httpx.HTTPError:
            pass
        time.sleep(delay)
    return httpx.get(URL + path, timeout=10)


def test_health():
    resp = get("/health")
    assert resp.status_code == 200
    assert resp.json() == {"status": "ok"}
