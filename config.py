"""Configuration, loaded from environment / .env at import time."""

from __future__ import annotations

import json
import os
import sys

from dotenv import load_dotenv

load_dotenv()


def _split(raw: str) -> list[str]:
    return [item.strip() for item in raw.split(",") if item.strip()]


# --- Upstream (your local OpenAI-compatible server) -------------------------

UPSTREAM_BASE_URL: str = os.getenv("UPSTREAM_BASE_URL", "http://localhost:1234/v1").rstrip("/")
UPSTREAM_API_KEY: str = os.getenv("UPSTREAM_API_KEY", "lm-studio")
REQUEST_TIMEOUT: float = float(os.getenv("REQUEST_TIMEOUT", "600"))

# --- Inbound auth (what callers put in the "金鑰" field) ---------------------

API_KEYS: list[str] = _split(os.getenv("API_KEYS", ""))

# --- Deployment name -> upstream model id ----------------------------------
#
# Azure decides the model from the *deployment name* in the URL path, not from
# the request body. DEPLOYMENT_MAP lets a caller ask for "gpt-4o" and quietly
# get whatever you actually serve. Unmapped names pass through unchanged, so
# the common case (deployment name == model id) needs no config at all.

try:
    DEPLOYMENT_MAP: dict[str, str] = json.loads(os.getenv("DEPLOYMENT_MAP", "{}"))
except json.JSONDecodeError as exc:
    sys.exit(f"DEPLOYMENT_MAP is not valid JSON: {exc}")

DEFAULT_MODEL: str = os.getenv("DEFAULT_MODEL", "")

# --- Server ----------------------------------------------------------------

# A client that does not stream sends nothing while the model works, and
# intermediaries read that silence as a dead connection — corporate proxies
# commonly cut it at 60s. Past KEEPALIVE_AFTER seconds the shim starts the
# response and emits a whitespace byte every KEEPALIVE_INTERVAL until the real
# body is ready. Set KEEPALIVE_AFTER=0 to switch the behaviour off.

KEEPALIVE_AFTER: float = float(os.getenv("KEEPALIVE_AFTER", "10"))
KEEPALIVE_INTERVAL: float = float(os.getenv("KEEPALIVE_INTERVAL", "15"))

HOST: str = os.getenv("HOST", "127.0.0.1")
PORT: int = int(os.getenv("PORT", "9000"))
LOG_BODIES: bool = os.getenv("LOG_BODIES", "").lower() in {"1", "true", "yes"}


def validate() -> None:
    """Refuse to start in a state that would leak the upstream to the world."""
    if not API_KEYS:
        sys.exit(
            "Refusing to start: API_KEYS is empty.\n"
            "This service is meant to be exposed over the internet, so inbound\n"
            "auth is mandatory. Put at least one key in .env, e.g.\n"
            '  API_KEYS="sk-local-9f3a...,sk-local-b21c..."\n'
            "Generate one with:  python -c \"import secrets;print('sk-local-'+secrets.token_hex(24))\""
        )
    if any(len(key) < 16 for key in API_KEYS):
        sys.exit("Refusing to start: every entry in API_KEYS must be at least 16 characters.")


def resolve_model(deployment: str) -> str:
    """Map an Azure deployment name onto the model id the upstream expects."""
    return DEPLOYMENT_MAP.get(deployment) or DEFAULT_MODEL or deployment
