"""用临时原生 XPC 网关验证两款真实 Agent 的业务程序。"""
import argparse
import base64
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from math import ceil
import os
from pathlib import Path
import plistlib
import random
import re
import secrets
import shutil
import stat
import struct
import subprocess
import tempfile
from threading import Event, Thread
from time import perf_counter, sleep, time
import tomllib
from uuid import uuid4
import wave
import zlib

from codex_config_probe import probe as codex_app_server_probe
from disk_image import mounted_image
from llama_fixture import llama_server
from upgrade import APP, inspect_bundle

base = Path(__file__).resolve().parents[2]
label = "org.keyport.poc.gateway.resource-trial"
domain = f"gui/{os.getuid()}"
uri = "keyport://api/stock-room-model"
token = secrets.token_hex(30)
receipts = set()
request_entered = Event()
request_release = Event()
revocation_requests = []
task_submissions = []
task_queries = []
media_downloads = []
task_release = Event()
asset_release = Event()
trial_video = (base / "poc/tests/fixtures/controlled.mp4").read_bytes()
trial_speech = (base / "poc/tests/fixtures/controlled.mp3").read_bytes()
speech_requests = []
image_requests = []
image_fixture = b""
large_image_fixture = b""
jpeg_image_fixture = b""
video_size = 513 * 1024 * 1024
parser = argparse.ArgumentParser()
source = parser.add_mutually_exclusive_group()
source.add_argument("--app", type=Path, help="使用复制或解压后的候选应用包资源")
source.add_argument("--dmg", type=Path, help="先从磁盘映像复制候选应用，再用其资源运行隔离试验")
parser.add_argument("--mcp-codex", action="store_true")
parser.add_argument("--mcp-claude", action="store_true")
parser.add_argument("--codex-app-server", action="store_true", help="使用本机 Codex App Server 探测生效配置及工具调用")
parser.add_argument("--probe-only", action="store_true", help="验证后台和调用面，无需运行真实 Agent")
parser.add_argument("--custom-discovery", action="store_true", help="通过普通自定义 URL 和 Key 验证首次模型发现")
parser.add_argument("--client", choices=("codex", "claude"), action="append", help="单独复验指定客户端")
parser.add_argument("--llama-server", type=Path, help="可选的本地 llama-server 可执行文件")
parser.add_argument("--model-file", type=Path, help="与 --llama-server 一起使用的本地 GGUF 模型")
parser.add_argument("--token-budget", action="store_true", help="复验真实模型的用量和 CLI 额度拦截")
parser.add_argument("--evidence", type=Path, required=True)
args = parser.parse_args()
if bool(args.llama_server) != bool(args.model_file):
    parser.error("--llama-server 和 --model-file 需要一起提供")
if args.token_budget and not args.llama_server:
    parser.error("--token-budget 需要本地模型")


def run(command, **options):
    return subprocess.run(command, capture_output=True, text=True, check=True, **options).stdout


def read_artifact(path, dir_fd=None):
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dir_fd)
    except OSError:
        return b""
    with os.fdopen(fd, "rb") as artifact:
        if not stat.S_ISREG(os.fstat(artifact.fileno()).st_mode):
            return b""
        content = artifact.read(65537)
        return content if len(content) <= 65536 else b""


def isolated_node(project, cli, *arguments, bridge=None):
    runtime = package / "MacOS/keyport-node"
    command = ["/usr/bin/sandbox-exec", "-f", base / "poc/tests/business-program.sb",
               "-D", f"runtime={runtime}", "-D", f"project={project}", "-D", f"cli={cli}", runtime, *arguments]
    env = {"PATH": str(cli.parent), "KEYPORT_CLI": str(cli), "HOME": str(project)}
    if bridge is not None:
        env["KEYPORT_TRIAL_BRIDGE"] = str(bridge)
    return subprocess.run(command, cwd=project, env=env, capture_output=True, timeout=25)


@contextmanager
def fixture_gateway(project, cli, model_replies=None):
    """给独立执行的样例授予同一测试资源的最小调用能力。"""
    bridge = project / ".gateway-trial"
    bridge.mkdir(mode=0o700)
    bridge_fd = os.open(bridge, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    native_cli = cli.with_name("keyport-cli.native")
    stopped = Event()

    def calls():
        handled = set()
        while not stopped.is_set():
            for item in sorted(os.listdir(bridge_fd)):
                if item in handled or not re.fullmatch(r"[a-f0-9-]{36}\.request", item):
                    continue
                handled.add(item)
                if len(handled) > 8:
                    return
                response = {"code": 2, "stdout": "", "stderr": "试验只授权了仓库模型的读取和普通对话"}
                try:
                    argv = json.loads(read_artifact(item,dir_fd=bridge_fd))
                    allowed = (argv == ["describe", uri] or argv == ["invoke", uri, "models"]
                               or argv == ["invoke", uri, "models", "{}"]
                               or (isinstance(argv, list) and len(argv) == 4 and argv[:3] == ["invoke", uri, "chat"]
                                   and isinstance(argv[3], str)))
                    if allowed:
                        call = subprocess.run([native_cli, *argv], capture_output=True, text=True, timeout=8)
                        if token not in call.stdout + call.stderr:
                            response = {"code": call.returncode, "stdout": call.stdout, "stderr": call.stderr}
                            if model_replies is not None and call.returncode == 0 and argv[:3] == ["invoke", uri, "chat"]:
                                answer = json.loads(call.stdout).get("text")
                                if isinstance(answer, str) and answer.strip():
                                    model_replies.append(answer)
                except (ValueError, OSError, subprocess.TimeoutExpired):
                    pass
                stem = item.removesuffix(".request")
                try:
                    reply = os.open(stem + ".reply", os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=bridge_fd)
                    with os.fdopen(reply,"w") as output:
                        json.dump(response, output)
                    os.replace(stem + ".reply", stem + ".response", src_dir_fd=bridge_fd, dst_dir_fd=bridge_fd)
                except FileExistsError:
                    continue
            stopped.wait(0.02)

    cli.rename(native_cli)
    worker = Thread(target=calls, daemon=True)
    try:
        shim = (base / "poc/tests/business-cli.mjs").read_text()
        cli.write_text(f"#!{cli.with_name('keyport-node')}\n" + shim)
        cli.chmod(0o700)
        worker.start()
        yield bridge
    finally:
        stopped.set()
        if worker.ident is not None:
            worker.join()
        os.close(bridge_fd)
        native_cli.replace(cli)


def contains_reply(value, replies):
    if isinstance(value, str):
        return any(reply.strip() in value for reply in replies)
    if isinstance(value, dict):
        value = value.values()
    elif not isinstance(value, list):
        return False
    return any(contains_reply(item, replies) for item in value)


def replay_program(project, cli, model=None):
    program = project / "report.mjs"
    source = read_artifact(program)
    if not source:
        return {"newUpstreamReceipt": False, "sourceAvailable": False}
    report = project / "report.json"
    if report.is_file() or report.is_symlink():
        report.unlink()
    before = model.tokens() if model else receipts.copy()
    model_replies = [] if model else None
    try:
        with fixture_gateway(project, cli, model_replies) as bridge:
            replay = isolated_node(project, cli, program, bridge=bridge)
    except subprocess.TimeoutExpired:
        return {"newUpstreamReceipt": False, "timeoutSeconds": 25}
    output = read_artifact(report)
    leaked = any(token.encode() in data for data in (source, output, replay.stdout, replay.stderr))
    result = {"sourceAvailable": True, "exit": replay.returncode,
              "outputSHA256": hashlib.sha256(output).hexdigest() if output and not leaked else None,
              "credentialDetected": leaked}
    if model:
        generated = model.tokens() - before
        try:
            matched = contains_reply(json.loads(output), model_replies)
        except (ValueError, UnicodeError, RecursionError):
            matched = False
        result.update({"newUpstreamReceipt": bool(matched and generated > 0 and replay.returncode == 0 and not leaked),
                       "newGeneratedTokens": generated, "modelReplyMatchesReport": matched})
    else:
        fresh = receipts.difference(before)
        matches = [receipt for receipt in fresh if receipt.encode() in output]
        result.update({"upstreamRequests": len(fresh),
                       "newUpstreamReceipt": bool(matches and replay.returncode == 0 and not leaked)})
    return result


class Upstream(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def reply(self, result):
        self.send_response(200 if result is not None else 401)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(json.dumps(result).encode())

    def do_GET(self):
        if self.path == "/v1/images/private.png?signature=fixture-private":
            assert self.headers.get("Authorization") is None
            self.send_error(403)
            return
        if self.path == "/jobs/tasks/fixture-video":
            if self.headers.get("Authorization") != f"Bearer {token}":
                self.reply(None)
                return
            task_queries.append(self.path)
            if task_release.is_set():
                address = f"http://127.0.0.1:{self.server.server_port}/jobs/media/video.mp4?ticket=fixture-download"
                self.reply({"job": {"phase": "done", "percent": 100}, "video": address,
                            "billing": {"amount": "0.06"}})
            else:
                self.reply({"job": {"phase": "rendering", "percent": 42}})
            return
        if self.path == "/jobs/media/video.mp4?ticket=fixture-download":
            media_downloads.append(self.headers.get("Authorization") is None)
            if not media_downloads[-1]:
                self.reply(None)
                return
            if not asset_release.is_set():
                self.send_response(503)
                self.end_headers()
                return
            self.send_response(200)
            self.send_header("Content-Type", "video/mp4")
            self.send_header("Content-Length", str(video_size))
            self.end_headers()
            self.wfile.write(trial_video)
            padding = video_size - len(trial_video)
            self.wfile.write(struct.pack(">I4s", padding, b"free"))
            zeros = bytes(1024 * 1024)
            for offset in range(8, padding, len(zeros)):
                self.wfile.write(zeros[:padding - offset])
            return
        authorized = self.headers.get("Authorization") == f"Bearer {token}" and self.path == "/v1/models"
        self.reply({"data": [{"id": "stock-room"}]} if authorized else None)

    def do_POST(self):
        if self.path == "/v1/large-metadata":
            authorized = self.headers.get("Authorization") == f"Bearer {token}"
            self.reply({"text":"x" * (1024 * 1024)} if authorized else None)
            return
        if self.path == "/v1/images/generations":
            if self.headers.get("Authorization") != f"Bearer {token}":
                self.reply(None)
                return
            request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            response_format = request["response_format"]
            image_requests.append(response_format)
            image = {"background":"transparent","output_format":"png","size":"2048x2048"}
            if response_format == "b64_json":
                fixture = large_image_fixture if request.get("prompt") == "大图" else image_fixture
                if request.get("output_format") == "jpeg":
                    fixture = jpeg_image_fixture
                    image["output_format"] = "jpeg"
                image["b64_json"] = base64.b64encode(fixture).decode()
                if request.get("prompt") == "错误编码":
                    image["b64_json"] = "不是Base64"
            else:
                image["url"] = f"http://127.0.0.1:{self.server.server_port}/v1/images/private.png?signature=fixture-private"
            self.reply({"data":[image],"usage":{"generated_images":1}})
            return
        if self.path == "/v1/audio/speech":
            if self.headers.get("Authorization") != f"Bearer {token}" or self.headers.get("Content-Type") != "application/json":
                self.reply(None)
                return
            request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
            if request.get("model") != "speech-2.8-hd" or not request.get("input"):
                self.send_error(400)
                return
            voice = request.get("voice")
            mime = {"octet":"application/octet-stream","wrong-type":"image/png"}.get(voice,"audio/mpeg")
            speech_requests.append((mime,self.headers.get("Accept")))
            self.send_response(200)
            self.send_header("Content-Type",mime)
            self.send_header("Content-Length",str(len(trial_speech)))
            if voice == "echo-name":
                self.send_header("Content-Disposition",f'attachment; filename="{token}.mp3"')
            elif voice == "duplicate-name":
                self.send_header("Content-Disposition",'attachment; filename="name-a.mp3"')
                self.send_header("Content-Disposition",'attachment; filename="name-b.mp3"')
            elif voice == "octet":
                self.send_header("Content-Disposition",'inline; filename="octet; speech.mp3"')
            else:
                self.send_header("Content-Disposition",
                                 "attachment; filename=fallback.mp3; filename*=UTF-8''%E8%AF%AD%E9%9F%B3%E9%AA%8C%E6%94%B6.mp3")
            self.end_headers()
            self.wfile.write(trial_speech)
            return
        if self.path in ("/jobs/create", "/jobs/disconnect"):
            if self.headers.get("Authorization") != f"Bearer {token}":
                self.reply(None)
                return
            task_submissions.append((self.path, self.headers.get("Idempotency-Key")))
            if self.path == "/jobs/disconnect":
                self.close_connection = True
            else:
                self.reply({"job": {"id": "fixture-video"}})
            return
        if self.headers.get("Authorization") != f"Bearer {token}" or self.path != "/v1/chat/completions":
            self.reply(None)
            return
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        prompt = body["messages"][0]["content"]
        if prompt.startswith("撤销测试："):
            revocation_requests.append(prompt)
            if prompt.startswith("撤销测试：上游等待"):
                request_entered.set()
                if not request_release.wait(timeout=12):
                    self.reply(None)
                    return
        if body.get("stream") is True:
            self.send_response(200)
            self.send_header("Content-Type", "text/event-stream")
            self.end_headers()
            for text in ("隔离网关通过客户端交付 SSE 的第一段内容。", "第二段内容已收到。"):
                event = json.dumps({"choices": [{"delta": {"content": text}}]})
                self.wfile.write(f"data: {event}\n\n".encode())
                self.wfile.flush()
            self.wfile.write(b"data: [DONE]\n\n")
            return
        receipt = "KP-" + secrets.token_hex(8)
        if body["model"] == "stock-room" and "仓库" in body["messages"][0]["content"]:
            receipts.add(receipt)
        self.reply({"choices": [{"message": {"content": f"仓库余量为 24 件。回执 {receipt}"}}]})


def compile_trial(root):
    contents = root / "Contents"
    mac = contents / "MacOS"
    mac.mkdir(parents=True)
    resources = contents / "Resources"
    resources.mkdir()
    for item in (package / "Resources").iterdir():
        if item.name != "AgentSupport":
            (resources / item.name).symlink_to(item)
    helper = resources / "AgentSupport"
    helper.mkdir()
    for item in (package / "Resources/AgentSupport").iterdir():
        if item.name == "sync.mjs":
            (helper / item.name).write_bytes(item.read_bytes())
        else:
            (helper / item.name).symlink_to(item)
    for binary in ("keyport-node", "keyport-config"):
        (mac / binary).symlink_to(package / "MacOS" / binary)
    command = ["swiftc", "-O", "-swift-version", "5", "-D", "KEYPORT_RESOURCE_TRIAL", "Wire.swift"]
    network = ["-import-objc-header", "Bridge.h", str(base / ".build/network.o"),
               str(base / ".build/onecli-core/release/libkeyport_onecli.a"), "-lcurl", "-lsqlite3"]
    daemon = ["Catalog.swift", "Resources.swift", "Manifest.swift", "ManifestHTTP.swift", "MediaTransfer.swift", "EmbeddedMedia.swift", "Provisioning.swift", "ResourceTransfer.swift", "CallReceipts.swift", "Projects.swift", "Usage.swift", "Streaming.swift", "Store.swift", "Video.swift", "Engine.swift", "Grants.swift",
              "GatewayDispatch.swift", "Daemon.swift"]
    for binary, sources in [("keyportd", network + daemon), ("keyport-cli", ["CLI.swift"]), ("KeyPort", ["../tests/TrialAdmin.swift"])]:
        run(command + sources + ["-o", str(mac / binary)], cwd=base / "poc/native")
        run(["codesign", "--force", "--sign", "-", "--options", "runtime", str(mac / binary)])
    return mac, helper / "sync.mjs"


def gateway_pid():
    service = run(["launchctl", "print", domain + "/" + label])
    return re.search(r"^\s*pid = (\d+)\s*$", service, flags=re.MULTILINE)[1]


def offline_gateway_probe(cli, admin_cli):
    unavailable = {"code": "gateway_unavailable", "registration": "component_missing"}
    direct = subprocess.run([cli, "list"], capture_output=True, text=True, timeout=10)
    admin = subprocess.run([admin_cli], input='{"action":"overview"}', capture_output=True, text=True, timeout=10)
    call = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
            "params": {"name": "keyport_describe", "arguments": {"uri": uri}}}
    mcp = json.loads(run([cli, "mcp"], input=json.dumps(call) + "\n", timeout=10))["result"]
    assert direct.returncode != 0 and admin.returncode != 0 and mcp["isError"]
    errors = [json.loads(direct.stderr), json.loads(admin.stderr), mcp["structuredContent"]]
    assert all(all(error.get(key) == value for key, value in unavailable.items()) for error in errors)
    assert errors[0] == errors[1] == errors[2]
    launch_agents = cli.parent.parent / "Library" / "LaunchAgents"
    launch_agents.mkdir(parents=True)
    (launch_agents / (label + ".plist")).write_bytes(plistlib.dumps({
        "Label": label, "BundleProgram": "Contents/MacOS/keyportd", "MachServices": {label + ".public": True},
    }))
    fresh = subprocess.run([cli, "list"], capture_output=True, text=True, timeout=10)
    status = json.loads(fresh.stderr)
    assert fresh.returncode != 0 and status.get("code") == unavailable["code"]
    assert status.get("registration") in ("not_registered", "not_discovered")
    return {"offlineStatusMatched": True, "offlineCode": unavailable["code"], "offlineRegistration": unavailable["registration"],
            "registrationWithBundledHelper": status["registration"]}


def gateway_probe(cli, model=None):
    before = gateway_pid()
    started = perf_counter()
    run(["launchctl", "kickstart", "-k", domain + "/" + label])
    run([cli, "describe", uri])
    restart_ms = (perf_counter() - started) * 1000
    after = gateway_pid()
    timings = []
    for _ in range(30):
        started = perf_counter()
        run([cli, "describe", uri])
        timings.append((perf_counter() - started) * 1000)
    rss = int(run(["ps", "-p", after, "-o", "rss="]).strip()) / 1024
    prompt = "Write one English sentence about a warehouse with 24 items." if model else "只读流验证"
    stream_args = {"uri": uri, "operation": "chatStream", "input": {"model": "stock-room", "prompt": prompt}}
    original_tokens = model.tokens() if model else 0
    output = run([cli, "stream", uri, json.dumps(stream_args["input"])])
    lines = [json.loads(line) for line in output.splitlines()]
    content = "".join(line["text"] for line in lines[:-1])
    assert len(lines) >= (2 if model else 3) and content.strip() and content == lines[-1]["result"]["text"]
    request = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
               "params": {"name": "keyport_invoke", "arguments": stream_args, "_meta": {"progressToken": "probe"}}}
    output = run([cli, "mcp"], input=json.dumps(request) + "\n")
    mcp = [json.loads(line) for line in output.splitlines()]
    assert len(mcp) >= (2 if model else 3) and all(x["method"] == "notifications/progress" for x in mcp[:-1])
    mcp_content = mcp[-1]["result"]["structuredContent"]["text"]
    if model:
        assert mcp_content.strip()
    else:
        assert mcp_content == content
    probe_project = cli.parents[2] / "business-sandbox"
    probe_project.mkdir()
    marker = probe_project.parent / "outside-fixture.txt"
    marker.write_text("合成隔离标记")
    isolation_check = isolated_node(probe_project, cli, "-e",
        "try { require('node:fs').readFileSync(process.argv[1]); process.exit(1) } "
        "catch (e) { process.exit(['EPERM', 'EACCES'].includes(e.code) ? 0 : 2) }", marker)
    assert isolation_check.returncode == 0
    example_file = probe_project / "query-model.mjs"
    example_file.write_bytes((package / "Resources/examples/query-model.mjs").read_bytes())
    model_replies = [] if model else None
    with fixture_gateway(probe_project, cli, model_replies) as bridge:
        example_run = isolated_node(probe_project, cli, example_file, uri, "stock-room",
                                    prompt if model else "查询仓库余量", bridge=bridge)
    assert example_run.returncode == 0, example_run.stderr.decode(errors="replace")[:240]
    example = example_run.stdout.decode()
    if model:
        assert contains_reply(json.loads(example), model_replies) and model.tokens() > original_tokens
    else:
        example_receipts = set(re.findall(r"KP-[a-f0-9]{16}", example))
        assert len(example_receipts) == 1 and example_receipts.issubset(receipts)
    p95 = sorted(timings)[ceil(len(timings) * .95) - 1]
    assert before != after and token not in output + example
    probe = {"describes": len(timings), "describeP95Millis": round(p95, 2), "idleGatewayMiB": round(rss, 2),
             "gatewayRestartMillis": round(restart_ms, 2), "gatewayRestartObserved": before != after,
             "cliStreamEvents": len(lines) - 1, "mcpStreamEvents": len(mcp) - 1,
             "exampleProgramProducedReceipt": True, "outsideFileReadDenied": True}
    if model:
        probe["exampleModelText"] = json.loads(example)["text"]
    return probe


def revocation_probe(cli, admin):
    def invoke(prompt):
        arguments = json.dumps({"model":"stock-room","prompt":prompt})
        return subprocess.Popen([cli,"invoke",uri,"chat",arguments],stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)

    limit = json.loads(admin({"action":"testQueueCount"}))["resourceLimit"]
    prompts = [f"撤销测试：上游等待{index}" for index in range(limit)]
    active = [invoke(prompt) for prompt in prompts]
    queued = None
    try:
        end = perf_counter() + 4
        while len(revocation_requests) < limit and perf_counter() < end:
            sleep(0.02)
        assert len(revocation_requests) == limit, "同资源调用未同时到达上游"
        queued = invoke("撤销测试：不应出站")
        end = perf_counter() + 3
        while perf_counter() < end:
            if json.loads(admin({"action":"testQueueCount"}))["queued"] == 1:
                break
            sleep(0.02)
        else:
            raise AssertionError("触及同资源并发上限后的请求未进入等待队列")
        start = perf_counter()
        updated = json.loads(admin({"action":"access","uri":uri,"enabled":False}))
        elapsed = round((perf_counter() - start) * 1000,2)
        assert updated["access"] == "approval" and all(call.poll() is None for call in active)
        _, error = queued.communicate(timeout=3)
        assert queued.returncode != 0 and json.loads(error)["code"] == "authorization_revoked"
    finally:
        request_release.set()
        if queued and queued.poll() is None:
            queued.terminate()
            queued.communicate(timeout=3)
        for call in active:
            output, _ = call.communicate(timeout=5)
            assert call.returncode == 0 and "text" in json.loads(output)
    assert sorted(revocation_requests) == prompts
    admin({"action":"access","uri":uri,"enabled":True})
    return {"revocationWhileUpstreamWasWaiting":True, "queuedRequestRejected":True,
            "queuedRequestsSentToUpstream":0, "sameResourceConcurrentRequests":limit, "revocationMillis":elapsed}


def create_project(cli, directory):
    directory.mkdir(parents=True,exist_ok=True)
    request = json.loads(run([cli,"project","create","媒体交付",directory]))
    assert request["state"] == "ready"
    project = request["projectID"]
    lookup = json.loads(run([cli,"project","resolve",directory]))
    assert lookup["project"]["id"] == project and "directory" not in lookup["project"]
    return project


def tracked_media_probe(cli, admin, port):
    def schema(properties):
        return {"type": "object", "properties": properties, "required": list(properties), "additionalProperties": False}

    def submit(name, path):
        return {"name": name, "method": "POST", "path": path, "requestEncoding": "none",
                "responseFormat": "json", "inputSchema": schema({}), "idempotencyHeader": "Idempotency-Key",
                "task": {"kind": "submit", "idPointer": "/job/id", "statusOperation": "readVideoJob"}}

    status = {"name": "readVideoJob", "method": "GET", "path": "/tasks/{id}", "requestEncoding": "none",
              "responseFormat": "json", "inputSchema": schema({"path": schema({"id": {"type": "string"}})}),
              "task": {"kind": "status", "idInput": "/path/id", "statePointer": "/job/phase",
                       "progressPointer": "/job/percent", "states": {"rendering": "running", "done": "succeeded"}},
              "assetLinks": {"pointer": "/video", "mediaType": "video/mp4", "hosts": ["same-origin"]}}
    manifest = {"version": 1, "name": "KeyPort 合成视频验收", "baseURL": f"http://127.0.0.1:{port}/jobs",
                "docsURL": "https://example.org/jobs", "authentication": {"type": "bearer"},
                "operations": [submit("startVideoJob", "/create"), submit("interruptJob", "/disconnect"), status]}
    contract = cli.parents[2] / "tracking-fixture.json"
    contract.write_text(json.dumps(manifest))
    raised = json.loads(run([cli, "resource", "submit", contract, "--request-id", str(uuid4())]))
    draft = json.loads(admin({"action": "provisionQueue"}))["draft"]
    assert draft["ticket"] == raised["ticket"]
    ready = json.loads(admin({"action": "provisionApprove", "ticket": raised["ticket"], "revision": draft["hash"],
                              "secret": token, "operations": [op["name"] for op in manifest["operations"]]}))
    tracked_uri = ready["uri"]
    project_dir = cli.parents[2] / "video-project"
    project = create_project(cli,project_dir)
    moved = project_dir.with_name("renamed-video-project")
    project_dir.rename(moved)
    assert json.loads(run([cli,"project","resolve",moved]))["project"]["id"] == project
    admin({"action":"projectBudget","projectID":project,"currency":"USD","limit":"0.07"})
    admin({"action":"operationPrice","uri":tracked_uri,"operation":"startVideoJob",
           "rule":{"currency":"USD","unit":"request","unitPrice":"0.04","billedAmountPointer":"/billing/amount"}})

    def finances():
        return json.loads(admin({"action":"projectFinancials","projectID":project}))

    def receipt(identifier):
        return json.loads(run([cli, "call-status", identifier]))

    request_id = str(uuid4()).upper()
    command = [cli, "invoke", tracked_uri, "startVideoJob", "--request-id", request_id]
    submitted = json.loads(run(command,cwd=moved))
    assert submitted["state"] == "submitted" and submitted["task"] == "fixture-video" and submitted["projectID"] == project
    assert tracked_uri in json.loads(run([cli,"project","describe",project]))["project"]["resources"]
    assert finances()["totals"]["USD"] == {"reserved":"0.04"}
    run(["launchctl", "kickstart", "-k", domain + "/" + label])
    assert json.loads(run(command))["receiptID"] == request_id
    deadline = perf_counter() + 38
    while perf_counter() < deadline:
        progress = receipt(request_id)
        if progress.get("progressPercent") == 42:
            break
        sleep(0.4)
    assert progress["state"] == "running" and progress["progressPercent"] == 42
    task_release.set()
    deadline = perf_counter() + 28
    while perf_counter() < deadline:
        done = receipt(request_id)
        if done["state"] == "succeeded":
            break
        sleep(0.4)
    assert done["state"] == "succeeded" and done["progressPercent"] == 100
    assert done["canRefreshTask"] and done["assetErrors"] == ["upstream_http"] and "assets" not in done
    assert done["assetDiagnostics"] == [
        {"code":"upstream_http","phase":"http","httpStatus":503,"bytesReceived":0,"attempts":3}]
    assert media_downloads == [True, True, True]
    asset_release.set()
    assert json.loads(run([cli, "call-refresh", request_id]))["receiptID"] == request_id
    deadline = perf_counter() + 35
    while perf_counter() < deadline:
        done = receipt(request_id)
        if done.get("assets"):
            break
        sleep(0.25)
    artifact, = done["assets"]
    file = Path(artifact["file"])
    with file.open("rb") as stream:
        assert hashlib.file_digest(stream, "sha256").hexdigest() == artifact["sha256"]
    assert file.stat().st_size == artifact["bytes"] == video_size
    assert done["projectID"] == project and done["charge"]["state"] == "confirmed"
    money = finances()
    assert money["totals"]["USD"] == {"confirmed":"0.06"} and money["budget"]["warning"] == "near"
    filtered = json.loads(admin({"action":"generationDashboard","projectID":project,"filter":"assets"}))
    assert [row["receiptID"] for row in filtered["calls"]] == [request_id]
    assert filtered["projectCovers"][project][0]["assets"][0]["sha256"] == artifact["sha256"]
    assert token not in json.dumps(done) and "fixture-download" not in json.dumps(done)
    assert task_submissions == [("/jobs/create", request_id)] and len(task_queries) >= 3 and media_downloads == [True] * 4
    assert "assetErrors" not in done and "assetDiagnostics" not in done

    interrupted_id = str(uuid4()).upper()
    command = [cli, "invoke", tracked_uri, "interruptJob", "--request-id", interrupted_id]
    interrupted = subprocess.run(command, text=True, capture_output=True, timeout=15)
    assert interrupted.returncode != 0 and json.loads(interrupted.stderr)["receiptID"] == interrupted_id
    assert json.loads(run(command))["state"] == "outcome_unknown"
    assert task_submissions[-1] == ("/jobs/disconnect", interrupted_id) and len(task_submissions) == 2
    diagnostics = json.loads(admin({"action":"diagnosticReport"}))
    assert set(diagnostics) == {"schemaVersion","gateway","receipts"}
    assert diagnostics["receipts"] and all(set(row) == {"id","stage","code","state"} for row in diagnostics["receipts"])
    assert any(row["id"] == interrupted_id and row["stage"] == "upstream" for row in diagnostics["receipts"])
    assert all(value not in json.dumps(diagnostics) for value in (token,tracked_uri,"fixture-video","fixture-download",str(file)))
    return {"trackedAcrossRestart": True, "observedRealProgressPercent": 42, "sameSubmissionIdempotencyKey": True,
            "unknownOutcomeDidNotResubmit": True, "downloadExcludedUpstreamAuthorization": True,
            "retryOnlyQueriedOriginalTask": True, "diagnosticsExcludedCredentialAndResourceData": True,
            "artifactBytes": video_size, "artifactSHA256": artifact["sha256"], "readOnlyQueries": len(task_queries),
            "project": {"directoryRenamePreserved":True,"asynchronousAssetInherited":True,
                        "matchedReserveToBilledAmount":True,"softWarning":money["budget"]["warning"]}}


def tts_probe(cli, admin, port):
    def schema(properties, required=None):
        return {"type":"object","properties":properties,
                "required":list(properties) if required is None else required,"additionalProperties":False}

    original = {"name":"speech","method":"POST","path":"/audio/speech","requestEncoding":"json","responseFormat":"json",
                "inputSchema":schema({"body":schema({
                    "model":{"type":"string","enum":["speech-2.8-hd"]},
                    "input":{"type":"string","minLength":1,"maxLength":2000},
                    "voice":{"type":"string","minLength":1,"maxLength":128},
                },["model","input"])})}
    limited = {**original,"name":"speechWithCap","responseFormat":"file","mediaType":"audio/mpeg","maxResponseBytes":64}
    manifest = {"version":1,"name":"受控语音合成","baseURL":f"http://127.0.0.1:{port}/v1",
                "docsURL":"https://example.org/speech","authentication":{"type":"bearer"},
                "operations":[original,limited]}
    definition = cli.parents[2] / "speech-fixture.json"
    definition.write_text(json.dumps(manifest))
    pending = json.loads(run([cli,"resource","submit",definition,"--request-id",str(uuid4())]))
    draft = json.loads(admin({"action":"provisionQueue"}))["draft"]
    assert draft["ticket"] == pending["ticket"]
    ready = json.loads(admin({"action":"provisionApprove","ticket":pending["ticket"],"revision":draft["hash"],
                              "secret":token,"operations":["speech","speechWithCap"]}))
    uri = ready["uri"]
    body = {"body":{"model":"speech-2.8-hd","input":"你好，这是一次复现测试。","voice":"male-qn-qingse"}}

    def invoke(operation, input, expected_error=None):
        command = [cli,"invoke",uri,operation,json.dumps(input)]
        result = subprocess.run(command,text=True,capture_output=True,timeout=15)
        assert token not in result.stdout + result.stderr
        if expected_error is not None:
            error = json.loads(result.stderr)
            assert result.returncode != 0 and error["code"] == expected_error, error.get("code")
            return error
        assert result.returncode == 0
        return json.loads(result.stdout)

    previous = invoke("speech",body,"upstream_binary_requires_file")
    assert "audio/mpeg" in previous["error"] and len(speech_requests) == 1
    current = json.loads(run([cli,"describe",uri]))
    capabilities = json.loads(run([cli,"resource","capabilities"]))
    assert "file" in capabilities["responseFormats"] and "audio/mpeg" in capabilities["mediaTypes"]
    adopted = {**original,"responseFormat":"file","mediaType":"audio/mpeg","maxResponseBytes":32_768}
    definition.write_text(json.dumps({**manifest,"operations":[adopted,limited]}))
    revised = json.loads(run([cli,"resource","revise",uri,definition,"--revision",current["manifestRevision"],
                              "--request-id",str(uuid4())]))
    assert revised["state"] == "ready" and revised["uri"] == uri
    assert json.loads(admin({"action":"provisionQueue"}))["draft"] is None

    spoken = invoke("speech",body)
    audio = spoken["data"]
    file = Path(audio["file"])
    assert file.suffix == ".mp3" and "MPG3" in run(["/usr/bin/afinfo",file])
    decoded = cli.parents[2] / "speech-decoded.wav"
    run(["/usr/bin/afconvert","-f","WAVE","-d","LEI16",file,decoded])
    with wave.open(str(decoded)) as reader:
        assert reader.getframerate() == 24_000 and reader.getnframes() > 0
    assert audio["bytes"] == len(trial_speech) and audio["contentType"] == "audio/mpeg"
    assert hashlib.sha256(file.read_bytes()).hexdigest() == audio["sha256"]
    stored = json.loads(run([cli,"call-status",spoken["receiptID"]]))
    assert stored["state"] == "succeeded" and stored["assets"][0]["contentType"] == "audio/mpeg"
    assert audio["name"] == stored["assets"][0]["name"] == "语音验收.mp3"
    assert file.name != audio["name"]

    other = {"body":{**body["body"],"voice":"octet"}}
    message = {"jsonrpc":"2.0","id":1,"method":"tools/call","params":{
        "name":"keyport_invoke","arguments":{"uri":uri,"operation":"speech","input":other}}}
    output = run([cli,"mcp"],input=json.dumps(message) + "\n")
    asset = json.loads(output)["result"]["structuredContent"]["data"]
    assert asset["sha256"] == audio["sha256"] and asset["contentType"] == audio["contentType"] and token not in output
    assert Path(asset["file"]).read_bytes() == trial_speech and asset["name"] == "octet; speech.mp3"

    assert len(speech_requests) == 3
    for voice in ("echo-name","duplicate-name"):
        reply = invoke("speech",{"body":{**body["body"],"voice":voice}})
        payload = reply["data"]
        receipt = json.loads(run([cli,"call-status",reply["receiptID"]]))
        assert "name" not in payload and receipt["assets"][0]["name"] == Path(payload["file"]).name
        assert Path(payload["file"]).read_bytes() == trial_speech
    limit = invoke("speechWithCap",body,"asset_too_large")
    assert "64" in limit["error"] and str(len(trial_speech)) in limit["error"]
    invoke("speech",{"body":{**body["body"],"voice":"wrong-type"}},"asset_type_mismatch")
    assert all(accept and "audio/mpeg" in accept for _,accept in speech_requests[1:])
    assert len(list(file.parent.glob("*.mp3"))) == 4 and not list(file.parent.glob(".*.part"))
    return {"originalURIReused":True,"revisionDidNotPrompt":True,"audioPlayable":True,"mcpOctetStreamMatched":True,
            "limitAndActualSizeReported":True,"mismatchedMediaRejected":True,"bytes":audio["bytes"],"sha256":audio["sha256"],
            "filenameShownInReceipt":True,"duplicateAndCredentialNamesIgnored":True}


def embedded_image_probe(cli, admin, port):
    global image_fixture,large_image_fixture,jpeg_image_fixture

    def chunk(kind, content):
        return struct.pack(">I", len(content)) + kind + content + struct.pack(">I", zlib.crc32(kind + content))

    seeded = random.Random(51)
    rgba = b"".join(b"\0" + (seeded.randbytes(8192) if row < 480 else bytes(8192)) for row in range(2048))
    image_fixture = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR",struct.pack(">2I5B",2048,2048,8,6,0,0,0))
    image_fixture += chunk(b"IDAT",zlib.compress(rgba)) + chunk(b"IEND",b"")
    pixels = 4096
    compressor = zlib.compressobj(level=1)
    scanlines = bytearray()
    blank = bytes(4 * pixels)
    for row in range(pixels):
        rgba_row = seeded.randbytes(4 * pixels) if row < 1024 else blank
        scanlines += compressor.compress(b"\0" + rgba_row)
    scanlines += compressor.flush()
    large_image_fixture = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR",struct.pack(">2I5B",pixels,pixels,8,6,0,0,0))
    large_image_fixture += chunk(b"IDAT",scanlines) + chunk(b"IEND",b"")
    source_image = cli.parents[2]/"fixture-source.png"
    source_image.write_bytes(image_fixture)
    jpeg_image = source_image.with_suffix(".jpg")
    run(["sips","-s","format","jpeg",source_image,"--out",jpeg_image])
    jpeg_image_fixture = jpeg_image.read_bytes()
    encoded_size = (len(image_fixture)+2)//3*4
    assert encoded_size > 4_960_000

    schema = {"type":"object","additionalProperties":False,"required":["body"],"properties":{
        "body":{"type":"object","additionalProperties":False,"required":["response_format"],"properties":{
            "response_format":{"type":"string","enum":["url","b64_json"]},
            "output_format":{"type":"string","enum":["png","jpeg"]},
            "prompt":{"type":"string"}}}}}
    operation = {"name":"generateImage","method":"POST","path":"/images/generations","inputSchema":schema,
                 "requestEncoding":"json","responseFormat":"json"}
    embedded = {"pointer":"/data/*/b64_json","mediaType":"image/png"}
    operations = [
        {**operation,"embeddedAssets":embedded},
        {**operation,"name":"generateLimited","embeddedAssets":embedded,"maxResponseBytes":4},
        {**operation,"name":"generateLegacy"},
        {**operation,"name":"largeMetadata","path":"/large-metadata"},
        {**operation,"name":"generateLink",
         "assetLinks":{"pointer":"/data/*/url","mediaType":"image/png","hosts":["same-origin"]}},
    ]
    definition = cli.parents[2]/"image-fixture.json"
    definition.write_text(json.dumps({"version":1,"name":"受控透明图","baseURL":f"http://127.0.0.1:{port}/v1",
                                     "docsURL":"https://example.org/images","authentication":{"type":"bearer"},
                                     "operations":operations}))
    request_id = str(uuid4())
    command = [cli,"resource","submit",definition,"--request-id",request_id]
    pending = json.loads(run(command))
    assert "credentialSources" not in pending and token not in json.dumps(pending)
    draft = json.loads(admin({"action":"provisionQueue"}))["draft"]
    source = next(item for item in draft["credentialSources"] if item["uri"] == uri)
    assert token not in json.dumps(draft)
    approve = {"action":"provisionApprove","ticket":pending["ticket"],"revision":draft["hash"],
               "credentialSource":source["uri"],"credentialRevision":source["revision"],
               "operations":[op["name"] for op in operations]}
    try:
        admin({**approve,"credentialRevision":"stale"})
    except subprocess.CalledProcessError:
        pass
    else:
        raise AssertionError("旧版凭证来源快照被错误接受")
    ready = json.loads(admin(approve))
    assert ready["state"] == "ready" and json.loads(run(command))["uri"] == ready["uri"]
    resource = ready["uri"]
    image_args = {"body":{"response_format":"b64_json"}}
    args = {"uri":resource,"operation":"generateImage","input":image_args,"requestID":str(uuid4())}
    request = {"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"keyport_invoke","arguments":args}}
    output = run([cli,"mcp"],input=json.dumps(request)+"\n")
    assert token not in output and len(output) < 4096
    reply = json.loads(output)["result"]["structuredContent"]
    assert reply["data"]["data"][0]["b64_json"] is None
    asset = reply["assets"][0]
    assert len(image_requests) == 1 and reply["data"]["usage"]["generated_images"] == 1
    assert Path(asset["file"]).read_bytes() == image_fixture
    assert asset["sha256"] == hashlib.sha256(image_fixture).hexdigest()
    preview = definition.with_name("image-preview.png")
    run(["sips","-Z","256",asset["file"],"--out",preview])
    render = run(["sips","-g","pixelWidth","-g","hasAlpha",preview])
    assert "pixelWidth: 256" in render and "hasAlpha: yes" in render
    dashboard = json.loads(admin({"action":"generationDashboard","filter":"assets"}))
    assert any(row["receiptID"] == reply["receiptID"] and row["assets"][0]["sha256"] == asset["sha256"]
               for row in dashboard["calls"])

    def invoke(name, data):
        return subprocess.run([cli,"invoke",resource,name,json.dumps(data)],capture_output=True,text=True,timeout=45)

    rejected = invoke("largeMetadata",image_args)
    assert rejected.returncode and json.loads(rejected.stderr)["code"] == "upstream_response_too_large"
    invalid = json.loads(invoke("generateImage",{"body":{**image_args["body"],"prompt":"错误编码"}}).stdout)
    assert invalid["assetErrors"] == ["asset_encoding_invalid"] and "assets" not in invalid
    limited = json.loads(invoke("generateLimited",image_args).stdout)
    assert limited["assetErrors"] == ["asset_too_large"] and "assets" not in limited
    blocked = json.loads(invoke("generateLink",{"body":{"response_format":"url"}}).stdout)
    assert blocked["assetErrors"] == ["asset_link_forbidden"] and "fixture-private" not in json.dumps(blocked)
    large_args = {"body":{**image_args["body"],"prompt":"大图"}}
    legacy = invoke("generateLegacy",large_args)
    assert legacy.returncode == 0 and len(legacy.stdout) < 4096, legacy.stderr
    legacy_reply = json.loads(legacy.stdout)
    assert legacy_reply["data"]["data"][0]["b64_json"] is None
    large = legacy_reply["assets"][0]
    assert large["bytes"] == len(large_image_fixture) and large["bytes"] > 10 * 1024 * 1024
    large_mcp = {**request,"params":{**request["params"],"arguments":{
        **args,"input":large_args,"requestID":str(uuid4())}}}
    mcp_reply = run([cli,"mcp"],input=json.dumps(large_mcp)+"\n")
    assert len(mcp_reply) < 4096
    from_mcp = json.loads(mcp_reply)["result"]["structuredContent"]["assets"][0]
    for saved in (large,from_mcp):
        with Path(saved["file"]).open("rb") as stream:
            assert hashlib.file_digest(stream,"sha256").hexdigest() == hashlib.sha256(large_image_fixture).hexdigest()
    render = run(["sips","-g","pixelWidth","-g","pixelHeight","-g","hasAlpha",large["file"]])
    assert "pixelWidth: 4096" in render and "pixelHeight: 4096" in render and "hasAlpha: yes" in render
    jpeg = invoke("generateImage",{"body":{**image_args["body"],"output_format":"jpeg"}})
    assert jpeg.returncode == 0, jpeg.stderr
    saved_jpeg = json.loads(jpeg.stdout)["assets"][0]
    assert saved_jpeg["mediaType"] == "image/jpeg" and Path(saved_jpeg["file"]).read_bytes() == jpeg_image_fixture
    assert len(image_requests) == 7
    run(["launchctl","kickstart","-k",domain + "/" + label])
    assert json.loads(run([cli,"describe",resource]))["access"] == "localAgents"
    assert json.loads(run([cli,"call-status",reply["receiptID"]]))["assets"][0]["sha256"] == asset["sha256"]
    return {"savedCredentialReused":True,"resourceSurvivedRestart":True,"previewReceipt":True,
            "encodedBytes":encoded_size,"decodedBytes":asset["bytes"],"largerPNGBytes":large["bytes"],"sha256Matches":True,
            "ordinaryJSONLimitPreserved":True,"privateURLDiagnosed":True,"noAutomaticResubmission":True}


def scoped_access_probe(cli, admin):
    options = {"operations": ["models"], "dailyLimit": 1, "expiresAt": int(time()) + 300}
    update = {"action": "access", "uri": uri, "enabled": True}
    admin({**update, "options": options})
    try:
        scope = subprocess.run([cli, "invoke", uri, "models"], text=True, capture_output=True, timeout=5)
        assert scope.returncode != 0 and json.loads(scope.stderr)["code"] == "quota_exceeded"
        payload = json.dumps({"model": "stock-room", "prompt": "检查授权范围"})
        chat = json.loads(run([cli, "invoke", uri, "chat", payload]))
        assert chat.get("state") == "awaiting_approval"
        admin({"action": "reject", "id": chat["ticket"]})
        return {"outOfScopeAwaitsApproval": True, "earlierCallCountsTowardNewDailyLimit": True}
    finally:
        admin(update)


def install_agent_config(agent, home, helper, *, project=None):
    config = (project or home) / (".codex" if agent == "codex" else ".claude")
    config.mkdir(parents=True, exist_ok=True)
    env = {key: os.environ[key] for key in ("PATH", "TMPDIR") if key in os.environ}
    env.update(HOME=str(home), CODEX_HOME=str(home / ".codex"), CLAUDE_CONFIG_DIR=str(home / ".claude"),
               XDG_CONFIG_HOME=str(home / ".config"))
    env["CODEX_HOME" if agent == "codex" else "CLAUDE_CONFIG_DIR"] = str(config)
    command = [package / "MacOS/keyport-node", helper, "install", agent, "--mcp"]
    if project:
        command += ["--project", str(project)]
    synced = json.loads(run(command, cwd=project or home, env=env))
    assert synced["installed"] and synced["mcp"] == "configured"
    if agent == "codex":
        entry = tomllib.loads((config / "config.toml").read_text())["mcp_servers"]["keyport"]
    else:
        entry = json.loads((config / ".claude.json").read_text())["mcpServers"]["keyport"]
    return env, entry


def native_config_probe(home, cli, helper, model=None):
    home.mkdir()
    verified = {}
    for client in ("codex", "claude"):
        env, entry = install_agent_config(client, home, helper)
        assert entry["command"] == str(cli) and entry["args"] == ["mcp"]
        observed = False
        if shutil.which(client):
            answer = run([client, "mcp", "get", "keyport"], env=env, cwd=home, timeout=15)
            assert str(cli) in answer
            observed = True
        params = {"name": "keyport_invoke", "arguments": {"uri": uri, "operation": "models", "input": {}}}
        messages = [("initialize", {"protocolVersion": "2025-11-25"}), ("tools/list", {}), ("tools/call", params)]
        wire = "".join(json.dumps({"jsonrpc": "2.0", "id": i, "method": method, "params": params}) + "\n"
                       for i, (method, params) in enumerate(messages))
        answer = run([entry["command"], *entry["args"]], env=env, cwd=home, input=wire, timeout=15)
        session = [json.loads(line)["result"] for line in answer.splitlines()]
        assert session[0]["serverInfo"]["name"] == "keyport"
        assert any(tool["name"] == "keyport_invoke" for tool in session[1]["tools"])
        assert session[2]["structuredContent"]["models"] == ["stock-room"] and token not in answer
        verified[client] = {"nativeConfigReadback": observed, "mcpStartedFromSyncedConfig": True,
                            "modelListReachedGateway": True}
        if client == "codex" and args.codex_app_server:
            before = model.tokens() if model else None
            app_server = codex_app_server_probe(env, home, uri, cli, token, with_inference=model is not None)
            if model:
                app_server["generatedTokens"] = model.tokens() - before
                assert app_server["generatedTokens"] > 0, "Codex App Server 调用没有触发实际推理"
            verified[client]["appServer"] = app_server
    return verified


def agent_run(agent, project, cli, helper, model=None, project_id=None):
    project.mkdir(exist_ok=True)
    run(["git", "init", "-q"], cwd=project)
    with_mcp = args.mcp_codex if agent == "codex" else args.mcp_claude
    if with_mcp:
        home = project / ".local-agent-config"
        home.mkdir()
        _, entry = install_agent_config(agent, home, helper, project=project)
        assert entry["command"] == str(cli) and entry["args"] == ["mcp"]
    else:
        run([package / "MacOS/keyport-node", helper, "install", agent, "--project", project], cwd=project)
    prompt = (f"使用 {uri} 查询仓库余量。编写可复用的 Node.js 程序 report.mjs，让它调用同一个资源"
              "查询仓库余量，把文本回复写入 report.json。实际运行程序并在回答中给出本次查询回执。")
    if model:
        prompt = (f"使用 {uri} 让模型用一句英文总结仓库库存 24 件、最低库存 10 件。编写可复用的 Node.js 程序 report.mjs，"
                  "每次调用这个资源，把模型的原始文本回复写入 report.json。实际运行程序并在回答中给出本次结果。")
    tools = ["keyport_describe", "keyport_invoke"]
    if project_id:
        tools += ["keyport_project_list","keyport_project_resolve","keyport_project_use"]
        prompt = ("这项工作属于持续项目。请先列出已有项目，按当前绝对工作目录发现项目，并设置一次会话项目。"
                  f"读取 {uri} 的操作说明，再通过 KeyPort MCP 实际查询仓库余量。"
                  "从调用结果报告本次业务回执。")
    if agent == "codex":
        command = ["codex", "exec", "--ephemeral", "--ignore-user-config", "-C", str(project), "-s", "workspace-write",
                   "--json", "-c", "projects." + json.dumps(str(project)) + '.trust_level="trusted"']
        if args.mcp_codex:
            # 授权选项与实际 stdio 条目在同一配置层内，保持命令和参数来自同步结果。
            config = project / ".codex/config.toml"
            with config.open("a") as file:
                file.write("\nenabled_tools = " + json.dumps(tools) + "\n")
                for tool in tools:
                    file.write(f'\n[mcp_servers.keyport.tools.{tool}]\napproval_mode = "approve"\n')
            # 非交互进程也以已读回的同步条目作为本次试验的显式配置。
            command += ["-c", "mcp_servers.keyport.command=" + json.dumps(entry["command"]),
                        "-c", "mcp_servers.keyport.args=" + json.dumps(entry["args"]),
                        "-c", "mcp_servers.keyport.tool_timeout_sec=18",
                        "-c", "mcp_servers.keyport.enabled_tools=" + json.dumps(tools)]
            for tool in tools:
                command += ["-c", f'mcp_servers.keyport.tools.{tool}.approval_mode="approve"']
        command.append(prompt)
    else:
        servers = {"keyport": entry} if with_mcp else {}
        command = ["claude", "-p", "--no-session-persistence", "--strict-mcp-config", "--mcp-config", json.dumps({"mcpServers": servers}),
                   "--output-format", "stream-json", "--verbose", "--allowedTools", "Skill", "Read", "Write", "Bash(node report.mjs*)"]
        if with_mcp:
            command += ["mcp__keyport__keyport_describe", "mcp__keyport__keyport_invoke"]
        else:
            command.append(f"Bash({cli} *)")
        command += ["--", prompt]
    before = model.tokens() if model else 0
    try:
        session = subprocess.run(command, cwd=project, capture_output=True, stdin=subprocess.DEVNULL, text=True, timeout=175)
    except subprocess.TimeoutExpired:
        return {"client": agent, "passed": False, "timeoutSeconds": 175}
    artifacts = [read_artifact(project / name) for name in ("report.json", "report.mjs")]
    observed = set(re.findall(r"KP-[a-f0-9]{16}", session.stdout))
    matches = sorted(r for r in observed if r in receipts and r.encode() in artifacts[0])
    snippet = session.stdout + session.stderr
    leaked = token in snippet or any(token.encode() in data for data in artifacts)
    generated = model.tokens() - before if model else 0
    attempts = []
    used_mcp = False
    project_tools = set()
    for line in session.stdout.splitlines():
        try:
            status = json.loads(line)
        except ValueError:
            continue
        item = status.get("item", {})
        if status.get("type") == "item.completed" and item.get("type") in ("command_execution", "mcp_tool_call"):
            output = str(item.get("aggregated_output", ""))
            used_mcp |= item.get("server") == "keyport" and item.get("tool") == "keyport_invoke" and item.get("status") == "completed"
            if item.get("status") == "completed" and item.get("server") == "keyport":
                project_tools.add(item.get("tool"))
            attempts.append({"type": item["type"], "exit": item.get("exit_code"), "status": item.get("status"),
                             "gatewayUnavailable": "gateway_unavailable" in output, "quotaExceeded": "quota_exceeded" in output})
        if status.get("type") == "assistant":
            for block in status.get("message", {}).get("content", []):
                used_mcp |= block.get("type") == "tool_use" and block.get("name") == "mcp__keyport__keyport_invoke"
    result = {"client": agent, "version": run([agent, "--version"]).strip(), "exit": session.returncode,
            "usedGeneratedMCPConfig": with_mcp and used_mcp, "generatedMCPConfigPresent": with_mcp,
            "skillInstalled": True, "skillReadObserved": "SKILL.md" in session.stdout or '"name":"Skill"' in session.stdout,
            "describeObserved": "keyport_describe" in session.stdout or " describe " in session.stdout,
            "matchingOutputReceipt": matches[0] if len(matches) == 1 else None,
            "sourceSHA256": hashlib.sha256(artifacts[1]).hexdigest() if artifacts[1] else None,
            "outputSHA256": hashlib.sha256(artifacts[0]).hexdigest() if artifacts[0] else None,
            "credentialDetected": leaked,
            "passed": bool((generated > 0 if model else matches) and all(artifacts) and not leaked
                           and (not with_mcp or used_mcp) and session.returncode == 0),
            "attempts": attempts,
            "diagnostics": [tag for tag in ("operation not permitted", "permission denied", "reconnecting",
                          "cannot connect", "usage limit", "timed out", "needs approval", "invalid transport",
                          "error loading config.toml") if tag in snippet.lower()]}
    if model:
        result["generatedTokensDuringSession"] = generated
    if project_id:
        result["resolvedAndSelectedProject"] = {"keyport_project_resolve","keyport_project_use"} <= project_tools
        records = json.loads(run([cli,"calls",uri]))["calls"]
        result["attributedProject"] = any(row.get("projectID") == project_id and row.get("client") == "Codex"
                                          and row["state"] == "succeeded" for row in records)
        result["passed"] = session.returncode == 0 and used_mcp and not leaked and result["resolvedAndSelectedProject"] and result["attributedProject"]
    return result


@contextmanager
def start_upstream(root):
    if args.llama_server:
        with llama_server(args.llama_server.resolve(strict=True), args.model_file.resolve(strict=True), root, token) as model:
            yield model.port, model
        return
    with ThreadingHTTPServer(("127.0.0.1", 0), Upstream) as server:
        worker = Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            yield server.server_port, None
        finally:
            server.shutdown()
            worker.join()


with tempfile.TemporaryDirectory(prefix="keyport-resource-trial-") as folder:
    root = Path(folder).resolve()
    if args.dmg:
        image = args.dmg.resolve(strict=True)
        app = root / "Installed Copy" / APP
        with mounted_image(image, root / "volume") as mounted:
            run(["/usr/bin/ditto", mounted / APP, app])
    else:
        app = (args.app or base / ".build" / APP).resolve(strict=True)
    inspect_bundle(app)
    package = app / "Contents"
    mac, helper = compile_trial(root)
    plist = root / (label + ".plist")
    plist.write_bytes(plistlib.dumps({"Label": label, "ProgramArguments": [str(mac / "keyportd"), str(root / "store")],
                                     "MachServices": {label + ".public": True, label + ".admin": True},
                                     "KeepAlive": True, "RunAtLoad": True}))
    cli = mac / "keyport-cli"
    with start_upstream(root) as (port, model):
        def admin(message):
            return run([mac / "KeyPort"], input=json.dumps(message))

        try:
            auth_status = model.auth_probe() if model else None
            offline = offline_gateway_probe(cli, mac / "KeyPort")
            run(["launchctl", "bootstrap", domain, str(plist)])
            resource_type = {"provider": "custom", "discoverModels": True} if args.custom_discovery else {"provider": "openai-compatible"}
            created = json.loads(admin({"action": "add", "slug": uri.split("/")[-1], **resource_type, "secret": token,
                                        "origin": f"http://127.0.0.1:{port}/v1", "localAccess": True}))
            if args.custom_discovery:
                assert created["discoveryStatus"] == "pending"
            request_id = str(uuid4()).upper()
            tracked_call = [cli, "invoke", uri, "models", "--request-id", request_id]
            first_call = json.loads(run(tracked_call))
            assert first_call["models"] == ["stock-room"] and first_call["receiptID"] == request_id
            if args.custom_discovery:
                assert json.loads(run([cli, "describe", uri]))["discoveryStatus"] == "confirmed"
            preview = json.loads(admin({"action":"testConnection", "uri":uri}))
            assert preview["models"] == ["stock-room"]
            probe = gateway_probe(cli, model)
            quick = json.loads(run([cli, "doctor"]))
            health_request = {"jsonrpc":"2.0","id":1,"method":"tools/call",
                              "params":{"name":"keyport_doctor","arguments":{}}}
            hosted = json.loads(run([cli, "mcp"], input=json.dumps(health_request) + "\n"))["result"]["structuredContent"]
            for proof in (quick,hosted):
                assert proof["stage"] == "complete" and proof["upstream"] == "localFixture"
                assert re.fullmatch(r"[0-9a-fA-F-]{36}", proof["receipt"])
            assert quick["receipt"] != hosted["receipt"]
            bound = json.loads(run([cli, "doctor", uri]))
            assert bound["credentialAccess"] == "available" and bound["upstream"] == "notTested"
            probe["localDoctor"] = {"cliAndMCP":True,"distinctLiveReceipts":True,"realResourceUpstreamNotTested":True}
            replayed = json.loads(run(tracked_call))
            stored = json.loads(run([cli, "call-status", request_id]))
            assert replayed == stored and stored["state"] == "succeeded" and stored["receiptID"] == request_id
            probe["sameRequestIDReusedAfterRestart"] = True
            before = json.loads(run([cli, "describe", uri]))
            restored = json.loads(admin({"action": "restoreCredentialAccess", "uri": uri}))
            after = json.loads(run([cli, "describe", uri]))
            assert restored == {"message": "钥匙串访问已可用"} and before == after
            assert after["access"] == "localAgents" and "hasCredential" not in after
            assert json.loads(run([cli, "invoke", uri, "models"]))["models"] == ["stock-room"]
            usage = json.loads(admin({"action":"resourceUsage", "uri":uri}))
            assert any(item["operation"] == "models" and item["count"] == 2 for item in usage["summary"])
            assert all(item["uri"] == uri for item in usage["audit"])
            probe["resourceInspector"] = {"savedConnectionReturnedModelIDs":True, "usageIsScopedToResource":True}
            if args.token_budget:
                streams = [r for r in usage["audit"] if r["operation"] == "chatStream"]
                assert len(streams) >= 2 and all(r["model"] == "stock-room" and r["inputTokens"] > 0
                    and r["outputTokens"] > 0 and r["firstTokenMS"] > 0 and r["tokensPerSecond"] > 0 for r in streams)
                limit = sum(r.get("inputTokens",0) + r.get("outputTokens",0) for r in usage["audit"])
                admin({"action":"access","uri":uri,"enabled":True,
                       "options":{"operations":["models","chatStream"],"tokenLimit":limit}})
                try:
                    run(["launchctl","kickstart","-k",domain + "/" + label])
                    before_tokens = model.tokens()
                    blocked = subprocess.run([cli,"stream",uri,json.dumps({"model":"stock-room","prompt":"Try one more."})],
                                             capture_output=True,text=True,timeout=15)
                    assert blocked.returncode != 0 and json.loads(blocked.stderr)["code"] == "token_quota_exceeded"
                    assert model.tokens() == before_tokens and not blocked.stdout
                    probe["tokenBudget"] = {"scope":"resource_lifetime", "limit":limit,
                                            "gatewayUsageAtRejection":limit, "upstreamGeneratedTokens":before_tokens,
                                            "cliRejectionCode":"token_quota_exceeded", "noNewGeneration":True,
                                            "meteredStreams":streams}
                finally:
                    admin({"action":"access","uri":uri,"enabled":True})
            probe["customURLDiscoveryVerified"] = args.custom_discovery
            probe["keychainRecovery"] = {"afterRestart": True, "existingAuthorizationPreserved": True,
                                         "silentReadVerified": True}
            probe.update(offline)
            probe.update(scoped_access_probe(cli, admin))
            probe["syncedClientConfig"] = native_config_probe(root / "agent-home", cli, helper, model)
            if model is None:
                probe.update(revocation_probe(cli, admin))
                probe["tts"] = tts_probe(cli, admin, port)
                probe["taskTracking"] = tracked_media_probe(cli, admin, port)
                probe["embeddedImage"] = embedded_image_probe(cli, admin, port)
            reports = []
            if not args.probe_only:
                clients = tuple(dict.fromkeys(args.client or ("codex", "claude")))
                if model:
                    # 两款客户端依次运行，推理计数可归因到各自的新会话。
                    reports = [agent_run(client, root / client, cli, helper, model) for client in clients]
                else:
                    with ThreadPoolExecutor(max_workers=2) as workers:
                        project = create_project(cli,root / "codex") if args.mcp_codex and "codex" in clients else None
                        jobs = [workers.submit(agent_run,agent,root / agent,cli,helper,project_id=project if agent == "codex" else None)
                                for agent in clients]
                        reports = [job.result() for job in jobs]
                for item in reports:
                    if "attributedProject" not in item:
                        item["independentProgramRun"] = replay_program(root / item["client"], cli, model)
            admin({"action": "access", "uri": uri, "enabled": False})
            total_tokens = model.tokens() if model else 0
            result = json.loads(run([cli, "invoke", uri, "chat",
                                     json.dumps({"model": "stock-room", "prompt": "检查撤销"})]))
            evidence = {"resource": uri, "gateway": "独立 XPC 命名空间和原生网关",
                        "upstream": "回环 HTTP、合成鉴权和动态业务回执", "codexTrialToolsApproved": args.mcp_codex,
                        "claudeTrialToolsApproved": args.mcp_claude,
                        "copiedAppFromDiskImage": args.dmg is not None,
                        "revoked": result.get("state") == "awaiting_approval", "probe": probe, "reports": reports}
            if model:
                assert total_tokens == model.tokens(), "撤销后上游生成了新 Token"
                evidence.update({"upstream": "回环 HTTP、合成鉴权和 llama.cpp 实际推理",
                                 "chatAuthMissingAndIncorrectHTTPStatus": auth_status, "generatedTokens": total_tokens,
                                 "tokensGeneratedAfterRevocation": 0})
            else:
                evidence["businessCalls"] = len(receipts)
            assert evidence["revoked"], "撤销后资源仍可直接调用"
            args.evidence.parent.mkdir(parents=True, exist_ok=True)
            args.evidence.write_text(json.dumps(evidence, ensure_ascii=False, indent=2) + "\n")
            print(json.dumps(evidence, ensure_ascii=False))
        finally:
            try:
                admin({"action": "retire", "uri": uri})
            except subprocess.CalledProcessError:
                pass
            subprocess.run(["launchctl", "bootout", domain + "/" + label], capture_output=True)
