"""Serves a website build with the headers from its Netlify _headers file, so
the CSP and the rest can be tried locally before a deploy.

    python tools/serve_web.py [build dir] [port]     default: app/build/web 8090

Over plain http on this computer, HSTS and upgrade-insecure-requests are left
out (they only make sense over https); every other header is sent as on Netlify.
"""
import http.server
import os
import sys

root = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "app/build/web")
port = int(sys.argv[2]) if len(sys.argv) > 2 else 8090


def read_rules(path):
    rules, current = [], None
    for line in open(path, encoding="utf-8"):
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if not line[0].isspace():
            current = (line.strip(), [])
            rules.append(current)
        elif current is not None:
            name, _, value = line.strip().partition(":")
            current[1].append((name.strip(), value.strip()))
    return rules


def matches(pattern, path):
    if pattern.endswith("/*"):
        return path.startswith(pattern[:-1])
    return path == pattern


RULES = read_rules(os.path.join(root, "_headers"))


class Handler(http.server.SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=root, **kwargs)

    def end_headers(self):
        path = self.path.split("?", 1)[0]
        for pattern, headers in RULES:
            if matches(pattern, path):
                for name, value in headers:
                    if name == "Strict-Transport-Security":
                        continue
                    if name == "Content-Security-Policy":
                        value = "; ".join(p for p in value.split("; ") if p.strip() != "upgrade-insecure-requests")
                    self.send_header(name, value)
        super().end_headers()


http.server.SimpleHTTPRequestHandler.extensions_map.update({".wasm": "application/wasm", ".js": "text/javascript"})
print(f"serving {root} with its _headers on http://127.0.0.1:{port}/", flush=True)
http.server.ThreadingHTTPServer(("127.0.0.1", port), Handler).serve_forever()
