"""Run with mitmdump --no-server -s check_codecs.py in a temporary confdir."""
import base64
import gzip
import os
import zlib

from mitmproxy import ctx, http


def running():
    try:
        import brotli
        from compression import zstd

        os.environ["PEEKINSIDE_OWNERS"] = "{}"
        from traffic import message, LIMIT

        html = b"<!doctype html><title>Small page</title>"
        for name, compress in (("br", brotli.compress), ("gzip", gzip.compress),
                               ("deflate", zlib.compress), ("zstd", zstd.compress)):
            for data in (html, b"x" * LIMIT, b"x" * (LIMIT * 10), os.urandom(LIMIT * 2)):
                encoded = compress(data)
                response = http.Response.make(200, encoded, {"content-type": "text/html; charset=utf-8"})
                response.headers["content-encoding"] = name
                result = message(response, True)
                assert base64.b64decode(result["decodedBody"]) == data[:LIMIT]
                assert base64.b64decode(result["body"]) == encoded[:LIMIT]
                assert result["size"] == len(encoded)
                assert result["decodedTruncated"] == (len(data) > LIMIT)
                assert result["truncated"] == (len(encoded) > LIMIT)
                assert response.raw_content == encoded
                private = message(response, False)
                assert private["body"] is None and "decodedBody" not in private
            print(f"{name} passed")
        print("All content encodings passed")
    finally:
        ctx.master.shutdown()
