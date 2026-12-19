#!/usr/bin/env python3
"""Serve only the Hum dev connect page through a private HTTPS reverse proxy."""

import argparse
import http.client
import json
import mimetypes
import re
import ssl
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit


SITE = Path(__file__).resolve().parents[1] / "site"
BACKEND_HOST = "earnest-greyhound-204.eu-west-1.convex.site"
LINK = "/web/devices/link"
ASSETS = {
    "/account/connect": "account/connect/index.html",
    "/account/connect/": "account/connect/index.html",
    **{f"/account/{name}": f"account/{name}" for name in ("connect.js", "shared.js", "config.js", "account.css")},
    **{f"/{name}": name for name in ("icon.png", "app-icon.webp", "inter.woff2")},
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--origin", required=True, help="Exact private HTTPS origin of the proxy")
    parser.add_argument("--port", type=int, default=8769)
    args = parser.parse_args()
    if not re.fullmatch(r"https://[a-zA-Z0-9.-]+(?::[0-9]{1,5})?", args.origin):
        parser.error("--origin must be an HTTPS origin")
    config = json.loads((SITE / "account" / "dev-config.json").read_text())
    publishable_key = config.get("clerkPublishableKey", "")
    if config.get("backendUrl") != f"https://{BACKEND_HOST}" or not re.fullmatch(r"pk_test_[a-zA-Z0-9+/=_-]+", publishable_key):
        parser.error("site/account/dev-config.json must use the Hum dev backend and a Clerk test key")
    public_config = json.dumps({
        "backendUrl": f"https://{BACKEND_HOST}",
        "clerkPublishableKey": publishable_key,
        "siteOrigin": args.origin,
    }).encode()
    proxy_host = urlsplit(args.origin).netloc
    certificates = ssl.create_default_context()
    system_ca_file = Path("/etc/ssl/cert.pem")
    if system_ca_file.is_file():
        certificates.load_verify_locations(cafile=str(system_ca_file))

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def respond(self, status, content_type, body):
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(body)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self):
            path = urlsplit(self.path).path
            if self.headers.get("Host") != proxy_host:
                self.send_error(403)
            elif path == "/account/production-config.json":
                self.respond(200, "application/json", public_config)
            elif path in ASSETS:
                asset = SITE / ASSETS[path]
                self.respond(200, mimetypes.guess_type(asset.name)[0], asset.read_bytes())
            else:
                self.send_error(404)

        def do_POST(self):
            if self.path != "/account/dev-api" + LINK:
                self.send_error(404)
                return
            if self.headers.get("Host") != proxy_host or self.headers.get("Origin") != args.origin:
                self.send_error(403)
                return
            size = self.headers.get("Content-Length", "")
            authorization = self.headers.get("Authorization", "")
            if not size.isdecimal() or not 1 <= int(size) <= 16_384 or not authorization.startswith("Bearer "):
                self.send_error(400)
                return
            upstream = http.client.HTTPSConnection(BACKEND_HOST, timeout=15, context=certificates)
            try:
                upstream.request("POST", LINK, self.rfile.read(int(size)), {
                    "Authorization": authorization,
                    "Content-Type": "application/json",
                    "Origin": "http://localhost:8767",
                })
                reply = upstream.getresponse()
                self.respond(reply.status, "application/json", reply.read(64_000))
            except OSError:
                self.respond(502, "application/json", b'{"message":"Hum sign-in is unavailable."}')
            finally:
                upstream.close()

    with ThreadingHTTPServer(("127.0.0.1", args.port), Handler) as server:
        print(f"Serving {args.origin}/account/connect on loopback port {args.port}", flush=True)
        try:
            server.serve_forever()
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
