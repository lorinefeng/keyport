"""在独立回环端口运行真实文本模型，供资源验收使用。"""
from contextlib import contextmanager
from http.client import HTTPConnection, HTTPException
import json
import os
import re
import socket
import subprocess
from time import monotonic, sleep


class LocalModel:
    def __init__(self, port, token):
        self.port = port
        self.token = token

    def http(self, path, *, token=None, body=None):
        headers = {}
        if token is not None:
            headers["Authorization"] = "Bearer " + token
        if body is not None:
            headers["Content-Type"] = "application/json"
        connection = HTTPConnection("127.0.0.1", self.port, timeout=2)
        try:
            connection.request("POST" if body is not None else "GET", path, body, headers)
            response = connection.getresponse()
            return response.status, response.read()
        finally:
            connection.close()

    def tokens(self):
        status, metrics = self.http("/metrics", token=self.token)
        assert status == 200, "无法读取推理指标"
        match = re.search(rb"^llamacpp:tokens_predicted_total\s+(\S+)$", metrics, flags=re.MULTILINE)
        assert match, "推理进程未提供已生成 Token 数"
        return int(float(match[1]))

    def auth_probe(self):
        request = json.dumps({"model": "stock-room", "messages": [{"role": "user", "content": "Say hello."}]})
        statuses = [self.http("/v1/chat/completions", token=key, body=request)[0] for key in (None, "incorrect")]
        assert statuses == [401, 401], f"上游鉴权未生效 {statuses}"
        return statuses


@contextmanager
def llama_server(executable, model, root, token):
    with socket.socket() as assigned:
        assigned.bind(("127.0.0.1", 0))
        port = assigned.getsockname()[1]
    auth_file = root / "llama-auth"
    with os.fdopen(os.open(auth_file, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as key:
        key.write(token + "\n")
    args = [executable, "--model", model, "--alias", "stock-room", "--host", "127.0.0.1", "--port", str(port),
            "--api-key-file", auth_file, "--metrics", "--ctx-size", "1024", "--parallel", "1",
            "--threads", "3", "--gpu-layers", "0", "--temp", "0", "--seed", "47"]
    log_file = root / "llama.log"
    with log_file.open("wb") as log, subprocess.Popen(args, stdout=log, stderr=log) as process:
        try:
            instance = LocalModel(port, token)
            deadline = monotonic() + 45
            while monotonic() < deadline and process.poll() is None:
                try:
                    if instance.http("/health")[0] == 200:
                        break
                except (OSError, HTTPException):
                    pass
                sleep(0.15)
            else:
                tail = log_file.read_text(errors="replace")[-1200:].replace(token, "[已省略]")
                raise RuntimeError(f"本地推理进程未就绪\n{tail}")
            yield instance
        finally:
            if process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    process.kill()
