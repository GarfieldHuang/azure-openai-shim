"""mitmproxy addon: point Right PDF Pro's AI Assistant at this shim.

Right PDF validates the Azure endpoint typed into its settings dialog and
rejects anything that is not `https://<label>.openai.azure.com/` — so a tunnel
URL can never be entered directly. Disassembly of `AIAssistant.zxt` shows the
check is two literal string comparisons (prefix `https://`, suffix
`.openai.azure.com/`) run while the request is *built*, not only when settings
are saved, so there is no settings-only way around it.

The workaround: type a fake but well-formed Azure hostname, and send the
client's traffic through this addon, which rewrites the destination to wherever
the shim actually lives. Right PDF speaks Azure natively and so does the shim,
so only the host has to change — path, headers and body pass through untouched.

    mitmdump -p 8080 -s rightpdf_rewrite.py --ssl-insecure --set shim_target=<host>

The client's TLS verification is what makes this work at all: AIAssistant.zxt
links libcurl against OpenSSL with an OPENSSLDIR that does not exist on disk and
ships no CA bundle, so it cannot be verifying peers. mitmproxy's generated
certificate is therefore accepted without installing anything.

See README.md in this directory for the full setup.
"""

from __future__ import annotations

import logging
import os
from urllib.parse import urlsplit

from mitmproxy import ctx, http

log = logging.getLogger(__name__)

# Right PDF requires the endpoint to end in this. Any label works in front of
# it, so requests arrive addressed to a host that does not exist.
AZURE_SUFFIX = ".openai.azure.com"


def _parse_target(raw: str) -> tuple[str, int]:
    """Accept `host`, `host:port` or a full URL; return (host, port)."""
    raw = raw.strip()
    if "//" not in raw:
        raw = "https://" + raw
    parts = urlsplit(raw)
    if not parts.hostname:
        raise ValueError(f"cannot read a hostname out of {raw!r}")
    return parts.hostname, parts.port or (80 if parts.scheme == "http" else 443)


class RightPDFRewrite:
    def __init__(self) -> None:
        self.host = ""
        self.port = 443
        self.scheme = "https"

    def load(self, loader) -> None:
        loader.add_option(
            name="shim_target",
            typespec=str,
            default=os.getenv("SHIM_TARGET", ""),
            help="Where to send Right PDF's Azure traffic: host, host:port or a "
            "full URL. Defaults to the SHIM_TARGET environment variable.",
        )

    def configure(self, updated) -> None:
        if "shim_target" not in updated:
            return
        raw = ctx.options.shim_target
        if not raw:
            # Fail loudly rather than forward to a host that does not exist —
            # the client would report a network error and you would go looking
            # for the fault in the tunnel.
            raise ValueError(
                "shim_target is required. Pass --set shim_target=<host>, or set "
                "the SHIM_TARGET environment variable."
            )
        self.host, self.port = _parse_target(raw)
        self.scheme = "http" if self.port == 80 else "https"
        log.info(f"rightpdf: *{AZURE_SUFFIX} -> {self.scheme}://{self.host}:{self.port}")

    def request(self, flow: http.HTTPFlow) -> None:
        if not flow.request.pretty_host.endswith(AZURE_SUFFIX):
            return
        seen_as = flow.request.pretty_host
        flow.request.host = self.host
        flow.request.port = self.port
        flow.request.scheme = self.scheme
        # Set the Host header separately: assigning `host` only redirects the
        # connection. Cloudflare routes on Host, so a stale one earns a 404
        # from the tunnel instead of a reply from the shim.
        flow.request.host_header = self.host
        log.info(f"rightpdf: {seen_as} -> {self.host}  {flow.request.method} {flow.request.path}")


addons = [RightPDFRewrite()]
