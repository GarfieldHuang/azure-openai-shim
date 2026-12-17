"""mitmproxy addon: point Right PDF Pro's AI Assistant at a server of your own.

Right PDF validates the Azure endpoint typed into its settings dialog and
rejects anything that is not `https://<label>.openai.azure.com/`. Disassembly of
`AIAssistant.zxt` (0x100aad20) shows the check is two literal string
comparisons, a `https://` prefix and a `.openai.azure.com/` suffix, run while
the request is *built* rather than only when settings are saved, so there is no
settings-only way around it.

The workaround: type a fake but well-formed Azure hostname, and send the
client's traffic through this addon, which redirects it to wherever the model
actually lives.

Two upstream dialects:

  openai  An OpenAI-compatible server (vLLM, LM Studio, an in-house gateway).
          The addon also translates: Azure's deployment-in-the-path becomes
          `model` in the body, `api-key` becomes `Authorization: Bearer`, and
          the `api-version` query is dropped.

  azure   Something that already speaks Azure, such as this repo's shim. Only
          the destination changes; path, headers and body pass through.

Embeddings can go to a different server from chat (`embed_upstream`), for when
the gateway that serves the chat model has no embedding model. Both use the
same dialect.

    mitmdump -p 8080 -s rightpdf_rewrite.py --ssl-insecure \
        --set upstream=https://host/v1 --set dialect=openai

The client's TLS verification is what makes the CA install necessary: Right
PDF's libcurl imports CRYPT32 and bcrypt and neither OpenSSL library, so it
validates through schannel against the Windows certificate store. See README.md.
"""

from __future__ import annotations

import json
import logging
import os
from urllib.parse import urlsplit

from mitmproxy import ctx, http

log = logging.getLogger(__name__)

# Right PDF requires the endpoint to end in this. Any label works in front of
# it, so requests arrive addressed to a host that need not exist.
AZURE_SUFFIX = ".openai.azure.com"

# Right PDF decides the answer language itself and writes it into the prompt,
# hard, as "assistant only responds in the X language ... regardless of contrary
# instructions". It detects that language with libcld2 (Google's CLD2), which on
# a short Han-only question such as the Chinese for "who wrote the manual"
# routinely answers Japanese - and the model then dutifully answers in Japanese.
#
# There is no setting for this in the client, so the only place to correct it is
# here. Each pair below anchors one slot the language name sits in: everything
# between the prefix and the next suffix is replaced. Anchoring rather than
# replacing language names everywhere keeps the translate feature intact, since
# its target language ("Translate to X") is one the user picked on purpose.
LANGUAGE_SLOTS = [
    ("only responds in the ", " language"),
    ("just proceed in ", "."),
    ("in fulfillment of task requests in ", " language always"),
    ("AI responses will simply be in ", " regardless"),
    ("Please answer me exclusively in ", " even if"),
    ("CONCISE SUMMARY IN ", ":"),
    ("REFINE SUMMARY IN ", ":"),
    ("follow-up questions in ", " "),
]


def force_language(text: str, language: str) -> tuple[str, set[str]]:
    """Rewrite every language slot in `text`, reporting what was displaced."""
    replaced: set[str] = set()
    for prefix, suffix in LANGUAGE_SLOTS:
        out, at = [], 0
        while True:
            start = text.find(prefix, at)
            if start == -1:
                break
            value_at = start + len(prefix)
            end = text.find(suffix, value_at)
            # A slot whose value runs long is not a slot; leave it be rather
            # than rewrite a sentence that merely starts the same way.
            if end == -1 or end - value_at > 40:
                out.append(text[at:value_at])
                at = value_at
                continue
            found = text[value_at:end]
            if found and found != language:
                replaced.add(found)
            out.append(text[at:value_at])
            out.append(language)
            at = end
        out.append(text[at:])
        text = "".join(out)
    return text, replaced


class Upstream:
    """Where one kind of request goes, parsed once from a base URL."""

    def __init__(self, raw: str) -> None:
        if "//" not in raw:
            raw = "https://" + raw
        parts = urlsplit(raw)
        if not parts.hostname:
            raise ValueError(f"cannot read a hostname out of {raw!r}")
        self.scheme = parts.scheme or "https"
        self.host = parts.hostname
        default_port = 80 if self.scheme == "http" else 443
        self.port = parts.port or default_port
        self.base_path = parts.path.rstrip("/")
        # A Host header carries the port unless it is the scheme's default,
        # so an upstream on http://host:8000 is addressed as it expects.
        self.host_header = (
            self.host if self.port == default_port else f"{self.host}:{self.port}"
        )

    def __str__(self) -> str:
        return f"{self.scheme}://{self.host}:{self.port}{self.base_path or '/'}"


class RightPDFRewrite:
    def __init__(self) -> None:
        self.chat: Upstream | None = None
        self.embed: Upstream | None = None
        self.dialect = "openai"
        self.model_map: dict[str, str] = {}

    def load(self, loader) -> None:
        loader.add_option(
            name="upstream",
            typespec=str,
            default=os.getenv("UPSTREAM_URL", ""),
            help="Base URL of the server to redirect to, e.g. https://host/v1",
        )
        loader.add_option(
            name="dialect",
            typespec=str,
            default=os.getenv("UPSTREAM_DIALECT", "openai"),
            help="openai (translate Azure -> OpenAI) or azure (redirect only).",
        )
        loader.add_option(
            name="upstream_key",
            typespec=str,
            default=os.getenv("UPSTREAM_API_KEY", ""),
            help="Bearer token for the upstream. Empty reuses whatever key the "
            "client sent in its api-key header.",
        )
        loader.add_option(
            name="embed_upstream",
            typespec=str,
            default=os.getenv("EMBED_UPSTREAM_URL", ""),
            help="Base URL for embedding requests only. Empty sends them to "
            "upstream along with everything else.",
        )
        loader.add_option(
            name="embed_upstream_key",
            typespec=str,
            default=os.getenv("EMBED_UPSTREAM_API_KEY", ""),
            help="Bearer token for embed_upstream. Empty reuses the client's key.",
        )
        loader.add_option(
            name="answer_language",
            typespec=str,
            default=os.getenv("FORCE_ANSWER_LANGUAGE", ""),
            help="Override the answer language Right PDF detected, e.g. "
            "'Traditional Chinese'. Empty leaves its own detection alone.",
        )
        loader.add_option(
            name="model_map",
            typespec=str,
            default=os.getenv("MODEL_MAP", ""),
            help='JSON mapping deployment name to real model id, e.g. '
            '{"gpt-4o":"qwen3-32b"}. Unmapped names pass through unchanged.',
        )

    def configure(self, updated) -> None:
        if "upstream" in updated:
            raw = ctx.options.upstream.strip()
            if not raw:
                # Fail loudly rather than forward to a host that does not exist
                # - the client would report a network error and you would go
                # looking for the fault in the network.
                raise ValueError(
                    "upstream is required. Pass --set upstream=https://host/v1, "
                    "or set the UPSTREAM_URL environment variable."
                )
            self.chat = Upstream(raw)

        if "embed_upstream" in updated:
            raw = ctx.options.embed_upstream.strip()
            self.embed = Upstream(raw) if raw else None

        if "dialect" in updated:
            value = ctx.options.dialect.strip().lower()
            if value not in ("openai", "azure"):
                raise ValueError(f"dialect must be openai or azure, not {value!r}")
            self.dialect = value

        if "model_map" in updated:
            raw = ctx.options.model_map.strip()
            try:
                self.model_map = json.loads(raw) if raw else {}
            except json.JSONDecodeError as exc:
                raise ValueError(f"model_map is not valid JSON: {exc}") from exc
            if not isinstance(self.model_map, dict):
                raise ValueError("model_map must be a JSON object")

        if updated & {"upstream", "embed_upstream", "dialect", "model_map"} and self.chat:
            log.info("rightpdf: *%s -> %s (%s)", AZURE_SUFFIX, self.chat, self.dialect)
            if self.embed:
                log.info("rightpdf: embeddings -> %s", self.embed)
            for name, model in self.model_map.items():
                log.info("rightpdf: deployment %s -> %s", name, model)

    def request(self, flow: http.HTTPFlow) -> None:
        if not flow.request.pretty_host.endswith(AZURE_SUFFIX):
            return

        seen_as = flow.request.pretty_host
        # Route before the path is rewritten: Azure's path ends in the
        # operation, /openai/deployments/<name>/embeddings.
        is_embedding = tuple(flow.request.path_components[-1:]) == ("embeddings",)
        if is_embedding and self.embed:
            target, key = self.embed, ctx.options.embed_upstream_key
        else:
            target, key = self.chat, ctx.options.upstream_key

        flow.request.host = target.host
        flow.request.port = target.port
        flow.request.scheme = target.scheme
        # Set the Host header separately: assigning `host` only redirects the
        # connection, and a gateway that routes on Host would still see the
        # fake Azure name.
        flow.request.host_header = target.host_header

        if self.dialect == "azure":
            log.info("rightpdf: %s -> %s  %s %s",
                     seen_as, target.host, flow.request.method, flow.request.path)
            return

        deployment = self.translate_path(flow, target.base_path)
        self.translate_auth(flow, key)
        if deployment:
            self.translate_model(flow, deployment)
        self.retarget_language(flow)

        log.info("rightpdf: %s -> %s  %s %s",
                 seen_as, target.host, flow.request.method, flow.request.path)

    def retarget_language(self, flow: http.HTTPFlow) -> None:
        """Replace the answer language Right PDF chose with the configured one."""
        language = ctx.options.answer_language.strip()
        if not language or flow.request.method != "POST" or not flow.request.content:
            return
        try:
            body = json.loads(flow.request.content)
        except ValueError:
            return
        if not isinstance(body, dict) or not isinstance(body.get("messages"), list):
            return

        displaced: set[str] = set()
        touched = False
        for message in body["messages"]:
            if not isinstance(message, dict) or not isinstance(message.get("content"), str):
                continue
            rewritten, replaced = force_language(message["content"], language)
            if rewritten != message["content"]:
                message["content"] = rewritten
                touched = True
            displaced |= replaced

        if touched:
            flow.request.text = json.dumps(body, ensure_ascii=False)
            if displaced:
                log.info("rightpdf: answer language %s -> %s",
                         ", ".join(sorted(displaced)), language)

    def translate_path(self, flow: http.HTTPFlow, base_path: str) -> str:
        """Azure puts the model in the path; OpenAI puts it in the body.

        /openai/deployments/<deployment>/chat/completions?api-version=...
            -> <base>/chat/completions

        Returns the deployment name so the caller can place it in the body.
        Assigning `path` without a query also drops api-version, which an
        OpenAI-compatible server has no use for.
        """
        parts = list(flow.request.path_components)
        deployment = ""

        if len(parts) >= 4 and parts[0] == "openai" and parts[1] == "deployments":
            deployment = parts[2]
            tail = "/".join(parts[3:])
        elif parts[:2] in (["openai", "models"], ["openai", "deployments"]):
            tail = "models"
        else:
            # Anything unrecognised keeps its shape; a 404 from the upstream is
            # a clearer signal than a silently mangled path.
            tail = "/".join(parts)

        flow.request.path = f"{base_path}/{tail}"
        return deployment

    def translate_auth(self, flow: http.HTTPFlow, upstream_key: str) -> None:
        """Azure authenticates with an `api-key` header, OpenAI with a bearer.

        An empty key reuses whatever the client sent, so the key can
        live in Right PDF's own settings (encrypted in the registry) instead of
        in a plaintext config file.
        """
        sent = flow.request.headers.pop("api-key", "")
        key = upstream_key.strip() or sent
        if key:
            flow.request.headers["authorization"] = f"Bearer {key}"

    def translate_model(self, flow: http.HTTPFlow, deployment: str) -> None:
        """Put the deployment name in the body as `model`, mapped if configured."""
        if flow.request.method != "POST" or not flow.request.content:
            return
        try:
            body = json.loads(flow.request.content)
        except ValueError:
            log.warning("rightpdf: body is not JSON, leaving it alone")
            return
        if not isinstance(body, dict):
            return
        body["model"] = self.model_map.get(deployment, deployment)
        flow.request.text = json.dumps(body, ensure_ascii=False)


addons = [RightPDFRewrite()]
