"""Optional local HTTP integration fixture. No external network or third-party modules."""
import http.server
import json
from urllib.parse import urlsplit, parse_qs
import subprocess
import sys
import threading


class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        # Offline wire-format tests only. No provider, account or credential involved.
        if self.path == "/stop":
            self.send_response(307)
            self.send_header("Location", "/not-permitted")
            self.end_headers()
            return
        raw = self.rfile.read(int(self.headers.get("Content-Length", "0")))
        data = json.loads(raw) if raw else None
        if self.path == "/google":
            assert self.headers.get("X-Goog-Api-Key") == "unit-test-only"
            assert self.headers.get("Ocp-Apim-Subscription-Key") is None
            assert data["target"] == "zh-CN" and data["format"] == "text"
            texts = data["q"]
            output = {"data": {"translations": [{"translatedText": "甲" + x} for x in texts]}}
        elif self.path == "/bing":
            assert self.headers.get("Ocp-Apim-Subscription-Key") == "unit-test-only"
            assert self.headers.get("Ocp-Apim-Subscription-Region") == "eastasia"
            assert self.headers.get("X-Goog-Api-Key") is None
            texts = [row["Text"] for row in data]
            output = [{"translations": [{"text": "乙" + x, "to": "zh-Hans"}]} for x in texts]
        else:
            self.send_error(400)
            return
        assert self.headers.get_content_type() == "application/json"
        assert 1 <= len(texts) <= 48
        assert sum(len(x.encode("utf-16-le")) // 2 for x in texts) <= 4000
        blob = json.dumps(output, ensure_ascii=False).encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(blob)))
        self.end_headers()
        self.wfile.write(blob)

    def do_GET(self):
        mime = "text/html"
        if self.path.startswith("/free?"):
            query = parse_qs(urlsplit(self.path).query)
            assert query["tl"] == ["zh-CN"] and "key" not in query
            assert len(self.path) <= 5600 and self.headers.get("X-Goog-Api-Key") is None
            text = query["q"][0]
            if text == "Restricted":
                self.send_response(302)
                self.send_header("Location", "/not-permitted")
                self.end_headers()
                return
            if text.startswith("Sun"):
                assert text == "Sun\nLake"
            mime = "application/json"
            value = "合并" if text == "Merge\nLines" else "\n".join("译" + x for x in text.splitlines())
            body = json.dumps({"sentences": [{"trans": value, "orig": text}]})
        elif self.path == "/":
            body = '<html><head><link rel="alternate" type="application/rss+xml" href="/items.xml"></head><body>Feed</body></html>'
        elif self.path == "/slow.xml":
            import time
            time.sleep(0.25)
            mime = "application/rss+xml"
            body = "<rss><channel><title>Slow source</title><item><title>Slow</title><link>/slow-post</link></item></channel></rss>"
        elif self.path == "/items.xml":
            if self.headers.get("If-None-Match") == '"one"':
                self.send_response(304)
                self.end_headers()
                return
            mime = "application/rss+xml"
            body = "<rss><channel><title>Fixture</title><item><title>Lake</title><link>/post</link><description>Brief</description></item></channel></rss>"
        elif self.path == "/post":
            body = "<article><p>" + ("A longer sentence. " * 15) + "</p><p>Done.</p></article>"
        elif self.path == "/large":
            self.send_response(200)
            self.send_header("Content-Length", str(9 * 1024 * 1024))
            self.end_headers()
            return
        else:
            self.send_error(404)
            return
        data = body.encode("utf-8")
        self.send_response(200)
        self.send_header("Content-Type", mime)
        self.send_header("ETag", '"one"')
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        sys.exit(subprocess.call([*sys.argv[1:], f"http://127.0.0.1:{server.server_port}"]))
    finally:
        server.shutdown()
