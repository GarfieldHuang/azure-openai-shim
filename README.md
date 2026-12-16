# azure-openai-shim

Make a local OpenAI-compatible server look like an **Azure OpenAI** resource.

Some apps only expose the settings you need under their *Azure OpenAI* option —
endpoint, key, chat deployment name, embedding deployment name. But Azure's wire
format is not OpenAI's, so pointing that dialog at LM Studio or vLLM just returns
404. This shim sits in between and translates.

|                | OpenAI                     | Azure OpenAI                                          |
| -------------- | -------------------------- | ----------------------------------------------------- |
| Path           | `/v1/chat/completions`     | `/openai/deployments/{deployment}/chat/completions`   |
| Version        | —                          | query `?api-version=2024-02-01`                        |
| Auth           | `Authorization: Bearer sk-…` | `api-key: <key>`                                     |
| Model selected by | `model` in the body     | the deployment name in the path                        |

## What it does

- Accepts Azure-shaped chat / completions / embeddings requests and forwards them
  to any OpenAI-compatible upstream (LM Studio, vLLM, Ollama, llama.cpp).
- Maps **deployment name → real model id**, so a caller can ask for `gpt-4o` and
  transparently get whatever you actually serve.
- Streams SSE through untouched, so streaming clients work.
- Requires an inbound API key — it refuses to start without one, because the
  whole point is putting this behind a public tunnel.
- Also serves plain `/v1/*` for clients that speak vanilla OpenAI, so one tunnel
  covers both dialects.
- Ships a one-command redirector for clients that reject any endpoint whose
  hostname is not Azure's — see [`clients/`](clients/).

## Setup

```bash
uv sync
```

Without `uv`, install the dependencies directly — `pip install -e .` will not
work, since this is an application, not a package (`[tool.uv] package = false`,
no build backend):

```bash
python3 -m venv .venv
.venv/bin/pip install "fastapi>=0.115" "uvicorn[standard]>=0.32" "httpx>=0.27" "python-dotenv>=1.0"
```

```bash
cp .env.example .env
```

Then edit `.env`:

```ini
UPSTREAM_BASE_URL=http://localhost:1234/v1
API_KEYS=sk-local-<paste a long random string here>
DEPLOYMENT_MAP={"gpt-4o":"qwen3-32b","text-embedding-ada-002":"text-embedding-nomic-embed-text-v1.5"}
```

Generate a key:

```bash
python -c "import secrets;print('sk-local-'+secrets.token_hex(24))"
```

`DEPLOYMENT_MAP` is optional — unmapped deployment names pass through unchanged,
so if your callers type the real model id it already works.

## Run

```bash
uv run uvicorn main:app --host 127.0.0.1 --port 9000
```

Or, from a plain venv — `main.py` reads `HOST`/`PORT` from `.env` itself:

```bash
.venv/bin/python main.py
```

To bring up the shim **and** a Cloudflare quick tunnel in one go:

```bash
./start.sh
```

It prints the endpoint and key, and restarts anything already running rather
than stacking duplicates. That matters more than it sounds: a second shim just
dies on `address already in use`, but every extra `cloudflared` opens another
tunnel on its own URL, so a naive `nohup a & nohup b &` quietly leaves you with
one shim and a pile of tunnels.

Restarting means a new `trycloudflare.com` URL each run — the trade for never
serving a stale `.env`. Change `restart_policy()` if you'd rather reuse.

Or use the helper, which generates a key on first run and can start the tunnel
for you:

```bash
powershell -File run.ps1 -Tunnel ngrok
```

Check it:

```bash
curl http://127.0.0.1:9000/health
```

## Exposing it over the internet

Only the machine running the shim needs a tunnel. Callers need nothing installed
— you just give them the URL and a key.

### ngrok

```bash
ngrok http 9000 --request-header-add "ngrok-skip-browser-warning:true"
```

The free tier gives a new random `https://xxxx.ngrok-free.app` on every restart,
and shows an interstitial page to browser-like User-Agents — the
`--request-header-add` flag above suppresses that for clients you don't control.
A paid plan gets you a stable domain.

### Cloudflare Tunnel (free, stable URL, no interstitial)

```bash
cloudflared tunnel --url http://localhost:9000
```

For a permanent hostname on your own domain, create a named tunnel instead of
using the quick `--url` form.

### Tailscale Funnel

```bash
tailscale funnel 9000
```

Best if the callers are people you can add to your tailnet.

## Client settings

For an app's **Azure OpenAI** section:

| Field                   | Value                                              |
| ----------------------- | -------------------------------------------------- |
| 端點 / Endpoint         | `https://xxxx.ngrok-free.app` (no trailing path)   |
| 金鑰 / API key          | one of your `API_KEYS`                              |
| 聊天部署名稱 / Chat deployment | a key from `DEPLOYMENT_MAP`, or a real model id |
| 內嵌部署名稱 / Embedding deployment | your embedding model                    |
| 模型 / Model            | ignored in Azure mode — the deployment name wins    |
| Azure RBAC              | leave **off** — this shim uses key auth             |

Leave the endpoint as the bare origin. The client appends
`/openai/deployments/...` itself.

### Clients that refuse a non-Azure hostname

Some clients validate the endpoint's hostname and reject anything that is not
`*.openai.azure.com`, so no tunnel URL can be typed in at all. The fix is a
local redirector on the client machine: you enter a fake but well-formed Azure
hostname, and it rewrites the destination to this shim.

| Client | Setup |
| --- | --- |
| Right PDF Pro (ZEON) | [`clients/rightpdf/`](clients/rightpdf/) |

The client machine does not need to be the machine running the shim — only the
tunnel URL travels between them.

The Right PDF redirector can also skip this shim entirely and translate Azure to
OpenAI itself, which is the simpler setup when the model already runs somewhere
the client can reach (an on-prem gateway, a server on the same LAN). Set its
`UPSTREAM_DIALECT=openai`; `azure` keeps the shim in the path.

## Routes

| Method   | Path                                              |
| -------- | ------------------------------------------------- |
| POST     | `/openai/deployments/{deployment}/chat/completions` |
| POST     | `/openai/deployments/{deployment}/completions`      |
| POST     | `/openai/deployments/{deployment}/embeddings`       |
| GET      | `/openai/models`, `/openai/deployments`             |
| GET/POST | `/v1/{path}` — plain OpenAI passthrough             |
| GET      | `/health` — unauthenticated liveness check          |

## Security notes

This publishes a GPU to the internet. Before you hand out the URL:

- Use a long random key. The shim rejects anything under 16 characters and
  compares in constant time, but a guessable key is still a guessable key.
- Give each caller a different key so you can revoke one without disrupting the
  rest — `API_KEYS` is a comma-separated list.
- There is **no rate limiting**. If you're exposing this to more than a handful
  of trusted people, put a reverse proxy with rate limits in front, or use
  Tailscale Funnel so only your tailnet can reach it.
- `/health` is deliberately unauthenticated and reveals only whether the upstream
  responds. Remove it if even that bothers you.
- Tunnel URLs are guessable-ish and get scanned. The key is what protects you,
  not the URL's obscurity.

## Troubleshooting

**Client reports 404** — the endpoint field probably has a trailing path. It
should be just the origin.

**404 from the upstream, not the shim** — the deployment name resolved to a model
id LM Studio doesn't have. Check `GET /openai/models` and fix `DEPLOYMENT_MAP`.

**Empty reply from a reasoning model** — `max_tokens` was consumed by reasoning
tokens. Raise it; the visible content comes after the reasoning. Reasoning
budgets vary run to run, so a limit that sometimes works will fail
intermittently — check `usage.completion_tokens_details.reasoning_tokens` and
leave real headroom above it (1500+ for a 30B-class reasoning model).

**Client hangs on streaming** — some corporate proxies buffer SSE. The shim sets
`X-Accel-Buffering: no`, but a proxy in between may ignore it.

**Want to see what a client actually sends** — set `LOG_BODIES=true` in `.env`.
