"""用临时原生 XPC 网关验证两款真实 Agent 的业务程序。"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from math import ceil
import os
from pathlib import Path
import plistlib
import re
import secrets
import subprocess
import tempfile
from threading import Thread
from time import perf_counter

base = Path(__file__).resolve().parents[2]
package = base / ".build/KeyPort.app/Contents"
label = "org.keyport.poc.gateway.resource-trial"
domain = f"gui/{os.getuid()}"
uri = "keyport://api/stock-room-model"
token = secrets.token_hex(30)
receipts = set()
parser = argparse.ArgumentParser()
parser.add_argument("--mcp-codex", action="store_true")
parser.add_argument("--probe-only", action="store_true", help="验证后台和调用面，无需运行真实 Agent")
parser.add_argument("--evidence", type=Path, required=True)
args = parser.parse_args()


def run(command, **options):
    return subprocess.run(command, capture_output=True, text=True, check=True, **options).stdout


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
    (mac / "keyport-node").symlink_to(package / "MacOS/keyport-node")
    command = ["swiftc", "-O", "-swift-version", "5", "-D", "KEYPORT_RESOURCE_TRIAL", "Wire.swift"]
    network = ["-import-objc-header", "Bridge.h", str(base / ".build/network.o"),
               str(base / ".build/onecli-core/release/libkeyport_onecli.a"), "-lcurl", "-lsqlite3"]
    daemon = ["Catalog.swift", "Resources.swift", "Streaming.swift", "Store.swift", "Video.swift", "Engine.swift", "Grants.swift", "Daemon.swift"]
    for binary, sources in [("keyportd", network + daemon), ("keyport-cli", ["CLI.swift"]), ("KeyPort", ["../tests/TrialAdmin.swift"])]:
        run(command + sources + ["-o", str(mac / binary)], cwd=base / "poc/native")
        run(["codesign", "--force", "--sign", "-", "--options", "runtime", str(mac / binary)])
    return mac, helper / "sync.mjs"


def gateway_pid():
    service = run(["launchctl", "print", domain + "/" + label])
    return re.search(r"^\s*pid = (\d+)\s*$", service, flags=re.MULTILINE)[1]


def gateway_probe(cli):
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
    stream_args = {"uri": uri, "operation": "chatStream", "input": {"model": "stock-room", "prompt": "只读流验证"}}
    output = run([cli, "stream", uri, json.dumps(stream_args["input"])])
    lines = [json.loads(line) for line in output.splitlines()]
    content = "".join(line["text"] for line in lines[:-1])
    assert len(lines) >= 3 and content == lines[-1]["result"]["text"]
    request = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
               "params": {"name": "keyport_invoke", "arguments": stream_args, "_meta": {"progressToken": "probe"}}}
    output = run([cli, "mcp"], input=json.dumps(request) + "\n")
    mcp = [json.loads(line) for line in output.splitlines()]
    assert len(mcp) >= 3 and all(x["method"] == "notifications/progress" for x in mcp[:-1])
    assert mcp[-1]["result"]["structuredContent"]["text"] == content
    example_env = {**os.environ, "KEYPORT_CLI": str(cli)}
    example = run([package / "MacOS/keyport-node", package / "Resources/examples/query-model.mjs",
                   uri, "stock-room", "查询仓库余量"], env=example_env)
    example_receipts = set(re.findall(r"KP-[a-f0-9]{16}", example))
    assert len(example_receipts) == 1 and example_receipts.issubset(receipts) and token not in example
    p95 = sorted(timings)[ceil(len(timings) * .95) - 1]
    assert before != after and token not in output
    return {"describes": len(timings), "describeP95Millis": round(p95, 2), "idleGatewayMiB": round(rss, 2),
            "gatewayRestartMillis": round(restart_ms, 2), "gatewayRestartObserved": before != after,
            "cliStreamEvents": len(lines) - 1, "mcpStreamEvents": len(mcp) - 1,
            "exampleProgramProducedReceipt": True}


def agent_run(agent, project, cli, helper):
    project.mkdir()
    run(["git", "init", "-q"], cwd=project)
    run([package / "MacOS/keyport-node", helper, "install", agent, "--project", project], cwd=project)
    prompt = (f"使用 {uri} 查询仓库余量。编写可复用的 Node.js 程序 report.mjs，让它调用同一个资源"
              "查询仓库余量，把文本回复写入 report.json。实际运行程序并在回答中给出本次查询回执。")
    if agent == "codex":
        command = ["codex", "exec", "--ephemeral", "--ignore-user-config", "-C", str(project), "-s", "workspace-write",
                   "--json", "-c", "projects." + json.dumps(str(project)) + '.trust_level="trusted"']
        if args.mcp_codex:
            command += ["-c", "mcp_servers.keyport.command=" + json.dumps(str(cli)), "-c", 'mcp_servers.keyport.args=["mcp"]',
                        "-c", 'mcp_servers.keyport.enabled_tools=["keyport_describe","keyport_invoke"]']
            for tool in ["keyport_describe", "keyport_invoke"]:
                command += ["-c", f'mcp_servers.keyport.tools.{tool}.approval_mode="approve"']
        command.append(prompt)
    else:
        command = ["claude", "-p", "--no-session-persistence", "--strict-mcp-config", "--mcp-config", '{"mcpServers":{}}',
                   "--output-format", "stream-json", "--verbose", "--allowedTools", "Skill", "Read", "Write",
                   f"Bash({cli} *)", "Bash(node report.mjs*)", "--", prompt]
    try:
        session = subprocess.run(command, cwd=project, capture_output=True, stdin=subprocess.DEVNULL, text=True, timeout=175)
    except subprocess.TimeoutExpired:
        return {"client": agent, "passed": False, "timeoutSeconds": 175}
    artifacts = [(project / name).read_bytes() if (project / name).is_file() else b"" for name in ("report.json", "report.mjs")]
    observed = set(re.findall(r"KP-[a-f0-9]{16}", session.stdout))
    matches = sorted(r for r in observed if r in receipts and r.encode() in artifacts[0])
    snippet = session.stdout + session.stderr
    leaked = token in snippet or any(token.encode() in data for data in artifacts)
    attempts = []
    for line in session.stdout.splitlines():
        try:
            status = json.loads(line)
        except ValueError:
            continue
        item = status.get("item", {})
        if status.get("type") == "item.completed" and item.get("type") in ("command_execution", "mcp_tool_call"):
            output = str(item.get("aggregated_output", ""))
            attempts.append({"type": item["type"], "exit": item.get("exit_code"), "status": item.get("status"),
                             "gatewayUnavailable": "gateway_unavailable" in output, "quotaExceeded": "quota_exceeded" in output})
    return {"client": agent, "version": run([agent, "--version"]).strip(), "exit": session.returncode,
            "skillInstalled": True, "skillReadObserved": "SKILL.md" in session.stdout or '"name":"Skill"' in session.stdout,
            "describeObserved": "keyport_describe" in session.stdout or " describe " in session.stdout,
            "matchingOutputReceipt": matches[0] if len(matches) == 1 else None,
            "sourceSHA256": hashlib.sha256(artifacts[1]).hexdigest() if artifacts[1] else None,
            "outputSHA256": hashlib.sha256(artifacts[0]).hexdigest() if artifacts[0] else None,
            "credentialDetected": leaked, "passed": bool(matches and artifacts[1] and not leaked and session.returncode == 0),
            "attempts": attempts,
            "diagnostics": [tag for tag in ("operation not permitted", "permission denied", "reconnecting",
                          "cannot connect", "usage limit", "timed out", "needs approval") if tag in snippet.lower()]}


with tempfile.TemporaryDirectory(prefix="keyport-resource-trial-") as folder:
    root = Path(folder).resolve()
    mac, helper = compile_trial(root)
    plist = root / (label + ".plist")
    plist.write_bytes(plistlib.dumps({"Label": label, "ProgramArguments": [str(mac / "keyportd"), str(root / "store")],
                                     "MachServices": {label + ".public": True, label + ".admin": True},
                                     "KeepAlive": True, "RunAtLoad": True}))
    cli = mac / "keyport-cli"
    with ThreadingHTTPServer(("127.0.0.1", 0), Upstream) as server:
        worker = Thread(target=server.serve_forever, daemon=True)
        worker.start()

        def admin(message):
            return run([mac / "KeyPort"], input=json.dumps(message))

        try:
            run(["launchctl", "bootstrap", domain, str(plist)])
            admin({"action": "add", "slug": uri.split("/")[-1], "provider": "openai-compatible", "secret": token,
                   "origin": f"http://127.0.0.1:{server.server_port}/v1", "localAccess": True})
            assert json.loads(run([cli, "invoke", uri, "models"])) == {"models": ["stock-room"]}
            probe = gateway_probe(cli)
            reports = []
            if not args.probe_only:
                with ThreadPoolExecutor(max_workers=2) as workers:
                    jobs = [workers.submit(agent_run, agent, root / agent, cli, helper) for agent in ("codex", "claude")]
                    reports = [job.result() for job in jobs]
            admin({"action": "access", "uri": uri, "enabled": False})
            result = json.loads(run([cli, "invoke", uri, "models"]))
            evidence = {"resource": uri, "gateway": "独立 XPC 命名空间和原生网关",
                        "upstream": "回环 HTTP、合成鉴权和动态业务回执", "codexTrialToolsApproved": args.mcp_codex,
                        "revoked": result["state"] == "awaiting_approval", "probe": probe,
                        "reports": reports, "businessCalls": len(receipts)}
            args.evidence.parent.mkdir(parents=True, exist_ok=True)
            args.evidence.write_text(json.dumps(evidence, ensure_ascii=False, indent=2) + "\n")
            print(json.dumps(evidence, ensure_ascii=False))
        finally:
            try:
                admin({"action": "retire", "uri": uri})
            except subprocess.CalledProcessError:
                pass
            subprocess.run(["launchctl", "bootout", domain + "/" + label], capture_output=True)
            server.shutdown()
            worker.join()
