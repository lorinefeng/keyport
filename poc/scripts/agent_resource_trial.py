"""用临时原生 XPC 网关验证两款真实 Agent 的业务程序。"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from math import ceil
import os
from pathlib import Path
import plistlib
import re
import secrets
import shutil
import stat
import subprocess
import tempfile
from threading import Event, Thread
from time import perf_counter, sleep, time
import tomllib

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
        authorized = self.headers.get("Authorization") == f"Bearer {token}" and self.path == "/v1/models"
        self.reply({"data": [{"id": "stock-room"}]} if authorized else None)

    def do_POST(self):
        if self.headers.get("Authorization") != f"Bearer {token}" or self.path != "/v1/chat/completions":
            self.reply(None)
            return
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        prompt = body["messages"][0]["content"]
        if prompt in ("撤销测试：上游等待", "撤销测试：不应出站"):
            revocation_requests.append(prompt)
            if prompt == "撤销测试：上游等待":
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
    daemon = ["Catalog.swift", "Resources.swift", "Manifest.swift", "ManifestHTTP.swift", "Provisioning.swift", "Usage.swift", "Streaming.swift", "Store.swift", "Video.swift", "Engine.swift", "Grants.swift",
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

    with invoke("撤销测试：上游等待") as active:
        try:
            assert request_entered.wait(3), "未收到第一个上游请求"
            with invoke("撤销测试：不应出站") as queued:
                try:
                    end = perf_counter() + 3
                    while perf_counter() < end:
                        if json.loads(admin({"action":"testQueueCount"}))["queued"] == 1:
                            break
                        sleep(0.02)
                    else:
                        raise AssertionError("第二个调用未进入网关等待队列")
                    start = perf_counter()
                    updated = json.loads(admin({"action":"access","uri":uri,"enabled":False}))
                    elapsed = round((perf_counter() - start) * 1000,2)
                    assert updated["access"] == "approval" and active.poll() is None
                    _, error = queued.communicate(timeout=3)
                    assert queued.returncode != 0 and json.loads(error)["code"] == "authorization_revoked"
                finally:
                    request_release.set()
                    if queued.poll() is None:
                        queued.kill()
        finally:
            request_release.set()
        output, _ = active.communicate(timeout=5)
        assert active.returncode == 0 and "text" in json.loads(output)
    assert revocation_requests == ["撤销测试：上游等待"]
    admin({"action":"access","uri":uri,"enabled":True})
    return {"revocationWhileUpstreamWasWaiting":True, "queuedRequestRejected":True,
            "queuedRequestsSentToUpstream":0, "revocationMillis":elapsed}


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
        assert session[2]["structuredContent"] == {"models": ["stock-room"]} and token not in answer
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


def agent_run(agent, project, cli, helper, model=None):
    project.mkdir()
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
    if agent == "codex":
        command = ["codex", "exec", "--ephemeral", "--ignore-user-config", "-C", str(project), "-s", "workspace-write",
                   "--json", "-c", "projects." + json.dumps(str(project)) + '.trust_level="trusted"']
        if args.mcp_codex:
            # 授权选项与实际 stdio 条目在同一配置层内，保持命令和参数来自同步结果。
            config = project / ".codex/config.toml"
            with config.open("a") as file:
                file.write('\nenabled_tools = ["keyport_describe", "keyport_invoke"]\n')
                for tool in ["keyport_describe", "keyport_invoke"]:
                    file.write(f'\n[mcp_servers.keyport.tools.{tool}]\napproval_mode = "approve"\n')
            # 非交互进程也以已读回的同步条目作为本次试验的显式配置。
            command += ["-c", "mcp_servers.keyport.command=" + json.dumps(entry["command"]),
                        "-c", "mcp_servers.keyport.args=" + json.dumps(entry["args"]),
                        "-c", "mcp_servers.keyport.tool_timeout_sec=18",
                        "-c", 'mcp_servers.keyport.enabled_tools=["keyport_describe","keyport_invoke"]']
            for tool in ["keyport_describe", "keyport_invoke"]:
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
    for line in session.stdout.splitlines():
        try:
            status = json.loads(line)
        except ValueError:
            continue
        item = status.get("item", {})
        if status.get("type") == "item.completed" and item.get("type") in ("command_execution", "mcp_tool_call"):
            output = str(item.get("aggregated_output", ""))
            used_mcp |= item.get("server") == "keyport" and item.get("tool") == "keyport_invoke" and item.get("status") == "completed"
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
            assert json.loads(run([cli, "invoke", uri, "models"])) == {"models": ["stock-room"]}
            if args.custom_discovery:
                assert json.loads(run([cli, "describe", uri]))["discoveryStatus"] == "confirmed"
            preview = json.loads(admin({"action":"testConnection", "uri":uri}))
            assert preview["models"] == ["stock-room"]
            probe = gateway_probe(cli, model)
            before = json.loads(run([cli, "describe", uri]))
            restored = json.loads(admin({"action": "restoreCredentialAccess", "uri": uri}))
            after = json.loads(run([cli, "describe", uri]))
            assert restored == {"message": "钥匙串访问已可用"} and before == after
            assert after["access"] == "localAgents" and "hasCredential" not in after
            assert json.loads(run([cli, "invoke", uri, "models"])) == {"models": ["stock-room"]}
            usage = json.loads(admin({"action":"resourceUsage", "uri":uri}))
            assert any(item["operation"] == "models" and item["count"] >= 2 for item in usage["summary"])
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
            reports = []
            if not args.probe_only:
                clients = tuple(dict.fromkeys(args.client or ("codex", "claude")))
                if model:
                    # 两款客户端依次运行，推理计数可归因到各自的新会话。
                    reports = [agent_run(client, root / client, cli, helper, model) for client in clients]
                else:
                    with ThreadPoolExecutor(max_workers=2) as workers:
                        jobs = [workers.submit(agent_run, agent, root / agent, cli, helper) for agent in clients]
                        reports = [job.result() for job in jobs]
                for item in reports:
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
