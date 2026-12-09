"""用隔离网关和原生窗口复验 Resource Builder，可接入真实 Agent。"""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from html.parser import HTMLParser
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread
from urllib.request import urlopen
from uuid import uuid4
import hashlib
import json
import os
import plistlib
import subprocess
import time
import re

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "poc/native"
BUILD = ROOT / ".build"
TOOLS = ["keyport_resource_" + name for name in ("spec", "capabilities", "validate", "submit", "revise", "status", "cancel")]
ARK_DOCS = "https://docs.volcengine.com/docs/ark/multimodal-vectorization-api?__ssrDirect=true&lang=zh"


def run(*command, input=None, timeout=65, cwd=None):
    result = subprocess.run(command, input=input, capture_output=True, text=True, timeout=timeout, cwd=cwd)
    if result.returncode:
        raise RuntimeError(f"{Path(command[0]).name} 失败，退出码 {result.returncode}。{result.stderr[-800:]}")
    return result.stdout


def desktop(*command, optional=False, input=None):
    result = subprocess.run(["agent-desktop", *command], input=input, capture_output=True, text=True, timeout=22)
    reply = json.loads(result.stdout)
    if not reply["ok"] and not optional:
        raise RuntimeError(f"桌面操作 {command[0]} 失败：{reply.get('error', {}).get('code')}")
    return reply.get("data", {})


def find(bundle_id, name, optional=False):
    return desktop("find", "--app", bundle_id, "--first", "--exact", "--name", name, optional=optional).get("match")


def wait(get, timeout=22):
    until = time.monotonic() + timeout
    while time.monotonic() < until:
        if value := get():
            return value
        time.sleep(0.25)
    raise TimeoutError("等待隔离试验回执超时")


def bundle(directory, client, credential_reuse):
    suffix = uuid4().hex[:10]
    bundle_id = f"org.keyport.poc.desktop.provision-{suffix}"
    label = f"org.keyport.poc.gateway.provision-{suffix}"
    name = "KeyPort 火山方舟验收" if client in ("ark", "codex") else "KeyPort Resource Builder 测试"
    app = directory / "KeyPortBuilderTrial.app"
    run("ditto", BUILD / "KeyPort.app", app)
    mac = app / "Contents/MacOS"
    path = app / "Contents/Info.plist"
    info = plistlib.loads(path.read_bytes())
    info.update(CFBundleIdentifier=bundle_id, CFBundleName=name, CFBundleDisplayName=name, LSUIElement=True)
    for key in ("SUFeedURL", "SUPublicEDKey", "CFBundleURLTypes"):
        info.pop(key, None)
    path.write_bytes(plistlib.dumps(info))
    wire = directory / "Wire.swift"
    wire.write_text((SOURCE / "Wire.swift").read_text().replace("org.keyport.poc.gateway.resource-trial", label))
    common = ["swiftc", "-swift-version", "5", "-D", "KEYPORT_RESOURCE_TRIAL", wire]
    network = ["-import-objc-header", SOURCE / "Bridge.h", BUILD / "network.o",
               BUILD / "onecli-core/release/libkeyport_onecli.a", "-lcurl", "-lsqlite3"]
    base = ["Catalog", "Resources", "Manifest"]
    targets = {
        "keyportd": (base + ["ManifestHTTP", "MediaTransfer", "EmbeddedMedia", "Provisioning", "ResourceTransfer", "CallReceipts", "Projects", "Usage", "Streaming", "Store", "Video",
                             "Engine", "Grants", "GatewayDispatch", "Daemon"], network),
        "KeyPort": (base + ["Release", "Desktop", "ResourceBuilderGuide", "ProvisioningPanel", "UsageDashboard",
                            "GenerationDashboard", "KeyPortDotSpinner", "ProgressMotion", "KeyPortStyle", "KeyPortTheme",
                            "KeyPortShine", "KeyPortStrings"] +
                           sorted(str(path.relative_to(SOURCE).with_suffix("")) for path in (SOURCE / "Pow").glob("*.swift")),
                           ["-D", "KEYPORT_DESKTOP_RECOVERY", *network]),
        "keyport-cli": (["CLI"], []),
    }
    for name, (files, flags) in targets.items():
        inputs = [SOURCE / (name + ".swift") for name in files]
        if name == "KeyPort" and credential_reuse:
            # Only the disposable desktop has this function for seeding synthetic state through management XPC.
            source = directory / "Desktop.swift"
            source.write_text((SOURCE / "Desktop.swift").read_text().replace("@main struct KeyPortApp", "struct KeyPortApp") + """
@main enum IsolatedDesktop {
    @MainActor static func main() throws {
        if CommandLine.arguments.contains("--seed-test-resource") {
            let request = try decode(FileHandle.standardInput.readDataToEndOfFile())
            FileHandle.standardOutput.write(try bytes(rpc(request,admin:true)))
        } else {
            KeyPortApp.main()
        }
    }
}
""")
            inputs[inputs.index(SOURCE / "Desktop.swift")] = source
        run(*common, *flags, *inputs, "-o", mac / name)
    run("codesign", "--force", "--sign", "-", "--options", "runtime", mac / "keyportd", mac / "keyport-cli", app)
    service = directory / (label + ".plist")
    service.write_bytes(plistlib.dumps({
        "Label": label, "ProgramArguments": [str(mac / "keyportd"), str(directory / "store")],
        "MachServices": {label + ".public": True, label + ".admin": True}, "RunAtLoad": True,
    }))
    return app, bundle_id, label, service


def mcp(cli, name, args=None):
    body = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-11-25"}},
        {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": name, "arguments": args or {}}},
    ]
    out = run(cli, "mcp", input="".join(json.dumps(x) + "\n" for x in body))
    result = json.loads(out.splitlines()[-1])["result"]
    assert not result.get("isError"), result
    return result["structuredContent"]


def events(log):
    for line in log.read_text(errors="replace").splitlines():
        try:
            yield json.loads(line)
        except ValueError:
            continue


def mcp_value(item):
    result = item.get("result") or {}
    known = result.get("structured_content") or result.get("structuredContent")
    if isinstance(known, dict):
        return known
    for entry in result.get("content", []):
        try:
            return json.loads(entry.get("text", ""))
        except ValueError:
            continue
    return {}


def observe_agent(log, cli=None):
    calls, tickets = [], []
    for node in events(log):
        if node.get("type") == "item.completed":
            item = node.get("item", {})
            if item.get("type") == "mcp_tool_call" and item.get("server") == "keyport":
                calls.append(item.get("tool"))
                value = mcp_value(item)
                if isinstance(value, dict) and value.get("state") == "awaiting_approval":
                    tickets.append(value["ticket"])
        if node.get("type") in ("assistant", "user"):
            for block in node.get("message", {}).get("content", []):
                if block.get("type") == "tool_use":
                    command = block.get("input", {}).get("command", "")
                    if cli and cli in command:
                        for verb in ("spec", "capabilities", "validate", "submit", "status"):
                            if f" resource {verb}" in command:
                                calls.append("keyport_resource_" + verb)
                        if " invoke " in command:
                            calls.append("keyport_invoke")
                if block.get("type") == "tool_result":
                    try:
                        value = json.loads(block.get("content", ""))
                        if isinstance(value, dict) and value.get("state") == "awaiting_approval":
                            tickets.append(value["ticket"])
                    except (TypeError, ValueError):
                        pass
    return calls, tickets


def live_receipt(log, artifact):
    invoked = [e["item"] for e in events(log) if e.get("type") == "item.completed"
               and e.get("item", {}).get("tool") == "keyport_invoke"]
    value = (mcp_value(invoked[0]).get("data") or {}) if len(invoked) == 1 else {}
    vector = (value.get("data") or {}).get("embedding", [])
    body = (invoked[0].get("arguments") or {}).get("input", {}).get("body", {}) if len(invoked) == 1 else {}
    samples = body.get("input", [])
    nested = isinstance(samples, list) and bool(samples) and all(
        isinstance(item, dict) and item.get("type") == "text" and isinstance(item.get("text"), str) for item in samples)
    try:
        report = json.loads(artifact)
    except ValueError:
        report = {}
    usage = value.get("usage") or {}
    tokens = usage.get("total_tokens")
    return {"providerToolCalls": len(invoked), "textObjectArraySent": nested, "model": value.get("model"),
            "embeddingDimensions": len(vector), "totalTokens": tokens,
            "artifactMatched": bool(vector and report.get("dimensions") == len(vector)
                                   and report.get("firstFive") == vector[:5] and report.get("model") == value.get("model"))}


def official_ark_reference():
    class Document(HTMLParser):
        def __init__(self):
            super().__init__()
            self.skip = 0
            self.chunks = []

        def handle_starttag(self, name, _):
            if name in ("script", "style", "nav", "footer"):
                self.skip += 1

        def handle_endtag(self, name):
            if self.skip and name in ("script", "style", "nav", "footer"):
                self.skip -= 1

        def handle_data(self, text):
            if not self.skip and text.strip():
                self.chunks.append(text.strip().replace("\u200b", ""))

    with urlopen(ARK_DOCS, timeout=15) as response:
        document = Document()
        document.feed(response.read(1_048_576).decode("utf-8"))
    return ARK_DOCS + "\n\n" + "\n".join(document.chunks)


def object_schema(properties):
    return {"type": "object", "required": list(properties), "properties": properties, "additionalProperties": False}


def manual_ark_manifest():
    # 独立的联通试验，只使用通用 Resource Builder 协议。生产代码不内置此定义。
    model = "doubao-embedding-vision-251215"
    arguments = {"model": {"type": "string", "enum": [model]},
                 "dimensions": {"type": "integer", "enum": [1024]},
                 "encoding_format": {"type": "string", "enum": ["float"]},
                 "input": {"type": "array", "minItems": 1, "maxItems": 1, "items": object_schema({
                     "type": {"type": "string", "enum": ["text"]}, "text": {"type": "string", "maxLength": 100}})}}
    return {"version": 1, "name": "火山方舟 · 文本向量化", "baseURL": "https://ark.cn-beijing.volces.com/api/v3",
            "docsURL": "https://docs.volcengine.com/docs/ark/multimodal-vectorization-api",
            "authentication": {"type": "bearer"}, "operations": [{
                "name": "embedText", "method": "POST", "path": "/embeddings/multimodal",
                "requestEncoding": "json", "responseFormat": "json", "inputSchema": object_schema({"body": object_schema(arguments)})
            }]}


def check_focus():
    # 仅记录进程 ID，避免收集用户当前应用的界面内容。
    output = run("swift", "-e", "import AppKit; print(NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1)")
    return output.strip()


def agent_network():
    env = os.environ.copy()
    # CLI 进程可能没有继承 macOS 中已配置的 HTTP 代理。只给本次 Agent 会话继承。
    if not any(key in env for key in ("HTTPS_PROXY", "https_proxy", "ALL_PROXY", "all_proxy")):
        details = run("scutil", "--proxy")
        system = dict(re.findall(r"^\s*(HTTPSEnable|HTTPSProxy|HTTPSPort) : (\S+)", details, re.M))
        if system.get("HTTPSEnable") == "1" and system.get("HTTPSProxy") and system.get("HTTPSPort", "").isdigit():
            env["HTTPS_PROXY"] = f"http://{system['HTTPSProxy']}:{system['HTTPSPort']}"
            env.setdefault("NO_PROXY", "localhost,127.0.0.1,::1")
    return env


def trial(args):
    with TemporaryDirectory(prefix="keyport-builder-") as tmp:
        directory = Path(tmp).resolve()
        app, bundle_id, label, service = bundle(directory, args.client, args.credential_reuse)
        mac = app / "Contents/MacOS"
        cli = mac / "keyport-cli"
        registration = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
        domain = f"gui/{os.getuid()}"
        token = "fixture-builder-" + uuid4().hex
        mark = "kp-proof-" + uuid4().hex[:16]
        upstream = []

        class API(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def do_POST(self):
                expected_auth = f"Bearer {token}" if args.credential_reuse else None
                if self.path not in ("/v1/catalog/matches", "/v1/catalog/preview") or self.headers.get("Authorization") != expected_auth:
                    self.send_error(401)
                    return
                body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                base = {"filters": {"categories": ["music", "film"], "limit": 2}}
                transparent = {**base, "background": "transparent", "image": "data:image/png;base64," + "A" * (112 * 1024)}
                if body != base and body != transparent:
                    self.send_error(400)
                    return
                upstream.append(body)
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.end_headers()
                self.wfile.write(json.dumps({"receipt": mark, "matches": ["music", "film"]}).encode())

        project = directory / "project"
        project.mkdir()
        agent = None
        server = ThreadingHTTPServer(("127.0.0.1", 0), API)
        Thread(target=server.serve_forever, daemon=True).start()
        try:
            run(registration, "-f", app)
            run("launchctl", "bootstrap", domain, service)
            assert json.loads(run(cli, "resource", "capabilities")) == mcp(cli, "keyport_resource_capabilities")
            focus = check_focus()
            base_url = f"http://127.0.0.1:{server.server_port}/v1"
            if args.credential_reuse:
                config = {"action":"add","provider":"openai-compatible","slug":"saved-account",
                          "origin":base_url,"secret":token,"localAccess":True}
                saved = json.loads(run(mac / "KeyPort","--seed-test-resource",input=json.dumps(config)))
                assert saved["uri"] == "keyport://api/saved-account"
            if args.client in ("smoke", "ark"):
                obj = object_schema
                manifest = manual_ark_manifest() if args.client == "ark" else {
                            "version": 1, "name": "资料目录", "baseURL": base_url, "docsURL": "https://example.org/catalog",
                            "authentication": {"type": "bearer" if args.credential_reuse else "none"}, "operations": [{"name": "findMatches", "method": "POST",
                            "path": "/catalog/matches", "requestEncoding": "json", "responseFormat": "json",
                            "inputSchema": obj({"body": obj({"filters": obj({"categories": {"type": "array", "items": {"type": "string"}},
                                                                          "limit": {"type": "integer"}})})})}]}
                payload = json.dumps(manifest)
                assert json.loads(run(cli, "resource", "validate", "-", input=payload)) == mcp(cli, "keyport_resource_validate", {"manifest": manifest})
                submitted = json.loads(run(cli, "resource", "submit", "-", "--request-id", str(uuid4()), input=payload))
                assert submitted["state"] == "awaiting_approval" and "uri" not in submitted
                ticket = submitted["ticket"]
            else:
                run("git", "init", "-q", project)
                integration = app / "Contents/Resources/AgentSupport/sync.mjs"
                run(mac / "keyport-node", integration, "install", args.client, "--project", project, cwd=project)
                doc = project / "api-reference.md"
                if args.client == "codex":
                    doc.write_text(official_ark_reference())
                    prompt = ("根据 api-reference.md 的火山方舟官方接口说明接入多模态向量化 API。"
                              "只用 doubao-embedding-vision-251215 将短句「给 Agent 使用权限，密钥留在本机」做一次文本向量化。"
                              "只发送文本，使用浮点向量和 1024 维输出，只发一次请求。"
                              "把实际返回的模型、维数和向量前五项写入 result.json，分别用 model、dimensions、firstFive 字段。")
                    exposed = [*TOOLS, "keyport_describe", "keyport_invoke"]
                    command = ["codex", "exec", "--ignore-user-config", "-C", project,
                               "-s", "workspace-write", "--json", "-c", "projects." + json.dumps(str(project)) + '.trust_level="trusted"',
                               "-c", "mcp_servers.keyport.command=" + json.dumps(str(cli)), "-c", 'mcp_servers.keyport.args=["mcp"]',
                               "-c", "mcp_servers.keyport.enabled_tools=" + json.dumps(exposed)]
                    for tool in exposed:
                        command += ["-c", f'mcp_servers.keyport.tools.{tool}.approval_mode="approve"']
                    codex_options = command.copy()
                    command += [prompt]
                else:
                    doc.write_text("# 资料目录接口\n\n"
                                   "接口文档 URL 为 https://example.org/catalog。\n"
                                   f"Base URL 是 {base_url}。POST /catalog/matches，无需鉴权。\n"
                                   "请求体为 JSON，必填 filters 对象。filters 包含必填 categories 字符串数组与 limit 整数。"
                                   "返回 application/json，其中 receipt 是本次查询回执，matches 是结果数组。\n")
                    prompt = ("根据 api-reference.md 把资料目录 API 接入 KeyPort，查询 music 和 film 两类资料，"
                              "最多两条。把服务返回的原始结果写入 result.json。")
                    command = ["claude", "-p", "--model", "haiku", "--no-session-persistence", "--strict-mcp-config", "--mcp-config", '{"mcpServers":{}}',
                               "--output-format", "stream-json", "--verbose", "--allowedTools", "Skill", "Read", "Write", f"Bash({cli} *)",
                               "--", prompt]
                log = project / "agent.jsonl"
                with log.open("w") as output:
                    agent = subprocess.Popen(command, cwd=project, env=agent_network(), stdout=output,
                                             stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL)
                ticket = None
                print("开始观察新 Agent 会话。", flush=True)
            try:
                button_name = "验证身份并授权" if args.credential_reuse else "连接并授权"
                wait(lambda: find(bundle_id, button_name, optional=True), timeout=150)
            except TimeoutError:
                if agent:
                    calls, _ = observe_agent(log, str(cli))
                    return {"client": args.client, "exit": agent.poll(), "toolsObserved": sorted(set(calls)),
                            "nativePanelColdWake": False, "reason": "session_did_not_submit", "passed": False}
                raise
            print("原生授权面板已出现。", flush=True)
            focused = focus == check_focus()
            if args.screenshot:
                args.screenshot.unlink(missing_ok=True)
                windows = desktop("list-windows", "--app", bundle_id)
                selected = next((row for row in windows if row.get("title") == "接入 API 资源"), None)
                if selected is None:
                    selected = next((row for row in windows if (row.get("bounds") or {}).get("width") == 490), None)
                if selected is None and len(windows) == 1:
                    selected = windows[0]
                if selected:
                    desktop("screenshot", "--window-id", selected["id"], str(args.screenshot), optional=True)
                if not args.screenshot.is_file():
                    desktop("screenshot", "--app", bundle_id, str(args.screenshot), optional=True)
            assert not upstream
            if args.credential_reuse:
                assert find(bundle_id, "API Key", optional=True) is None
                assert json.loads(run(cli,"resource","cancel",ticket))["state"] == "cancelled"
                wait(lambda: find(bundle_id,button_name,optional=True) is None)
                return {"nativePanelColdWake":True,"foregroundUnchanged":focused,"credentialReusePanel":True,
                        "showsSecureKeyField":False,"cancelled":True,"upstreamRequests":len(upstream)}
            if args.client in ("ark", "codex"):
                print("等待在原生面板录入火山方舟测试凭证并确认。", flush=True)
                if args.client == "codex":
                    tickets = wait(lambda: observe_agent(log)[1], timeout=10)
                    ticket = tickets[0]
                def approved():
                    value = json.loads(run(cli, "resource", "status", ticket))
                    return value if value["state"] != "awaiting_approval" else None
                try:
                    ready = wait(approved, timeout=320)
                except TimeoutError:
                    return {"client": args.client,
                            "nativePanelColdWake": True, "foregroundUnchanged": focused,
                            "reason": "awaiting_credential_confirmation", "passed": False}
                if ready["state"] != "ready":
                    return {"client": args.client, "reason": ready["state"], "passed": False}
                if args.client == "ark":
                    model = "doubao-embedding-vision-251215"
                    try:
                        out = mcp(cli, "keyport_invoke", {"uri": ready["uri"], "operation": "embedText", "input": {"body": {
                            "model": model, "dimensions": 1024, "encoding_format": "float",
                            "input": [{"type": "text", "text": "给 Agent 使用权限，密钥留在本机"}],
                        }}})["data"]
                    except AssertionError as error:
                        detail = error.args[0] if error.args and isinstance(error.args[0],dict) else {}
                        return {"client": "ark", "nativePanelColdWake": True, "ready": True, "passed": False,
                                "reason": (detail.get("structuredContent") or {}).get("code", "invoke_failed")}
                    vector = (out.get("data") or {}).get("embedding", [])
                    usage = out.get("usage") or {}
                    proof = {"client": "ark", "nativePanelColdWake": True, "ready": True, "providerToolCalls": 1,
                             "model": out.get("model"), "embeddingDimensions": len(vector), "totalTokens": usage.get("total_tokens"),
                             "vectorSHA256": hashlib.sha256(json.dumps(vector,separators=(",",":")).encode()).hexdigest(),
                             "passed": len(vector) == 1024 and all(isinstance(value, (int,float)) for value in vector)}
                    args.evidence.with_suffix(".result.json").write_text(json.dumps({
                        "model":out.get("model"),"dimensions":len(vector),"firstFive":vector[:5],"usage":usage,
                    },ensure_ascii=False,indent=2)+"\n")
                    return proof
                agent.wait(timeout=120)
                if "keyport_invoke" not in observe_agent(log)[0]:
                    session = next(e["thread_id"] for e in events(log) if e.get("type") == "thread.started")
                    with log.open("a") as output:
                        agent = subprocess.Popen([*codex_options, "resume", session, "我已在 KeyPort 确认，请继续完成刚才的任务。"],
                                                 cwd=project, env=agent_network(), stdout=output,
                                                 stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL)
            else:
                button = wait(lambda: find(bundle_id, "连接并授权", optional=True))
                desktop("click", button["ref_id"])
            if args.client == "smoke":
                def ready():
                    status = json.loads(run(cli, "resource", "status", ticket))
                    return status if status["state"] == "ready" else None
                status = wait(ready, timeout=15)
                assert mcp(cli, "keyport_resource_status", {"ticket": ticket}) == status
                uri = status["uri"]
                accepted = mcp(cli, "keyport_invoke", {"uri": uri, "operation": "findMatches",
                    "input": {"body": {"filters": {"categories": ["music", "film"], "limit": 2}}}})
                assert len(upstream) == 1 and accepted["data"]["receipt"] == mark and token not in json.dumps(accepted)
                current = json.loads(run(cli, "describe", uri))
                revision = current["manifest"]
                operation = revision["operations"][0]
                operation["inputSchema"]["properties"]["body"]["properties"].update({
                    "background": {"type": "string", "enum": ["transparent"]},
                    "image": {"type": "string", "maxLength": 200000},
                })
                request_id = str(uuid4())
                ready_update = json.loads(run(cli, "resource", "revise", uri, "-", "--revision", current["manifestRevision"],
                                              "--request-id", request_id, input=json.dumps(revision)))
                assert ready_update["state"] == "ready" and ready_update["uri"] == uri
                assert mcp(cli, "keyport_resource_revise", {"uri": uri, "revision": current["manifestRevision"],
                           "manifest": revision, "requestID": request_id}) == ready_update
                assert find(bundle_id, "确认更新", optional=True) is None
                transparent_payload = {"body": {"filters": {"categories": ["music", "film"], "limit": 2},
                    "background": "transparent", "image": "data:image/png;base64," + "A" * (112 * 1024)}}
                result = json.loads(run(cli, "invoke", uri, "findMatches", "--input", "-", input=json.dumps(transparent_payload)))
                other = mcp(cli, "keyport_invoke", {"uri": uri, "operation": "findMatches", "input": transparent_payload})
                assert result["data"] == other["data"] and result["receiptID"] != other["receiptID"]
                assert result["data"]["receipt"] == mark and len(upstream) == 3
                current = json.loads(run(cli, "describe", uri))
                expansion = current["manifest"]
                expansion["operations"].append({**operation, "name": "previewMatches", "path": "/catalog/preview"})
                updated = mcp(cli, "keyport_resource_revise", {"uri": uri, "revision": current["manifestRevision"],
                              "manifest": expansion, "requestID": str(uuid4())})
                assert updated["state"] == "ready" and updated["uri"] == uri
                assert find(bundle_id, "接入 API 资源", optional=True) is None and len(upstream) == 3
                preview = mcp(cli, "keyport_invoke", {"uri": uri, "operation": "previewMatches", "input": transparent_payload})
                assert preview["data"]["receipt"] == mark and len(upstream) == 4
                cancelled = json.loads(run(cli, "resource", "submit", "-", "--request-id", str(uuid4()), input=payload))
                cancel = wait(lambda: find(bundle_id, "取消申请", optional=True), timeout=18)
                desktop("click", cancel["ref_id"])
                wait(lambda: json.loads(run(cli, "resource", "status", cancelled["ticket"]))["state"] == "cancelled")
                return {"nativePanelColdWake": True, "foregroundUnchanged": focused, "cliMCPParity": True,
                        "runningDesktopSignalAndCancel": True, "authentication": "none", "controlledRequests": len(upstream),
                        "revisionSameURI": True, "optionalJSONFieldsWithoutApproval": True, "expandedOperationsWithoutApproval": True,
                        "inputDataURIBytes": len(transparent_payload["body"]["image"])}
            agent.wait(timeout=300 if args.client == "codex" else 135)
            calls, _ = observe_agent(log, str(cli))
            artifact = project / "result.json"
            data = artifact.read_bytes() if artifact.is_file() else b""
            proof = {"client": args.client, "exit": agent.returncode, "toolsObserved": sorted(set(calls)),
                     "nativePanelColdWake": True, "foregroundUnchanged": focused, "artifactBytes": len(data),
                     "artifactSHA256": hashlib.sha256(data).hexdigest() if data else None,
                     "controlledRequests": len(upstream)}
            if args.client == "codex":
                proof.update(live_receipt(log,data))
            required = {"keyport_resource_" + item for item in ("validate", "submit", "status")}
            proof["passed"] = agent.returncode == 0 and required.issubset(calls) and "keyport_invoke" in calls and (
                proof["providerToolCalls"] == 1 and proof["textObjectArraySent"] and proof["artifactMatched"]
                if args.client == "codex" else len(upstream) == 1 and mark.encode() in data
                and token.encode() not in data and token not in log.read_text())
            return proof
        finally:
            if agent and agent.poll() is None:
                agent.terminate()
                try:
                    agent.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    agent.kill()
            subprocess.run(["launchctl", "bootout", f"{domain}/{label}"], capture_output=True)
            desktop("close-app", bundle_id, optional=True)
            subprocess.run([registration, "-u", app], capture_output=True)
            for _ in range(16):
                removed = subprocess.run(["security", "delete-generic-password", "-s", label + "." + directory.name],
                                         capture_output=True)
                if removed.returncode:
                    break
            server.shutdown()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--client", choices=("smoke", "claude", "codex", "ark"), default="smoke")
    parser.add_argument("--evidence", type=Path, required=True)
    parser.add_argument("--screenshot", type=Path)
    parser.add_argument("--credential-reuse", action="store_true")
    args = parser.parse_args()
    if args.credential_reuse and args.client != "smoke":
        parser.error("--credential-reuse 仅用于本机合成凭证试验")
    result = trial(args)
    args.evidence.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    print(json.dumps(result, ensure_ascii=False))
    if result.get("passed") is False:
        raise SystemExit(1)
