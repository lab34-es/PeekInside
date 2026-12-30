"""Offline checks for the exact addon loaded by mitmdump. No external packages."""
import base64
import contextlib
import gzip
import io
import json
import os
import sys
import unittest
from types import SimpleNamespace as Obj
from unittest.mock import patch


class Client:
    id = "cx"
    tls_version = "TLSv1.3"


class Headers:
    def items(self, multi):
        assert multi
        return [("Authorization", "Bearer secret"), ("Set-Cookie", "session=secret"),
                ("X-Custom", "shard-a"), ("Content-Type", "application/json")]


class TrafficTests(unittest.TestCase):
    def setUp(self):
        self.client = Client()
        self.writer = Obj(get_extra_info=lambda key: 42 if key == "pid" else None)
        handler = Obj(transports={self.client: Obj(writer=self.writer)})
        server = Obj(connections={"cx": handler})
        self.mode = []
        ctx = Obj(master=Obj(addons={"proxyserver": server}), options=Obj(update=lambda mode: self.mode.extend(mode)))
        self.output = io.StringIO()
        stack = contextlib.ExitStack()
        self.addCleanup(stack.close)
        stack.enter_context(patch.dict(sys.modules, {"mitmproxy": Obj(ctx=ctx)}))
        stack.enter_context(patch.dict(os.environ, {"PEEKINSIDE_OWNERS": '{"42":"instance"}', "PEEKINSIDE_BODY_OWNER": ""}))
        stack.enter_context(patch.object(sys, "__stdout__", self.output))
        import traffic
        self.addon = traffic.Traffic()
        self.addon.client_connected(self.client)
        r = Obj(headers=Headers(), raw_content=b"secret", host="example.test", port=443,
                scheme="https", path="/api?token=secret", method="GET", http_version="HTTP/2", timestamp_start=10)
        s = Obj(headers=Headers(), raw_content=b"x" * 17000, status_code=200, timestamp_end=10.4)
        self.flow = Obj(client_conn=self.client, request=r, response=s)

    def record(self):
        frame = self.output.getvalue()
        prefix = "PEEKINSIDE "
        self.assertTrue(frame.startswith(prefix))
        return json.loads(frame[len(prefix):])

    def test_sanitized_http(self):
        self.addon.response(self.flow)
        self.assertNotIn("secret", self.output.getvalue())
        record = self.record()
        self.assertEqual((record["pid"], record["owner"]), (42, "instance"))
        self.assertEqual(record["event"]["url"], "https://example.test/api")
        self.assertIsNone(record["event"]["request"]["body"])
        self.assertIn("Content-Type: application/json", record["event"]["request"]["headers"])
        self.assertIn("X-Custom: shard-a", record["event"]["request"]["headers"])

    def test_vendor_headers_are_visible_without_registration(self):
        pairs = [("x-li-pop", "sample"), ("x-li-proto", "http/2"), ("x-li-uuid", "abc"),
                 ("vary", "accept-encoding"), ("cf-cache-status", "HIT"),
                 ("Access-Control-Allow-Credentials", "true"), ("X-New-Vendor", "v" * 600)]
        pairs += [("X-Metric", str(i)) for i in range(50)]
        self.flow.response.headers = Obj(items=lambda multi: pairs)
        self.addon.response(self.flow)
        self.assertEqual(self.record()["event"]["response"]["headers"],
                         [f"{key}: {value}" for key, value in pairs])

    def test_request_security_headers_do_not_enter_event_stream(self):
        keys = ["csrf-token", "X-Csrf-Token", "X-Xsrf-Token", "X-Access-Token",
                "X-Company-Api-Key", "SessionId", "Authorization", "Proxy-Authorization"]
        self.flow.request.headers = Obj(items=lambda multi: [(key, "secret") for key in keys])
        self.addon.response(self.flow)
        self.assertEqual(self.record()["event"]["request"]["headers"],
                         [f"{key}: [redacted]" for key in keys])
        self.assertNotIn("secret", self.output.getvalue())

    def test_header_budget_reports_omissions_and_keeps_later_fields(self):
        pairs = [("X-Large", "a" * 33000), ("X-Trace", "visible")]
        self.flow.response.headers = Obj(items=lambda multi: pairs)
        self.addon.response(self.flow)
        lines = self.record()["event"]["response"]["headers"]
        self.assertEqual(lines[0], "X-Trace: visible")
        self.assertIn("32 KiB preview limit", lines[1])

    def test_opt_in_and_truncation(self):
        self.addon.body_owner = "instance"
        self.addon.response(self.flow)
        response = self.record()["event"]["response"]
        self.assertTrue(response["truncated"])
        self.assertEqual(response["size"], 17000)
        self.assertEqual(len(base64.b64decode(response["body"])), 16384)

    def test_response_metadata_and_private_headers(self):
        names = ["access-control-allow-origin", "age", "content-disposition", "etag",
                 "Last-Modified", "strict-transport-security", "x-vercel-cache", "x-vercel-id",
                 "accept-ch", "alt-svc", "Content-Security-Policy", "link", "permissions-policy",
                 "server-timing", "X-Request-ID", "x-xss-protection"]
        private = ["Cookie", "Set-Cookie", "Authorization", "Proxy-Authorization", "X-Api-Key"]
        pairs = [(key, "example") for key in names] + [(key, "secret") for key in private]
        self.flow.response.headers = Obj(items=lambda multi: pairs)
        self.addon.response(self.flow)
        headers = self.record()["event"]["response"]["headers"]
        for key in names:
            self.assertIn(f"{key}: example", headers)
        self.assertNotIn("secret", self.output.getvalue())

    def test_cookie_names_and_set_cookie_attributes(self):
        self.flow.request.headers = Obj(items=lambda multi: [
            ("Cookie", "session=secret==; theme=secret; malformed; locale="),
            ("cookie", "__Host-id=secret"),
        ])
        self.flow.response.headers = Obj(items=lambda multi: [
            ("Set-Cookie", "session=secret; Path=/secret; HttpOnly; Secure; SameSite=Lax"),
            ("set-cookie", "__Host-id=secret; Secure; Partitioned"),
        ])
        self.addon.response(self.flow)
        event = self.record()["event"]
        self.assertEqual(event["request"]["headers"],
                         ["Cookie: session=•••; theme=•••; locale=•••", "cookie: __Host-id=•••"])
        self.assertEqual(event["response"]["headers"],
                         ["Set-Cookie: session=•••; HttpOnly; Secure; SameSite=Lax",
                          "set-cookie: __Host-id=•••; Secure; Partitioned"])
        self.assertNotIn("secret", self.output.getvalue())

    def test_link_and_policy_hide_embedded_secrets(self):
        policy = "script-src 'nonce-secret' 'self'; " + "https://cdn.test " * 25
        self.flow.response.headers = Obj(items=lambda multi: [
            ("link", "<https://user:secret@example.test/a?token=secret>; rel=preload, </b#secret>; rel=next"),
            ("content-security-policy", policy),
            ("vary", "Accept-Encoding"), ("vary", "User-Agent"),
        ])
        self.addon.response(self.flow)
        headers = self.record()["event"]["response"]["headers"]
        self.assertEqual(headers[0], "link: <https://example.test/a>; rel=preload, </b>; rel=next")
        self.assertEqual(headers[1], "content-security-policy: " + policy.replace("secret", "•••"))
        self.assertEqual(headers[2:], ["vary: Accept-Encoding", "vary: User-Agent"])
        self.assertNotIn("secret", self.output.getvalue())

    def test_only_recognizable_cookie_preferences_are_visible(self):
        pairs = [("cookie", "lang=v=2&lang=en-us; li_theme=dark; li_theme_set=app"),
                 ("cookie", "timezone=Europe%2FMadrid; locale=es_ES"),
                 ("cookie", "session=secret; identity=secret; lang=es&token=secret; theme=secret")]
        self.flow.request.headers = Obj(items=lambda multi: pairs)
        self.addon.response(self.flow)
        self.assertEqual(self.record()["event"]["request"]["headers"], [
            "cookie: lang=v=2&lang=en-us; li_theme=dark; li_theme_set=app",
            "cookie: timezone=Europe/Madrid; locale=es_ES",
            "cookie: session=•••; identity=•••; lang=•••; theme=•••"])
        self.assertNotIn("secret", self.output.getvalue())

    def test_decode_before_clipping_and_preserve_wire_bytes(self):
        self.addon.body_owner = "instance"
        response = self.flow.response
        response.headers = Obj(items=lambda multi: [("Content-Encoding", "GZIP")])
        response.raw_content = gzip.compress(b"a" * 80000)
        self.addon.response(self.flow)
        part = self.record()["event"]["response"]
        self.assertTrue(part["decodedTruncated"])
        self.assertFalse(part["truncated"])
        self.assertEqual(base64.b64decode(part["decodedBody"]), b"a" * 16384)
        self.assertEqual(base64.b64decode(part["body"]), response.raw_content)

    def test_malformed_encoding_preserves_raw_preview(self):
        self.addon.body_owner = "instance"
        self.flow.response.headers = Obj(items=lambda multi: [("Content-Encoding", "gzip")])
        self.flow.response.raw_content = b"invalid"
        self.addon.response(self.flow)
        part = self.record()["event"]["response"]
        self.assertTrue(part["decodeFailed"])
        self.assertEqual(base64.b64decode(part["body"]), b"invalid")
        self.assertNotIn("decodedBody", part)

    def test_websocket(self):
        self.flow.websocket = Obj(messages=[Obj(content=b"secret", from_client=False, timestamp=20)])
        self.addon.websocket_message(self.flow)
        self.assertEqual(self.record()["event"]["version"], "WebSocket")
        self.assertNotIn("secret", self.output.getvalue())

    def test_scope_and_pid_reuse(self):
        with patch.object(os, "read", return_value=b'{"42":"replacement","99":"child"}\n'):
            self.addon.control()
        self.assertEqual(self.mode, ["local:42,99"])
        self.addon.response(self.flow)
        self.assertEqual(self.output.getvalue(), "")

    def test_other_process_is_recorded_without_body_previews(self):
        self.addon.body_owner = "other"
        self.addon.response(self.flow)
        event = self.record()["event"]
        self.assertIsNone(event["request"]["body"])
        self.assertIsNone(event["response"]["body"])
        self.assertNotIn("secret", self.output.getvalue())

    def test_fragmented_account_update_preserves_existing_connection(self):
        owners = {str(i): f"process-{i}" for i in range(1000, 2000)}
        owners["42"] = "instance"
        line = json.dumps(owners).encode() + b"\n"
        with patch.object(os, "read", side_effect=[line[:8192], line[8192:16384], line[16384:]]):
            self.addon.control()
            self.addon.control()
            self.assertEqual(self.mode, [])
            self.addon.control()
        self.assertEqual(self.addon.owners, owners)
        self.assertEqual(self.mode, ["local:" + ",".join(owners)])
        self.addon.response(self.flow)
        self.assertEqual(self.record()["owner"], "instance")

    def test_empty_snapshot_does_not_enable_unrestricted_mode(self):
        with patch.object(os, "read", return_value=b'{}\n'):
            self.addon.control()
        self.assertEqual(self.mode, ["local:0"])
        self.addon.response(self.flow)
        self.assertEqual(self.output.getvalue(), "")

    def test_unknown_owner_never_guessed(self):
        self.addon.client_disconnected(self.client)
        self.writer.get_extra_info = lambda key: None
        self.addon.client_connected(self.client)
        self.addon.response(self.flow)
        self.assertEqual(self.record(), {"kind": "unattributed"})


if __name__ == "__main__":
    unittest.main()
