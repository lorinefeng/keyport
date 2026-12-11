"""在受控 HTTP 上游复验媒体下载、超时、续传和本机文件复用。"""

from collections import defaultdict
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import socket
import subprocess
import sys
from threading import Lock, Thread
from time import sleep


MEDIA = b"0000ftyp-fixture-0123456789"
PART = 12
REQUESTS = defaultdict(list)
LOCK = Lock()


class Upstream(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_POST(self):
        self.do_GET()

    def do_GET(self):
        range_header = self.headers.get("Range")
        with LOCK:
            attempts = REQUESTS[self.path]
            attempts.append((range_header, self.headers.get("If-Range")))
            attempt = len(attempts)
        if self.path == "/first-byte":
            sleep(3.5)
            return
        if self.path == "/forbidden":
            self.send_error(403)
            return
        if self.path == "/http-retry" and attempt < 3:
            self.send_error(503)
            return
        ranged = range_header is not None and self.path != "/range-ignored"
        remaining = MEDIA[PART:] if ranged else MEDIA
        self.send_response(206 if ranged else 200)
        self.send_header("Content-Type", "video/mp4")
        self.send_header("Content-Disposition", 'attachment; filename="clip.mp4"')
        self.send_header("Content-Length", str(len(remaining)))
        if self.path != "/no-etag":
            self.send_header("ETag", '"fixture-v1"')
        if ranged:
            start = PART + int(self.path == "/range-wrong")
            self.send_header("Content-Range", f"bytes {start}-{len(MEDIA) - 1}/{len(MEDIA)}")
        self.end_headers()
        interrupted = {"/resume", "/range-ignored", "/range-wrong", "/no-etag"}
        try:
            if self.path == "/slow":
                for index in range(0, len(MEDIA), 5):
                    self.wfile.write(MEDIA[index:index + 5])
                    self.wfile.flush()
                    sleep(0.65)
            elif self.path == "/stalled":
                self.wfile.write(MEDIA[:PART])
                self.wfile.flush()
                sleep(3.5)
            elif self.path in interrupted and attempt == 1:
                self.wfile.write(MEDIA[:PART])
                self.wfile.flush()
                self.connection.shutdown(socket.SHUT_RDWR)
            else:
                self.wfile.write(remaining)
        except (BrokenPipeError, ConnectionResetError):
            pass


with ThreadingHTTPServer(("127.0.0.1", 0), Upstream) as server:
    Thread(target=server.serve_forever, daemon=True).start()
    subprocess.run([sys.argv[1], "--media-transfer", f"http://127.0.0.1:{server.server_port}"],
                   check=True, timeout=36)

full = (None, None)
resume = (f"bytes={PART}-", '"fixture-v1"')
assert REQUESTS["/resume"] == [full, resume]
assert REQUESTS["/range-ignored"] == REQUESTS["/range-wrong"] == [full, resume, full]
assert REQUESTS["/no-etag"] == [full, full]
assert REQUESTS["/http-retry"] == REQUESTS["/first-byte"] == [full] * 3
assert REQUESTS["/forbidden"] == REQUESTS["/stalled"] == REQUESTS["/slow"] == [full]
assert REQUESTS["/generations/abc/result"] == [full] * 3
assert REQUESTS["/generations/parallel/result"] == [full]
