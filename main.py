"""Azure OpenAI-shaped facade in front of a local OpenAI-compatible server.

Clients that only speak Azure (deployment names in the path, `api-key` header,
`api-version` query string) get to talk to LM Studio / vLLM / Ollama / llama.cpp
as if it were an Azure OpenAI resource.
"""

from __future__ import annotations

import asyncio
import contextlib
import json
import logging
import secrets
from typing import Any, AsyncIterator

import httpx
from fastapi import FastAPI, Header, HTTPException, Query, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse, StreamingResponse

import config

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s  %(levelname)-7s %(message)s",
    datefmt="%H:%M:%S",
)
log = logging.getLogger("shim")

config.validate()


@contextlib.asynccontextmanager
async def lifespan(app: FastAPI) -> AsyncIterator[None]:
    app.state.client = httpx.AsyncClient(
        base_url=config.UPSTREAM_BASE_URL,
        timeout=httpx.Timeout(config.REQUEST_TIMEOUT, connect=10.0),
        headers={"Authorization": f"Bearer {config.UPSTREAM_API_KEY}"},
    )
    log.info("upstream      %s", config.UPSTREAM_BASE_URL)
    log.info("inbound keys  %d configured", len(config.API_KEYS))
    if config.DEPLOYMENT_MAP:
        for name, model in config.DEPLOYMENT_MAP.items():
            log.info("deployment    %s -> %s", name, model)
    try:
        yield
    finally:
        await app.state.client.aclose()


app = FastAPI(title="Azure OpenAI Shim", version="0.1.0", lifespan=lifespan)

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["*"],
    allow_headers=["*"],
)


# --- auth ------------------------------------------------------------------


def require_key(api_key: str | None, authorization: str | None) -> None:
    """Accept either Azure's `api-key` header or OpenAI's bearer token."""
    presented = api_key
    if not presented and authorization and authorization.lower().startswith("bearer "):
        presented = authorization[7:].strip()
    if not presented:
        raise HTTPException(401, "Missing credentials. Send an `api-key` header.")
    # Compare as bytes: compare_digest raises TypeError on non-ASCII str, and a
    # client sending a non-ASCII key deserves a 401, not a 500.
    offered = presented.encode("utf-8")
    # compare_digest against every key so a wrong key costs the same as a right one
    if not any(secrets.compare_digest(offered, known.encode("utf-8")) for known in config.API_KEYS):
        raise HTTPException(401, "Invalid credentials.")


# --- upstream plumbing -----------------------------------------------------


async def forward(request: Request, path: str, body: dict[str, Any]):
    """Send `body` to `path` upstream, streaming the reply when asked to."""
    client: httpx.AsyncClient = request.app.state.client
    stream = bool(body.get("stream"))

    if config.LOG_BODIES:
        log.info("-> %s %s", path, json.dumps(body, ensure_ascii=False)[:2000])

    if not stream:
        return await forward_buffered(client, path, body)

    req = client.build_request("POST", path, json=body)
    try:
        upstream = await client.send(req, stream=True)
    except httpx.RequestError as exc:
        return upstream_unreachable(exc)

    async def relay() -> AsyncIterator[bytes]:
        try:
            async for chunk in upstream.aiter_raw():
                yield chunk
        finally:
            await upstream.aclose()

    return StreamingResponse(
        relay(),
        status_code=upstream.status_code,
        media_type=upstream.headers.get("content-type", "text/event-stream"),
        headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"},
    )


async def forward_buffered(client: httpx.AsyncClient, path: str, body: dict[str, Any]):
    """POST and return the whole reply, holding the connection open meanwhile.

    A non-streaming request sends nothing at all while the model generates, and
    intermediaries count that silence. Corporate proxies in particular tend to
    cut a connection after ~60s of no data and hand the caller a 504 — which
    puts a hard ceiling on generation time for clients that do not stream, and
    the client cannot tell that apart from a real failure.

    So once a reply looks slow, start the response and dribble whitespace until
    the body is ready. JSON ignores leading whitespace, so the caller parses the
    result normally; the bytes exist only to keep the connection from going
    idle. Nothing is sent for the first KEEPALIVE_AFTER seconds, which keeps the
    upstream status code intact for everything that answers promptly — errors
    almost always do.
    """
    post = asyncio.ensure_future(client.post(path, json=body))

    if config.KEEPALIVE_AFTER > 0:
        await asyncio.wait({post}, timeout=config.KEEPALIVE_AFTER)
        if not post.done():
            log.info("slow reply, holding the connection open with keepalive bytes")
            return StreamingResponse(
                keepalive_then_body(post),
                media_type="application/json",
                headers={"Cache-Control": "no-store", "X-Accel-Buffering": "no"},
            )

    try:
        upstream = await post
    except httpx.RequestError as exc:
        return upstream_unreachable(exc)
    return JSONResponse(content=safe_json(upstream), status_code=upstream.status_code)


async def keepalive_then_body(post: "asyncio.Future[httpx.Response]") -> AsyncIterator[bytes]:
    """Emit whitespace every KEEPALIVE_INTERVAL seconds, then the real JSON.

    The status line is already 200 by the time this runs, so an upstream error
    that surfaces late is reported in the body rather than the status. Callers
    read the `error` object; the alternative is the 504 this exists to avoid.
    """
    while True:
        await asyncio.wait({post}, timeout=config.KEEPALIVE_INTERVAL)
        if post.done():
            break
        yield b" "

    try:
        upstream = post.result()
    except httpx.RequestError as exc:
        log.error("upstream unreachable: %s", exc)
        yield json.dumps(
            {
                "error": {
                    "message": f"Cannot reach upstream at {config.UPSTREAM_BASE_URL}: {exc}",
                    "type": "upstream_unreachable",
                    "code": "502",
                }
            }
        ).encode()
        return

    yield json.dumps(safe_json(upstream), ensure_ascii=False).encode()


def safe_json(response: httpx.Response) -> Any:
    try:
        return response.json()
    except ValueError:
        return {"error": {"message": response.text[:1000], "type": "upstream_error"}}


def upstream_unreachable(exc: httpx.RequestError) -> JSONResponse:
    log.error("upstream unreachable: %s", exc)
    return JSONResponse(
        status_code=502,
        content={
            "error": {
                "message": f"Cannot reach upstream at {config.UPSTREAM_BASE_URL}: {exc}",
                "type": "upstream_unreachable",
                "code": "502",
            }
        },
    )


# --- Azure-shaped routes ---------------------------------------------------
#
# Azure paths look like:
#   POST /openai/deployments/{deployment}/chat/completions?api-version=2024-02-01
# The model comes from {deployment}; any `model` in the body is ignored.


@app.post("/openai/deployments/{deployment}/chat/completions")
async def azure_chat(
    deployment: str,
    request: Request,
    api_version: str = Query("", alias="api-version"),
    api_key: str | None = Header(None, alias="api-key"),
    authorization: str | None = Header(None),
):
    require_key(api_key, authorization)
    body = await json_body(request)
    body["model"] = config.resolve_model(deployment)
    log.info("chat  %s -> %s (stream=%s)", deployment, body["model"], bool(body.get("stream")))
    return await forward(request, "/chat/completions", body)


@app.post("/openai/deployments/{deployment}/completions")
async def azure_completions(
    deployment: str,
    request: Request,
    api_version: str = Query("", alias="api-version"),
    api_key: str | None = Header(None, alias="api-key"),
    authorization: str | None = Header(None),
):
    require_key(api_key, authorization)
    body = await json_body(request)
    body["model"] = config.resolve_model(deployment)
    log.info("completions  %s -> %s", deployment, body["model"])
    return await forward(request, "/completions", body)


@app.post("/openai/deployments/{deployment}/embeddings")
async def azure_embeddings(
    deployment: str,
    request: Request,
    api_version: str = Query("", alias="api-version"),
    api_key: str | None = Header(None, alias="api-key"),
    authorization: str | None = Header(None),
):
    require_key(api_key, authorization)
    body = await json_body(request)
    body["model"] = config.resolve_model(deployment)
    log.info("embeddings  %s -> %s", deployment, body["model"])
    return await forward(request, "/embeddings", body)


@app.get("/openai/models")
@app.get("/openai/deployments")
async def azure_list_models(
    request: Request,
    api_version: str = Query("", alias="api-version"),
    api_key: str | None = Header(None, alias="api-key"),
    authorization: str | None = Header(None),
):
    """Some clients probe this to populate a model dropdown before testing."""
    require_key(api_key, authorization)
    client: httpx.AsyncClient = request.app.state.client
    try:
        upstream = await client.get("/models")
    except httpx.RequestError as exc:
        return upstream_unreachable(exc)
    return JSONResponse(safe_json(upstream), status_code=upstream.status_code)


# --- plain OpenAI passthrough ----------------------------------------------
#
# Free of charge, since we already hold an authenticated upstream client: this
# lets the same tunnel serve clients that speak vanilla OpenAI.


@app.api_route("/v1/{path:path}", methods=["GET", "POST"])
async def openai_passthrough(
    path: str,
    request: Request,
    api_key: str | None = Header(None, alias="api-key"),
    authorization: str | None = Header(None),
):
    require_key(api_key, authorization)
    client: httpx.AsyncClient = request.app.state.client

    if request.method == "GET":
        try:
            upstream = await client.get(f"/{path}")
        except httpx.RequestError as exc:
            return upstream_unreachable(exc)
        return JSONResponse(safe_json(upstream), status_code=upstream.status_code)

    body = await json_body(request)
    if not body.get("model") and config.DEFAULT_MODEL:
        body["model"] = config.DEFAULT_MODEL
    elif body.get("model"):
        body["model"] = config.resolve_model(body["model"])
    return await forward(request, f"/{path}", body)


# --- misc ------------------------------------------------------------------


@app.get("/health")
async def health(request: Request):
    """Unauthenticated: reports shim liveness and whether the upstream answers."""
    client: httpx.AsyncClient = request.app.state.client
    try:
        upstream = await client.get("/models", timeout=5.0)
        reachable, detail = upstream.status_code < 500, f"HTTP {upstream.status_code}"
    except httpx.RequestError as exc:
        reachable, detail = False, str(exc)
    return {
        "status": "ok",
        "upstream": config.UPSTREAM_BASE_URL,
        "upstream_reachable": reachable,
        "upstream_detail": detail,
    }


async def json_body(request: Request) -> dict[str, Any]:
    try:
        body = await request.json()
    except (json.JSONDecodeError, ValueError):
        raise HTTPException(400, "Request body must be JSON.")
    if not isinstance(body, dict):
        raise HTTPException(400, "Request body must be a JSON object.")
    return body


if __name__ == "__main__":
    import uvicorn

    uvicorn.run(app, host=config.HOST, port=config.PORT)
