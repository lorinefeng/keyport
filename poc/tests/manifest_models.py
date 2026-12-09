"""用真实回环 HTTP 检查 Manifest 连接探测与模型排除名单。"""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
from threading import Thread
from urllib.parse import urlsplit


def main():
    token = "keyport-probe-fixture-secret"
    model_token = "keyport-model-fixture-secret"
    probes, models = [], []

    class Probe(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            probes.append(("GET", self.path))
            assert self.headers.get("Content-Length") is None
            path = urlsplit(self.path).path.rstrip("/")
            key = self.headers.get("X-Api-Key")
            if path == "/probe-none":
                assert key is None, "无鉴权渠道收到了鉴权头"
                return self.reply(200, b'{"ok":true}', "application/json")
            if key != token:
                return self.reply(401, b'{"error":"unauthorized"}', "application/json")
            if path == "/probe-ok":
                return self.reply(200, b'{"ok":true}', "application/json")
            if path == "/probe-401":
                return self.reply(401, b'{"error":"unauthorized"}', "application/json")
            if path == "/probe-403":
                return self.reply(403, b'{"error":"forbidden"}', "application/json")
            if path == "/probe-404":
                return self.reply(404, b'{"error":"not found"}', "application/json")
            if path == "/probe-500":
                return self.reply(500, b'{"error":"server"}', "application/json")
            if path == "/probe-redirect":
                self.send_response(307)
                self.send_header("Location", "/elsewhere")
                self.end_headers()
                return
            if path == "/probe-large":
                return self.reply(200, b'{"padding":"' + b"a" * (4 * 1024 * 1024) + b'"}', "application/json")
            if path == "/probe-echo":
                return self.reply(200, json.dumps({"echo": token}).encode(), "application/json")
            self.reply(404, b"", "application/json")

        def reply(self, code, body, mime):
            self.send_response(code)
            self.send_header("Content-Type", mime)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    class Models(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def authorized(self):
            return self.headers.get("Authorization") == "Bearer " + model_token

        def do_GET(self):
            models.append(("GET", self.path, None))
            if not self.authorized():
                return self.reply(401, b'{"error":"unauthorized"}', "application/json")
            path = urlsplit(self.path).path
            if path == "/v1/models":
                return self.json_reply({"data": [{"id": "model-a"}, {"id": "model-b"}, {"id": "model-a"}]})
            if path in ("/v1/models/model-a", "/v1/models/model-b"):
                return self.json_reply({"id": path.rsplit("/", 1)[1]})
            if path == "/v1/status":
                return self.json_reply({"ok": True})
            self.reply(404, b"", "application/json")

        def do_POST(self):
            body = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))))
            models.append(("POST", self.path, body.get("model")))
            if not self.authorized():
                return self.reply(401, b'{"error":"unauthorized"}', "application/json")
            if self.path == "/v1/chat/completions":
                return self.json_reply({"model": body["model"], "choices": [{"message": {"content": "ok"}}]})
            self.reply(404, b"", "application/json")

        def reply(self, code, body, mime):
            self.send_response(code)
            self.send_header("Content-Type", mime)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def json_reply(self, value):
            self.reply(200, json.dumps(value).encode(), "application/json")

    boundary = Path(__file__).resolve().parents[2] / ".build/checks/MacOS/boundary"
    with ThreadingHTTPServer(("127.0.0.1", 0), Probe) as probe, ThreadingHTTPServer(("127.0.0.1", 0), Models) as model:
        workers = [Thread(target=server.serve_forever, daemon=True) for server in (probe, model)]
        for worker in workers:
            worker.start()
        try:
            subprocess.run([str(boundary), "--manifest-probe", str(probe.server_port)], check=True, timeout=60)
            subprocess.run([str(boundary), "--model-access", str(model.server_port)], check=True, timeout=60)
        finally:
            for server in (probe, model):
                server.shutdown()
            for worker in workers:
                worker.join()
    assert probes == [("GET", path) for path in ["/probe-ok", "/probe-401", "/probe-403", "/probe-404", "/probe-500",
                                                  "/probe-redirect", "/probe-large", "/probe-echo", "/probe-none", "/probe-ok"]], probes
    # 被排除的模型一次都不能出站；唯一一次 model-b 请求出现在清空名单之后。
    assert models == [("GET", "/v1/models", None), ("POST", "/v1/chat/completions", "model-a"),
                      ("GET", "/v1/models/model-a", None), ("GET", "/v1/models", None),
                      ("POST", "/v1/chat/completions", "model-b"), ("GET", "/v1/models", None),
                      ("POST", "/v1/chat/completions", "model-a"), ("GET", "/v1/models", None)], models


if __name__ == "__main__":
    main()
