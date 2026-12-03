"""用回环 HTTP 检查 Manifest 的真实网络编码与响应边界。"""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import struct
import subprocess
from threading import Thread
from urllib.parse import parse_qs, urlsplit


def main():
    token = "keyport-provision-fixture-secret"
    requests = []
    task = "/tenant/v1/tasks/job-7-8"
    video = (Path(__file__).resolve().parent / "fixtures/controlled.mp4").read_bytes()

    class Upstream(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def serve(self):
            requests.append((self.command, self.path))
            if self.headers.get("X-Api-Key") != token:
                return self.reply(401, b"")
            path = urlsplit(self.path)
            body = self.rfile.read(int(self.headers.get("Content-Length", 0)))
            if self.command == "POST" and path.path == "/tenant/v1/tasks":
                assert self.headers["Content-Type"] == "application/json"
                payload = json.loads(body)
                if "background" in payload:
                    assert payload == {"jobs": [{"value": 7}, {"value": 8}], "background": "transparent", "model": "approved-model",
                                       "image": "data:image/png;base64," + "A" * (112 * 1024)}
                    return self.json_reply({"receipt": "transparent-image-received"})
                assert payload == {"jobs": [{"value": 7}, {"value": 8}], "model": "approved-model"}
                return self.json_reply({"receipt": "job-7-8"})
            if self.command == "GET" and path.path == "/tenant/v1/new":
                return self.json_reply({"receipt": "old-key-reused"})
            if self.command == "GET" and path.path == task:
                return self.json_reply(parse_qs(path.query)["fields"])
            if self.command == "PATCH" and path.path == task:
                assert self.headers["Content-Type"] == "application/x-www-form-urlencoded"
                tags = parse_qs(body.decode())["tags"]
                return self.reply(200, " / ".join(tags).encode(), "text/plain; charset=utf-8")
            if self.command == "PUT" and path.path == task:
                return self.json_reply(json.loads(body))
            if self.command in ("DELETE", "HEAD") and path.path == task:
                return self.reply(204, b"")
            if path.path == "/tenant/v1/echo":
                return self.json_reply({"nested": [token]})
            if path.path == "/tenant/v1/redirect":
                self.send_response(307)
                self.send_header("Location", "/unexpected")
                self.end_headers()
                return
            if path.path == "/tenant/v1/video-echo":
                return self.reply(200, video + token.encode(), "video/mp4")
            if path.path == "/tenant/v1/video":
                size = 100 * 1024 * 1024
                self.send_response(200)
                self.send_header("Content-Type", "video/mp4")
                self.send_header("Content-Length", str(size))
                self.end_headers()
                self.wfile.write(video)
                pad = size - len(video)
                self.wfile.write(struct.pack(">I4s", pad, b"free"))
                zeros = b"\0" * 1_048_576
                for offset in range(8, pad, len(zeros)):
                    self.wfile.write(zeros[:pad - offset])
                return
            self.reply(404, b"")

        do_POST = do_GET = do_PATCH = do_PUT = do_DELETE = do_HEAD = serve

        def reply(self, code, body, mime=None):
            self.send_response(code)
            if mime:
                self.send_header("Content-Type", mime)
            self.end_headers()
            self.wfile.write(body)

        def json_reply(self, value):
            self.reply(200, json.dumps(value).encode(), "application/json")

    with ThreadingHTTPServer(("127.0.0.1", 0), Upstream) as server:
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            repo = Path(__file__).resolve().parents[2]
            subprocess.run([repo / ".build/checks/MacOS/boundary", "--provisioning", str(server.server_port)], check=True)
        finally:
            server.shutdown()
    assert [method for method, _ in requests] == ["POST", "POST", "GET", "GET", "PATCH", "PUT", "DELETE", "HEAD",
                                                   "GET", "GET", "GET", "GET"]


if __name__ == "__main__":
    main()
