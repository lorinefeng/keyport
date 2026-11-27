"""通过真实回环 HTTP 验证用 URL 和 Token 导入并调用。"""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
from threading import Thread


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        requests.append(("GET", self.path))
        if self.path == "/v1/redirect":
            self.send_response(302)
            self.send_header("Location", "/changed")
            self.end_headers()
            return
        replies = {"/v1":{"verified":True},"/v1/models":{"data":[{"id":"local-test"}]}}
        self.reply(replies.get(self.path))

    def do_POST(self):
        requests.append(("POST", self.path))
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        expected = {"model":"local-test","messages":[{"role":"user","content":"你好"}],"max_tokens":512,"stream":False}
        message = {"choices":[{"message":{"content":"测试回复"}}]} if self.path == "/v1/chat/completions" and body == expected else None
        self.reply(message)

    def reply(self, value):
        verified = value is not None and self.headers.get("Authorization") == "Bearer synthetic-private-test"
        self.send_response(200 if verified else 403)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(value if verified else {}).encode())

    def log_message(self, *_):
        pass


requests = []
boundary = Path(__file__).resolve().parents[2] / ".build/checks/MacOS/boundary"
with ThreadingHTTPServer(("127.0.0.1", 0), Handler) as server:
    worker = Thread(target=server.serve_forever, daemon=True)
    worker.start()
    try:
        url = f"http://127.0.0.1:{server.server_port}/v1"
        subprocess.run([str(boundary), "--private-api", url], check=True, timeout=40)
        assert requests == [("GET","/v1"),("GET","/v1/models"),("GET","/v1/models"),
                            ("POST","/v1/chat/completions"),("GET","/v1/redirect")], requests
    finally:
        server.shutdown()
        worker.join()
