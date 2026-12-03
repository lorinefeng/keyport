"""在干净的 macOS 测试账户安装候选 DMG，验证正常的应用入口。"""

import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from time import monotonic, sleep
from uuid import UUID

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from disk_image import mounted_image
from upgrade import APP, GATEWAY, checked, expected_hash, inspect_bundle, sha256


def run_trial(image):
    home = Path.home()
    app = home / "Applications" / APP
    service = f"gui/{os.getuid()}/{GATEWAY}"
    if app.exists() or (Path("/Applications") / APP).exists() or subprocess.run(
        ["/bin/launchctl", "print", service], capture_output=True,
    ).returncode == 0:
        raise RuntimeError("请使用尚未安装 KeyPort 的测试账户")
    digest = sha256(image)
    if digest != expected_hash(image):
        raise RuntimeError("候选 DMG 的 SHA-256 不匹配")
    app.parent.mkdir(exist_ok=True)
    with TemporaryDirectory(prefix="keyport-first-run-") as workspace:
        with mounted_image(image, Path(workspace) / "volume") as mount:
            checked("/usr/bin/ditto", mount / APP, app)
    build = inspect_bundle(app)
    contents = app / "Contents"
    cli = contents / "MacOS/keyport-cli"
    started = monotonic()
    checked("/usr/bin/open", "-gj", app)
    deadline = monotonic() + 60
    while True:
        reply = subprocess.run([cli, "doctor"], capture_output=True, text=True, timeout=12)
        if reply.returncode == 0:
            local = json.loads(reply.stdout)
            break
        if monotonic() >= deadline:
            raise RuntimeError(f"首次启动后网关未就绪：{reply.stderr.strip()}")
        sleep(2)
    first_receipt_seconds = round(monotonic() - started, 2)
    sync = contents / "Resources/AgentSupport/sync.mjs"
    checked(contents / "MacOS/keyport-node", sync, "install", "codex", "--mcp")
    integration = json.loads(checked(contents / "MacOS/keyport-node", sync, "detect", "codex"))
    transport = json.loads(checked("codex", "mcp", "get", "keyport", "--json"))["transport"]
    if integration["skill"] != "synced" or transport["command"] != str(cli) or transport["args"] != ["mcp"]:
        raise RuntimeError("Codex 未读回随包 Skill 或 MCP 配置")
    requests = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-11-25"}},
        {"jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": {"name": "keyport_doctor", "arguments": {}}},
    ]
    rpc = subprocess.run([transport["command"], *transport["args"]], capture_output=True, text=True,
                         input="".join(json.dumps(item) + "\n" for item in requests), timeout=15, check=True)
    result = next(entry for line in rpc.stdout.splitlines() if (entry := json.loads(line))["id"] == 2)["result"]
    remote = result.get("structuredContent", {})
    if (result.get("isError") or local.get("upstream") != "localFixture" or remote.get("upstream") != "localFixture"
            or UUID(local["receipt"]) == UUID(remote["receipt"])):
        raise RuntimeError("CLI 和 Codex 注册的 MCP 未各取得一个本机调用回执")
    return {"build": build, "imageSHA256": digest, "macOS": checked("/usr/bin/sw_vers", "-productVersion").strip(),
            "macOSBuild": checked("/usr/bin/sw_vers", "-buildVersion").strip(), "agent": checked("codex", "--version").strip(),
            "timeToFirstReceiptSeconds": first_receipt_seconds, "skillSynchronized": True,
            "clientConfigReadback": True, "distinctCLIMCPReceipts": True}


if __name__ == "__main__":
    print(json.dumps(run_trial(Path(sys.argv[1]).resolve(strict=True)), ensure_ascii=False, indent=2))
