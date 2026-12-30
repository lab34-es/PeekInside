"""mitmdump addon. stdout is a framed, sanitized feed to the owning PeekInside session."""
import asyncio
import base64
import json
import os
import re
import sys
import time
import zlib
from urllib.parse import unquote

from mitmproxy import ctx

# Vendor metadata is visible by default. Keep credential-bearing fields
# out of both the inspector and exports, regardless of vendor prefix.
PRIVATE_FIELD = re.compile(
    r"(?:^|[-_.])(?:auth(?:orization|entication)?|bearer|credentials?|"
    r"(?:api|access|private|secret|subscription)[-_.]?key|key|password|passwd|"
    r"secrets?|(?:access|refresh|id|csrf|xsrf)?tokens?|session(?:id)?|"
    r"cookies?|signature|assertion|jwt|csrf|xsrf)(?:$|[-_.])", re.I
)
PRIVATE_VALUE = re.compile(r"^\s*(?:Basic|Bearer|Digest|Negotiate|NTLM)\s+\S", re.I)
# Policies and links can include nonces, embedded credentials and signed URLs.
FILTERED = {
    "content-security-policy", "content-security-policy-report-only", "link",
    "permissions-policy", "permissions-policy-report-only", "server-timing",
    "location", "content-location", "referer",
}
LIMIT = 16384


def display_preference(name, value):
    # Match both the preference name and its public format. Keep opaque
    # identifiers and unexpected values out of the capture.
    if len(value) > 100:
        return "•••"
    text = unquote(value)
    if name in ("theme", "li_theme", "li_theme_set") and text in {
        "light", "dark", "system", "auto", "app", "device", "default"
    }:
        return text
    if name in ("lang", "locale") and re.fullmatch(
            r"(?:v=\d&lang=)?[a-zA-Z]{2,3}(?:[-_][a-zA-Z]{4})?(?:[-_][a-zA-Z]{2})?", text):
        return text
    if name == "timezone" and re.fullmatch(
            r"UTC|GMT|(?:Africa|America|Antarctica|Arctic|Asia|Atlantic|Australia|Europe|Indian|Pacific|Etc)"
            r"(?:/[A-Za-z_+0-9-]{1,32}){1,2}", text):
        return text
    return "•••"


def cookie_summary(value, response):
    parts = value.split(";")
    names = []
    for pair in parts[:1] if response else parts:
        name, sep, content = pair.strip().partition("=")
        if sep and re.fullmatch(r"[!#$%&'*+.^_`|~0-9A-Za-z-]+", name):
            names.append(f"{name}={display_preference(name, content)}")
    if not names:
        return "[redacted]"
    if response:
        for attr in parts[1:]:
            attr = attr.strip()
            if re.fullmatch(r"Secure|HttpOnly|Partitioned|SameSite=(?:Strict|Lax|None)", attr, re.I):
                names.append(attr)
    return "; ".join(names)


def header_value(name, value):
    if name in ("cookie", "set-cookie"):
        return cookie_summary(value, name == "set-cookie")
    if name == "access-control-allow-credentials" and value.lower() in ("true", "false"):
        return value
    if PRIVATE_FIELD.search(name) or PRIVATE_VALUE.match(value):
        return "[redacted]"
    if name in FILTERED:
        value = re.sub(r"(?i)'nonce-[^'\s]*", "'nonce-•••", value)
        value = re.sub(r"(//)[^/\s<>'\"?#]*@", r"\1", value)
        return re.sub(r"[?#][^\s<>'\"]*", "", value)
    return value


def send(kind, **fields):
    line = json.dumps(dict(kind=kind, **fields), separators=(",", ":"), ensure_ascii=True)
    sys.__stdout__.write("PEEKINSIDE " + line + "\n")
    sys.__stdout__.flush()


def decode_preview(raw, encoding):
    # Decode from the complete input without expanding an arbitrary response
    # into memory. One extra byte distinguishes an exact fit from truncation.
    limit = LIMIT + 1
    if encoding == "br":
        import brotli
        decoder = brotli.Decompressor()
        data = decoder.process(raw, limit)
        finished = decoder.is_finished()
    elif encoding == "zstd":
        from compression import zstd
        decoder = zstd.ZstdDecompressor(options={zstd.DecompressionParameter.window_log_max: 25})
        data = decoder.decompress(raw, limit)
        finished = decoder.eof
    elif encoding in ("gzip", "x-gzip", "deflate"):
        decoder = zlib.decompressobj(15 if encoding == "deflate" else 31)
        try:
            data = decoder.decompress(raw, limit)
        except zlib.error:
            if encoding != "deflate":
                raise
            decoder = zlib.decompressobj(-15)
            data = decoder.decompress(raw, limit)
        finished = decoder.eof
    else:
        raise ValueError("Unsupported content encoding")
    if not finished and len(data) < limit:
        raise ValueError("Incomplete compressed message")
    return data


def message(part, bodies):
    if part is None:
        return None
    headers = []
    encodings = []
    # Keep duplicates and full values up to the per-message JSON budget.
    # Continue reading encoding headers even if the display budget is spent.
    remaining = 32768
    omitted = 0
    for key, value in part.headers.items(multi=True):
        name = key.lower()
        if name == "content-encoding":
            encodings.append(value.strip().lower())
        line = f"{key}: {header_value(name, value)}"
        cost = len(json.dumps(line)) + 1
        if cost > remaining:
            omitted += 1
            continue
        headers.append(line)
        remaining -= cost
    if omitted:
        headers.append(f"… {omitted} header(s) exceeded the 32 KiB preview limit")
    raw = part.raw_content
    result = payload(raw, headers, bodies)
    encoding = ",".join(encodings)
    if bodies and raw and encoding not in ("", "identity"):
        try:
            decoded = decode_preview(raw, encoding)
        except Exception:
            # Missing codec, malformed stream or unsupported encoding. Preserve
            # the original bytes for Hex without disrupting the proxied request.
            result["decodeFailed"] = True
        else:
            result["decodedBody"] = base64.b64encode(decoded[:LIMIT]).decode()
            result["decodedTruncated"] = len(decoded) > LIMIT
    return result


def payload(raw, headers, bodies):
    return dict(headers=headers, size=len(raw) if raw is not None else None,
                body=base64.b64encode(raw[:LIMIT]).decode() if bodies and raw is not None else None,
                truncated=raw is not None and len(raw) > LIMIT)


class Traffic:
    def __init__(self):
        self.owners = json.loads(os.environ["PEEKINSIDE_OWNERS"])
        self.body_owner = os.environ.get("PEEKINSIDE_BODY_OWNER")
        self.clients = {}
        self.pending = b""

    def running(self):
        asyncio.get_running_loop().add_reader(0, self.control)
        send("ready")

    def control(self):
        # The pipe also provides a lifetime lease if the GUI crashes.
        try:
            chunk = os.read(0, 8192)
            if not chunk:
                asyncio.get_running_loop().remove_reader(0)
                ctx.master.shutdown()
                return
            self.pending += chunk
            while b"\n" in self.pending:
                line, self.pending = self.pending.split(b"\n", 1)
                owners = json.loads(line)
                if not isinstance(owners, dict) or any(not p.isdecimal() or int(p) <= 0 for p in owners):
                    raise ValueError()
                # Never turn an empty PID list into unrestricted local mode.
                if owners.keys() != self.owners.keys():
                    ctx.options.update(mode=["local:" + (",".join(owners) or "0")])
                self.owners = owners
        except Exception:
            send("failed")
            ctx.master.shutdown()

    def client_connected(self, client):
        # Local redirector identity lives on the underlying mitmproxy_rs stream.
        # Pin the instance now, before a long-lived connection can outlive a PID.
        try:
            handler = ctx.master.addons.get("proxyserver").connections[client.id]
            pid = str(handler.transports[client].writer.get_extra_info("pid"))
            self.clients[client.id] = (pid, self.owners[pid])
        except (AttributeError, KeyError, TypeError, ValueError):
            send("unattributed")

    def client_disconnected(self, client):
        self.clients.pop(client.id, None)

    def report(self, client, method, url, start, end, version="", status=None,
               error=None, request=None, response=None):
        identity = self.clients.get(client.id)
        if not identity or self.owners.get(identity[0]) != identity[1]:
            return
        send("transaction", pid=int(identity[0]), owner=identity[1],
             event=dict(time=start, duration=max(0, end - start), method=method[:32],
                        url=url[:2048], status=status, error=error, version=version,
                        tls=client.tls_version, request=request, response=response))

    @staticmethod
    def url(r):
        host = f"[{r.host}]" if ":" in r.host else r.host
        port = "" if (r.scheme, r.port) in (("https", 443), ("http", 80)) else f":{r.port}"
        path = r.path.split("?", 1)[0].split("#", 1)[0]
        return f"{r.scheme}://{host}{port}{path}"

    def preview_enabled(self, client):
        identity = self.clients.get(client.id)
        return bool(identity and self.body_owner and identity[1] == self.body_owner
                    and self.owners.get(identity[0]) == self.body_owner)

    def response(self, flow):
        r, s = flow.request, flow.response
        bodies = self.preview_enabled(flow.client_conn)
        self.report(flow.client_conn, r.method, self.url(r), r.timestamp_start,
                    s.timestamp_end or time.time(), r.http_version, s.status_code,
                    request=message(r, bodies), response=message(s, bodies))

    def error(self, flow):
        r = flow.request
        if r:
            self.report(flow.client_conn, r.method, self.url(r), r.timestamp_start,
                        time.time(), r.http_version, error="HTTP exchange failed",
                        request=message(r, self.preview_enabled(flow.client_conn)))

    def tls_failed_client(self, data):
        client = data.context.client
        self.report(client, "TLS", client.sni or "Unknown host", client.timestamp_start,
                    time.time(), error="TLS handshake failed. Check CA trust or exclude this host.")

    def websocket_message(self, flow):
        msg = flow.websocket.messages[-1]
        part = payload(msg.content, [], self.preview_enabled(flow.client_conn))
        self.report(flow.client_conn, "WS ↑" if msg.from_client else "WS ↓",
                    self.url(flow.request), msg.timestamp, msg.timestamp, "WebSocket",
                    request=part if msg.from_client else None,
                    response=None if msg.from_client else part)


addons = [Traffic()]
