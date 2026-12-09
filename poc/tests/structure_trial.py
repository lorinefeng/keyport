"""实机复验 v0.5.3 第 2、3、4 项：接口结构展示、模型勾选与拦截、测试连接。

做法与 provisioning_trial.py 相同：独立 bundle id、独立 launchd 作业、独立数据目录的试验网关和应用，
外加本机回环夹具服务模拟一个服务商。界面操作由注入试验包的进程内辅助功能树完成（与用户点击同一条路径）。
不读取也不改动已安装的 KeyPort 及其数据。

用法: python3 poc/tests/structure_trial.py [--keep]
"""
import base64
import hashlib
import json
import os
import plistlib
import re
import shutil
import socket
import subprocess
import sys
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread

ROOT = Path(__file__).resolve().parents[2]
WORK = ROOT / ".build/structure-trial"
BUILD = ROOT / ".build"
SOURCE = ROOT / "poc/native"
DRIVER = ROOT / "poc/tests/StructureTrialDriver.swift"
OUT = WORK / "evidence"
REGISTER = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
PNG = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")

MODELS = ["seedream-5-5", "seedream-4-0", "seedream-3-0-t2i", "doubao-pro-32k", "doubao-lite-32k", "doubao-vision-pro"]
TEXT_ONLY = "doubao-vision-pro"
TOKEN = "fixture-ark-" + uuid.uuid4().hex


def run(*command, input=None, timeout=300, cwd=None):
    result = subprocess.run([str(c) for c in command], input=input, capture_output=True, text=True, timeout=timeout, cwd=cwd)
    if result.returncode:
        raise RuntimeError(f"{Path(str(command[0])).name} 失败，退出码 {result.returncode}。{result.stderr[-1500:]}")
    return result.stdout


def free_port():
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


def object_schema(properties):
    return {"type": "object", "required": list(properties), "properties": properties, "additionalProperties": False}


class Fixture(BaseHTTPRequestHandler):
    seen = []
    models_status = 200

    def log_message(self, *_):
        pass

    def reply(self, status, body, mime="application/json"):
        data = body if isinstance(body, bytes) else json.dumps(body, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        path = self.path.split("?")[0]
        Fixture.seen.append(("GET", path, self.headers.get("Authorization")))
        if self.headers.get("Authorization") != f"Bearer {TOKEN}":
            self.reply(401, {"error": "unauthorized"})
            return
        if path == "/v1/models":
            self.reply(Fixture.models_status, {"data": [{"id": name, "object": "model"} for name in MODELS]}
                      if Fixture.models_status == 200 else {"error": "unavailable"})
        elif path == "/v1":
            self.reply(200, {"service": "fixture-ark"})
        else:
            self.reply(404, {"error": "not found"})

    def do_POST(self):
        path = self.path.split("?")[0]
        length = int(self.headers.get("Content-Length") or 0)
        body = json.loads(self.rfile.read(length) or b"{}")
        Fixture.seen.append(("POST", path, self.headers.get("Authorization")))
        if self.headers.get("Authorization") != f"Bearer {TOKEN}":
            self.reply(401, {"error": "unauthorized"})
            return
        if path == "/v1/chat/completions":
            self.reply(200, {"id": "chat-1", "model": body.get("model"), "choices": [{"message": {"role": "assistant", "content": "ok:" + str(body.get("model"))}}],
                             "usage": {"prompt_tokens": 1, "completion_tokens": 1, "total_tokens": 2}})
        elif path == "/v1/images/generations":
            self.reply(200, {"data": [{"b64_json": base64.b64encode(PNG).decode()}]})
        else:
            self.reply(404, {"error": "not found"})


class Script:
    """通过本机 TCP 端口向试验应用发送界面脚本。"""

    def __init__(self, port):
        self.port = port

    def __call__(self, *steps):
        payload = json.dumps({"steps": list(steps)}, ensure_ascii=False) + "\n"
        with socket.create_connection(("127.0.0.1", self.port), timeout=60) as link:
            link.sendall(payload.encode())
            link.shutdown(socket.SHUT_WR)
            chunks = []
            while True:
                chunk = link.recv(1 << 16)
                if not chunk:
                    break
                chunks.append(chunk)
        answer = json.loads(b"".join(chunks))
        if answer.get("error"):
            try:
                self({"op": "shot", "path": str(OUT / "failure.png")})
            except Exception:
                pass
            raise RuntimeError("界面脚本失败：" + answer["error"])
        return answer["results"]

    def one(self, *steps):
        return self(*steps)[0]


def build():
    """编译隔离的 keyportd、keyport-cli 和带驱动入口的 KeyPort。源码复制到临时目录后再改。

    产物按源码内容缓存：源码没变就复用上一轮的二进制。网关作业标签随源码内容而定，
    所以同一份源码两次试验用同一个标签，启动前会先清掉上一轮的遗留作业。
    """
    digest = hashlib.sha256()
    for path in sorted(SOURCE.rglob("*.swift")):
        digest.update(str(path.relative_to(SOURCE)).encode())
        digest.update(path.read_bytes())
    digest.update((DRIVER).read_bytes())
    tag = digest.hexdigest()[:10]
    label = "org.keyport.poc.gateway.structure-" + tag
    cache = WORK / "bin" / tag
    mac = cache / "mac"
    if all((mac / name).is_file() for name in ("keyportd", "KeyPort", "keyport-cli")):
        print(f"复用已编译的试验包 {tag}", flush=True)
        return mac, label
    staging = WORK / "bin" / (tag + ".building")
    shutil.rmtree(staging, ignore_errors=True)
    staging.mkdir(parents=True)
    native = staging / "source"
    shutil.copytree(SOURCE, native)
    wire = staging / "Wire.swift"
    wire.write_text((native / "Wire.swift").read_text().replace("org.keyport.poc.gateway.resource-trial", label))
    desktop = native / "Desktop.swift"
    text = desktop.read_text()
    # 试验应用直接连接本目录的 launchd 作业，不走 SMAppService 登记。两处都要替换：连接时和恢复网关时。
    assert text.count("let registration = GatewayRegistration.current") == 2
    text = text.replace("let registration = GatewayRegistration.current", "let registration: GatewayRegistration = .registered")
    assert "@main struct KeyPortApp" in text
    text = text.replace("@main struct KeyPortApp", "struct KeyPortApp") + "\n" + (DRIVER).read_text() + """
extension Model {
    /// 试验诊断：读取刷新循环的内部状态（只存在于试验包的源码副本里）。
    var trialProbe: Object {
        ["fetching": fetching, "failedProbes": failedProbes, "rejectedProbes": rejectedProbes,
         "attempts": registrationAttempts, "hasLoaded": hasLoadedCatalog]
    }
}
"""
    # 诊断操作要读应用内模型的状态：给 Model 挂一个静态引用。
    assert text.count("    let model = Model()\n") == 1
    text = text.replace("    let model = Model()\n", "    let model: Model = { let model = Model(); AXDriver.shared = model; return model }()\n")
    desktop.write_text(text)
    common = ["swiftc", "-swift-version", "5", "-D", "KEYPORT_RESOURCE_TRIAL", str(wire)]
    network = ["-import-objc-header", str(native / "Bridge.h"), str(BUILD / "network.o"),
               str(BUILD / "onecli-core/release/libkeyport_onecli.a"), "-lcurl", "-lsqlite3"]
    base = ["Catalog", "Resources", "Manifest"]
    out = staging / "mac"
    out.mkdir()
    targets = {
        "keyportd": base + ["ManifestHTTP", "MediaTransfer", "EmbeddedMedia", "Provisioning", "ResourceTransfer", "CallReceipts", "Projects", "Usage", "Streaming", "Store", "Video",
                            "Engine", "Grants", "GatewayDispatch", "Daemon"],
        "KeyPort": base + ["Release", "Desktop", "ResourceBuilderGuide", "ProvisioningPanel", "UsageDashboard",
                           "GenerationDashboard", "KeyPortDotSpinner", "ProgressMotion", "KeyPortStyle", "KeyPortTheme",
                           "KeyPortShine", "KeyPortStrings"] + sorted(str(p.relative_to(native).with_suffix("")) for p in (native / "Pow").glob("*.swift")),
        "keyport-cli": ["CLI"],
    }
    for name, files in targets.items():
        flags = ["-D", "KEYPORT_DESKTOP_RECOVERY", *network] if name == "KeyPort" else (network if name == "keyportd" else [])
        log = WORK / f"build-{name}.log"
        result = subprocess.run([*common, *flags, *[str(native / (item + ".swift")) for item in files], "-o", str(out / name)],
                                capture_output=True, text=True)
        log.write_text(result.stdout + result.stderr)
        if result.returncode:
            raise RuntimeError(f"编译 {name} 失败，见 {log}")
    shutil.rmtree(cache, ignore_errors=True)
    staging.rename(cache)
    return mac, label


def clean_stale():
    """只清理本试验自己的遗留进程和网关作业。已安装的 KeyPort 用的是另一个标签和路径，不受影响。"""
    uid = os.getuid()
    jobs = subprocess.run(["launchctl", "print", f"gui/{uid}"], capture_output=True, text=True).stdout
    for label in sorted(set(re.findall(r"org\.keyport\.poc\.gateway\.structure-[a-f0-9]+", jobs))):
        subprocess.run(["launchctl", "bootout", f"gui/{uid}/{label}"], capture_output=True)
    subprocess.run(["pkill", "-f", "KeyPortStructureTrial.app/Contents/MacOS/"], capture_output=True)
    time.sleep(0.5)


def bundle(directory, mac, label, port):
    app = directory / "KeyPortStructureTrial.app"
    (app / "Contents/MacOS").mkdir(parents=True)
    shutil.copytree(BUILD / "KeyPort.app/Contents/Resources", app / "Contents/Resources")
    (app / "Contents/Frameworks").mkdir()
    shutil.copytree(BUILD / "KeyPort.app/Contents/Frameworks/Sparkle.framework", app / "Contents/Frameworks/Sparkle.framework",
                    symlinks=True)
    for name in ("KeyPort", "keyportd", "keyport-cli"):
        shutil.copy2(mac / name, app / "Contents/MacOS" / name)
    bundle_id = "org.keyport.poc.desktop.structure-" + uuid.uuid4().hex[:10]
    info = {"CFBundleIdentifier": bundle_id, "CFBundlePackageType": "APPL", "CFBundleName": "KeyPort 结构验收",
            "CFBundleDisplayName": "KeyPort 结构验收", "CFBundleExecutable": "KeyPort", "CFBundleVersion": "43",
            "CFBundleShortVersionString": "0.5.3", "LSMinimumSystemVersion": "13.5", "NSHighResolutionCapable": True,
            "LSUIElement": False}
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    run("codesign", "--force", "--sign", "-", "--options", "runtime", app / "Contents/MacOS/keyportd", app / "Contents/MacOS/keyport-cli", app)
    service = directory / (label + ".plist")
    service.write_bytes(plistlib.dumps({
        "Label": label, "ProgramArguments": [str(app / "Contents/MacOS/keyportd"), str(directory / "store")],
        "MachServices": {label + ".public": True, label + ".admin": True}, "RunAtLoad": True}))
    return app, bundle_id, service


def admin(app, action, **values):
    payload = json.dumps({"action": action, **values})
    return json.loads(run(app / "Contents/MacOS/KeyPort", "--seed-test-resource", input=payload, timeout=60))


def mcp(cli, name, args=None):
    body = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-11-25"}},
        {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": name, "arguments": args or {}}},
    ]
    out = run(cli, "mcp", input="".join(json.dumps(x) + "\n" for x in body), timeout=120)
    result = json.loads(out.splitlines()[-1])["result"]
    if result.get("isError"):
        raise RuntimeError(f"{name} 失败：{json.dumps(result, ensure_ascii=False)[:600]}")
    return result["structuredContent"]


def cli_invoke(cli, uri, operation, payload):
    result = subprocess.run([str(cli), "invoke", uri, operation, json.dumps(payload, ensure_ascii=False)],
                            capture_output=True, text=True, timeout=120)
    return result.returncode, (json.loads(result.stdout) if result.returncode == 0 else json.loads(result.stderr))


def provision(cli, app, manifest, operations, secret=TOKEN):
    submitted = mcp(cli, "keyport_resource_submit", {"manifest": manifest, "requestID": str(uuid.uuid4())})
    draft = admin(app, "provisionQueue")["draft"]
    assert draft["ticket"] == submitted["ticket"], (draft, submitted)
    ready = admin(app, "provisionApprove", ticket=draft["ticket"], revision=draft["hash"], operations=operations, secret=secret)
    assert ready["state"] == "ready", ready
    return ready["uri"]


def manifest_text(base, name):
    return {"version": 1, "name": name, "baseURL": base, "docsURL": "https://example.org/ark/docs",
            "authentication": {"type": "bearer"}, "operations": [
        {"name": "chatCompletion", "method": "POST", "path": "/chat/completions", "requestEncoding": "json", "responseFormat": "json",
         "inputSchema": object_schema({"body": object_schema({
             "model": {"type": "string", "minLength": 1, "maxLength": 256},
             "prompt": {"type": "string", "minLength": 1, "maxLength": 8000}})})},
        {"name": "listModels", "method": "GET", "path": "/models", "requestEncoding": "none", "responseFormat": "json",
         "inputSchema": object_schema({})}]}


def manifest_image(base, name):
    text = manifest_text(base, name)
    text["operations"].append({
        "name": "generateImage", "method": "POST", "path": "/images/generations", "requestEncoding": "json", "responseFormat": "json",
        "embeddedAssets": {"pointer": "/data/*/b64_json", "mediaType": "image/png"}, "maxResponseBytes": 20 * 1024 * 1024,
        "inputSchema": object_schema({"body": object_schema({
            "model": {"type": "string", "enum": ["seedream-5-5"]},
            "prompt": {"type": "string", "minLength": 1, "maxLength": 8000},
            "response_format": {"type": "string", "enum": ["b64_json", "url"]},
            "size": {"type": "string", "minLength": 1, "maxLength": 16},
            "watermark": {"type": "boolean"}})})})
    return text


def editor_labels(script):
    """编辑栏（窗口右侧 500 点）里实际显示的文字。"""
    window = max(script.one({"op": "windows"})["windows"], key=lambda row: row["w"] * row["h"])
    region = [window["x"] + window["w"] - 500, window["y"], 500, window["h"]]
    return [row["title"] for row in script.one({"op": "labels", "region": region})["labels"]]


def check(results, name, condition, detail=""):
    results[name] = bool(condition) if not detail else {"ok": bool(condition), "detail": detail}
    print(("  PASS " if condition else "  FAIL ") + name + (f" · {detail}" if detail else ""), flush=True)
    return bool(condition)


def titles(result):
    return [row["title"] for row in result["labels"]]


def main():
    keep = "--keep" in sys.argv
    OUT.mkdir(parents=True, exist_ok=True)
    results = {}
    with TemporaryDirectory(prefix="keyport-structure-") as tmp, ThreadingHTTPServer(("127.0.0.1", 0), Fixture) as server:
        directory = Path(tmp).resolve()
        Thread(target=server.serve_forever, daemon=True).start()
        base = f"http://127.0.0.1:{server.server_port}/v1"
        clean_stale()
        print("编译隔离试验包…", flush=True)
        mac, label = build()
        port = free_port()
        app, bundle_id, service = bundle(directory, mac, label, port)
        cli = app / "Contents/MacOS/keyport-cli"
        # 试验应用不读取真实 Agent 的同步状态。
        sync = app / "Contents/Resources/AgentSupport/sync.mjs"
        sync.write_text('console.log(JSON.stringify({detected:false,skill:"missing"}));\n')
        domain = f"gui/{os.getuid()}"
        process = None
        try:
            run(REGISTER, "-f", app)
            run("launchctl", "bootstrap", domain, service)
            # 应用在渠道接入之前启动：网关的唤醒信号只会唤起本次启动的应用。
            process = subprocess.Popen([str(app / "Contents/MacOS/KeyPort"), "--ax-port", str(port), "-KeyPortLanguage", "zh-Hans"],
                                       stdout=open(WORK / "app.log", "w"), stderr=subprocess.STDOUT)
            script = Script(port)
            for _ in range(150):
                if process.poll() is not None:
                    raise RuntimeError(f"试验应用提前退出，退出码 {process.returncode}")
                try:
                    with socket.create_connection(("127.0.0.1", port), timeout=1):
                        break
                except OSError:
                    time.sleep(0.2)
            else:
                raise RuntimeError("试验应用没有监听脚本端口")
            script({"op": "wait", "title": "KeyPort", "wait": 40})

            # 同一服务商、两个结构不同的 Manifest 渠道，外加一个内置渠道。
            # 放在应用启动之后接入：真实流程也是这样，网关的唤醒信号只会唤起本次启动的应用。
            text_uri = provision(cli, app, manifest_text(base, "火山方舟 · 文本"), ["chatCompletion", "listModels"])
            image_uri = provision(cli, app, manifest_image(base, "火山方舟 · 图像"), ["chatCompletion", "listModels", "generateImage"])
            builtin = admin(app, "add", provider="openai-compatible", slug="fixture-ark-builtin", origin=base,
                            secret=TOKEN, localAccess=True, displayName="火山方舟 · 内置")["uri"]
            for uri in (text_uri, image_uri, builtin):
                assert json.loads(run(cli, "describe", uri))["uri"] == uri
            described = {uri: json.loads(run(cli, "describe", uri)) for uri in (text_uri, image_uri, builtin)}
            check(results, "同一服务商两个渠道操作不同", len(described[text_uri]["operations"]) == 2 and len(described[image_uri]["operations"]) == 3)
            check(results, "两个渠道都识别出模型列表操作", described[text_uri]["modelListOperation"] == "listModels" and described[image_uri]["modelListOperation"] == "listModels")
            gateway_view = admin(app, "overview", omitAudit=True)
            gateway_uris = [row["uri"] for row in gateway_view["catalog"]["resources"]]
            check(results, "网关目录包含三个渠道", set(gateway_uris) >= {text_uri, image_uri, builtin}, gateway_uris)
            script({"op": "sleep", "wait": 5})
            # 应用自己的定时刷新应当把新渠道带进目录；不主动触发刷新。
            script({"op": "sleep", "wait": 5})
            state = script.one({"op": "model"})["state"]
            print("  应用状态（接入后 5 秒）:", json.dumps(state, ensure_ascii=False), flush=True)
            check(results, "应用目录自动刷新出三个渠道", set(state["catalog"]) >= {text_uri, image_uri, builtin}, state["catalog"])
            script({"op": "resize", "columns": 1440, "height": 900}, {"op": "wait", "title": text_uri, "wait": 30})
            script({"op": "shot", "path": str(OUT / "01-resources.png")})
            script({"op": "click", "role": "AXButton", "title": "编辑 火山方舟 · 文本"}, {"op": "wait", "title": "接口结构", "wait": 15})
            script({"op": "shot", "path": str(OUT / "02-text-editor.png")})

            # ---- 第 2 项：接口结构 ----
            visible = editor_labels(script)
            print("  编辑栏文字:", " | ".join(visible), flush=True)
            check(results, "文本渠道显示 Manifest 结构版本", any(t.startswith("Manifest · v1") for t in visible), [t for t in visible if t.startswith("Manifest")])
            check(results, "文本渠道显示服务名、Base URL、文档、鉴权",
                  all(any(t == key for t in visible) for key in ("服务名", "Base URL", "文档", "鉴权", "结构版本")))
            # 网关把请求头名统一成小写后返回。
            check(results, "文本渠道显示 Bearer 鉴权", "Bearer 令牌 · authorization" in visible, visible[:40])
            check(results, "文本渠道显示 2 项操作", "2 项操作" in visible)
            # 操作行是一个按钮，方法、路径和操作名合在一起，所以按包含关系核对。
            check(results, "文本渠道列出两项操作的方法和路径",
                  all(any(key in t for t in visible) for key in ("POST", "GET", "/chat/completions", "/models", "chatCompletion", "listModels")), visible)
            script({"op": "click", "role": "AXButton", "title": "listModels", "exact": False})
            visible = editor_labels(script)
            check(results, "展开后显示请求编码、响应格式、计费", all(any(t == key for t in visible) for key in ("请求编码", "响应格式", "计费", "无请求体", "JSON", "按服务商计费")), visible[:60])
            check(results, "无参数操作写明无需参数", "此操作无需参数" in visible)
            script({"op": "shot", "path": str(OUT / "03-text-structure.png")})

            script({"op": "click", "role": "AXButton", "title": "chatCompletion", "exact": False})
            visible = editor_labels(script)
            check(results, "对话操作显示输入字段与约束",
                  all(any(t == key for t in visible) for key in ("请求体", "model", "string", "prompt", "必填", "1–256 字符", "1–8000 字符")), visible[:80])
            script({"op": "shot", "path": str(OUT / "04-text-input.png")})

            # ---- 第 3 项：模型勾选 ----
            script({"op": "wait", "title": "个模型", "wait": 20})
            script({"op": "scroll", "role": "AXStaticText", "title": "个模型"})
            boxes = script.one({"op": "checkboxes"})["items"]
            check(results, "文本渠道模型列表读到 6 个模型并默认全选",
                  [b["name"] for b in boxes] == MODELS and all(b["value"] == 1 for b in boxes), boxes)
            script({"op": "shot", "path": str(OUT / "02b-text-models.png")})
            script({"op": "click", "role": "AXButton", "title": "关闭编辑栏"})
            script({"op": "wait", "role": "AXButton", "title": "编辑 火山方舟 · 内置", "wait": 15})

            # 内置渠道：模型列表随连接测试返回。
            script({"op": "click", "role": "AXButton", "title": "编辑 火山方舟 · 内置"}, {"op": "wait", "title": "接口结构", "wait": 15})
            script({"op": "wait", "title": "个模型", "wait": 20})
            check(results, "内置渠道显示内置预设", "内置预设" in editor_labels(script))
            script({"op": "scroll", "role": "AXStaticText", "title": "个模型"})
            boxes = script.one({"op": "checkboxes"})["items"]
            check(results, "内置渠道模型列表读到 6 个模型并默认全选",
                  [b["name"] for b in boxes] == MODELS and all(b["value"] == 1 for b in boxes), boxes)
            script({"op": "click", "role": "AXButton", "title": "关闭编辑栏"})
            script({"op": "wait", "role": "AXButton", "title": "编辑 火山方舟 · 图像", "wait": 15})

            # 图像渠道：结构差异。
            script({"op": "click", "role": "AXButton", "title": "编辑 火山方舟 · 图像"}, {"op": "wait", "title": "接口结构", "wait": 15})
            script({"op": "wait", "title": "个模型", "wait": 20})
            visible = editor_labels(script)
            check(results, "图像渠道显示 3 项操作", "3 项操作" in visible, visible[:40])
            check(results, "图像渠道列出图片生成路径", any("/images/generations" in t for t in visible), visible)
            script({"op": "scroll", "role": "AXStaticText", "title": "个模型"})
            script({"op": "click", "role": "AXButton", "title": "generateImage", "exact": False})
            visible = editor_labels(script)
            check(results, "图片操作显示文件来源和大小上限",
                  all(any(t == key for t in visible) for key in ("文件来源", "大小上限", "内嵌 /data/*/b64_json · image/png", "21 MB")), visible[:90])
            check(results, "图片操作显示枚举模型、布尔字段和长度范围",
                  all(any(t == key for t in visible) for key in ("seedream-5-5", "b64_json, url", "boolean", "1–16 字符")), visible[:90])
            script({"op": "shot", "path": str(OUT / "05-image-structure.png")})

            # 取消勾选两个模型并保存。展开图片操作后内容变长，先滚回模型区，懒加载列表才会生成勾选框。
            script({"op": "scroll", "role": "AXStaticText", "title": "个模型"})
            script({"op": "wait", "role": "AXCheckBox", "wait": 10})
            script({"op": "check", "rows": [0, 3], "value": "off"})
            boxes = script.one({"op": "checkboxes"})["items"]
            check(results, "取消勾选后两个模型未选中", [b["value"] for b in boxes] == [0, 1, 1, 0, 1, 1], boxes)
            check(results, "显示已排除数量", "已排除 2 个模型" in editor_labels(script))
            enabled = script.one({"op": "enabled", "role": "AXButton", "title": "保存"})["enabled"]
            check(results, "有改动时保存按钮可用", enabled)
            script({"op": "click", "role": "AXButton", "title": "保存"})
            script({"op": "wait", "role": "AXButton", "title": "编辑 火山方舟 · 图像", "wait": 20})
            time.sleep(1.5)
            saved = json.loads(run(cli, "describe", image_uri))
            # 脚本取消的是列表第 1、4 行（从 0 数）。
            blocked, restored, allowed = MODELS[3], MODELS[0], MODELS[1]
            check(results, "保存后网关记录两个排除模型", saved.get("excludedModels") == sorted([blocked, restored]), saved.get("excludedModels"))
            script({"op": "shot", "path": str(OUT / "06-after-save.png")})

            # 下一次调用立即被拦截；未取消的模型照常可用。
            code, answer = cli_invoke(cli, image_uri, "chatCompletion", {"body": {"model": blocked, "prompt": "hi"}})
            check(results, "被取消的模型下一次调用被拦截", code != 0 and answer.get("code") == "model_excluded", answer)
            code, answer = cli_invoke(cli, image_uri, "chatCompletion", {"body": {"model": allowed, "prompt": "hi"}})
            check(results, "未取消的模型照常调用", code == 0 and answer["data"]["choices"][0]["message"]["content"] == "ok:" + allowed, answer)
            code, answer = cli_invoke(cli, image_uri, "generateImage", {"body": {"model": restored, "prompt": "a cat", "response_format": "b64_json", "size": "1024x1024", "watermark": False}})
            check(results, "其他操作里被取消的模型同样被拦截", code != 0 and answer.get("code") == "model_excluded", answer)

            # 重新打开：保持取消；重新勾选一个后保存即恢复。
            script({"op": "click", "role": "AXButton", "title": "编辑 火山方舟 · 图像"}, {"op": "wait", "title": "接口结构", "wait": 15})
            script({"op": "wait", "title": "个模型", "wait": 20})
            script({"op": "scroll", "role": "AXStaticText", "title": "个模型"})
            boxes = script.one({"op": "checkboxes"})["items"]
            check(results, "重新打开后保持两个模型取消", [b["value"] for b in boxes] == [0, 1, 1, 0, 1, 1], boxes)
            script({"op": "check", "rows": [0], "value": "on"})
            script({"op": "click", "role": "AXButton", "title": "保存"})
            script({"op": "wait", "role": "AXButton", "title": "编辑 火山方舟 · 图像", "wait": 20})
            time.sleep(1.5)
            saved = json.loads(run(cli, "describe", image_uri))
            check(results, "重新勾选并保存后只剩一个排除模型", saved.get("excludedModels") == [blocked], saved.get("excludedModels"))
            code, answer = cli_invoke(cli, image_uri, "chatCompletion", {"body": {"model": restored, "prompt": "hi"}})
            check(results, "重新勾选的模型立即恢复可用", code == 0, answer)
            code, answer = cli_invoke(cli, image_uri, "chatCompletion", {"body": {"model": blocked, "prompt": "hi"}})
            check(results, "仍被停用的模型继续被拦截", code != 0 and answer.get("code") == "model_excluded", answer)

            # 模型列表读不到时，已停用的模型仍然列出，可以重新勾选。
            Fixture.models_status = 503
            script({"op": "click", "role": "AXButton", "title": "编辑 火山方舟 · 图像"}, {"op": "wait", "title": "接口结构", "wait": 15})
            script({"op": "wait", "title": "未读取模型列表，仅显示已取消勾选的模型", "wait": 20})
            script({"op": "scroll", "role": "AXStaticText", "title": "未读取模型列表，仅显示已取消勾选的模型"})
            boxes = script.one({"op": "checkboxes"})["items"]
            check(results, "模型列表读不到时仍列出已停用的模型", boxes == [{"name": blocked, "value": 0}], boxes)
            script({"op": "shot", "path": str(OUT / "07b-unreadable.png")})
            script({"op": "click", "role": "AXButton", "title": "关闭编辑栏"})
            Fixture.models_status = 200
            script({"op": "wait", "role": "AXButton", "title": "编辑 火山方舟 · 图像", "wait": 15})

            script({"op": "shot", "path": str(OUT / "07-reopened.png")})

            # ---- 第 4 项：测试连接 ----
            # Agent 修订 Manifest：把模型列表操作改成写操作、再加一项「探测」操作之后，
            # 行内测试连接仍然固定探测 Base URL。网关不允许修订时删除已有操作名，所以保留操作名、改掉方法和路径。
            revision = described[text_uri]["manifest"]
            revision["operations"] = [
                {"name": "chatCompletion", "method": "POST", "path": "/chat/completions", "requestEncoding": "json", "responseFormat": "json",
                 "inputSchema": object_schema({"body": object_schema({"model": {"type": "string"}, "prompt": {"type": "string"}})})},
                {"name": "listModels", "method": "POST", "path": "/models/search", "requestEncoding": "json", "responseFormat": "json",
                 "inputSchema": object_schema({"body": object_schema({"q": {"type": "string"}})})},
                {"name": "probeItems", "method": "POST", "path": "/items/search", "requestEncoding": "json", "responseFormat": "json",
                 "inputSchema": object_schema({"body": object_schema({"q": {"type": "string"}})})}]
            revised = mcp(cli, "keyport_resource_revise", {"uri": text_uri, "revision": described[text_uri]["manifestRevision"],
                                                           "manifest": revision, "requestID": str(uuid.uuid4())})
            check(results, "Agent 修订 Manifest 成功", revised.get("state") == "ready", revised)
            after = json.loads(run(cli, "describe", text_uri))
            check(results, "修订后不再有模型列表操作", after.get("modelListOperation") is None and len(after["operations"]) == 3, after.get("operations"))
            script({"op": "click", "role": "AXButton", "title": "资源选项 火山方舟 · 文本"})
            script({"op": "wait", "role": "AXButton", "title": "测试连接", "wait": 10})
            script({"op": "click", "role": "AXButton", "title": "测试连接"})
            script({"op": "wait", "title": "连接成功", "wait": 20})
            labels = titles(script.one({"op": "labels"}))
            check(results, "修订后行内测试连接成功", "连接成功" in labels, labels[:40])
            check(results, "行内测试不再要求调用 Manifest 操作", not any("Manifest" in t and "操作" in t for t in labels))
            probes = [entry for entry in Fixture.seen if entry[1] == "/v1" and entry[0] == "GET"]
            check(results, "测试连接只探测 Base URL", len(probes) == 1 and probes[0][2] == f"Bearer {TOKEN}", probes)
            script({"op": "shot", "path": str(OUT / "08-row-test.png")})

            # 凭证错误时仍视为可达。
            bad = provision(cli, app, manifest_text(base, "火山方舟 · 错误凭证"), ["chatCompletion", "listModels"], secret="wrong-" + uuid.uuid4().hex)
            script({"op": "wait", "role": "AXButton", "title": "资源选项 火山方舟 · 错误凭证", "wait": 15})
            script({"op": "click", "role": "AXButton", "title": "资源选项 火山方舟 · 错误凭证"})
            script({"op": "wait", "role": "AXButton", "title": "测试连接", "wait": 10})
            script({"op": "click", "role": "AXButton", "title": "测试连接"})
            script({"op": "wait", "title": "地址可达，凭证未确认（HTTP 401）", "wait": 20})
            check(results, "凭证错误时报告地址可达", True)
            script({"op": "shot", "path": str(OUT / "09-row-test-401.png")})

            # 英文界面下同样可用。
            script({"op": "language", "language": "en"}, {"op": "sleep", "wait": 1.5})
            script({"op": "click", "role": "AXButton", "title": "Edit 火山方舟 · 图像"}, {"op": "wait", "title": "Interface Structure", "wait": 15})
            script({"op": "wait", "title": "Model", "wait": 20})
            script({"op": "scroll", "role": "AXStaticText", "title": "Model"})
            visible = editor_labels(script)
            check(results, "英文界面显示结构与模型区",
                  all(any(t == key for t in visible) for key in ("Interface Structure", "3 actions", "Model List", "1 model excluded", "Bearer token · authorization")), visible[:120])
            script({"op": "shot", "path": str(OUT / "10-english.png")})

            script({"op": "quit"})
            process.wait(timeout=15)
            process = None
        finally:
            if process is not None and process.poll() is None:
                process.terminate()
                try:
                    process.wait(timeout=8)
                except subprocess.TimeoutExpired:
                    process.kill()
            subprocess.run(["launchctl", "bootout", f"{domain}/{label}"], capture_output=True)
            subprocess.run([REGISTER, "-u", str(app)], capture_output=True)
            for _ in range(16):
                if subprocess.run(["security", "delete-generic-password", "-s", label + "." + directory.name], capture_output=True).returncode:
                    break
            if keep:
                shutil.copytree(app, WORK / "kept-app", symlinks=True)
            server.shutdown()
    failed = [name for name, value in results.items() if not (value if isinstance(value, bool) else value["ok"])]
    (OUT / "results.json").write_text(json.dumps(results, ensure_ascii=False, indent=2) + "\n")
    print(f"\n{len(results) - len(failed)}/{len(results)} 项通过" + (f"，失败：{failed}" if failed else ""), flush=True)
    if failed:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
