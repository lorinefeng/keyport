"""绑定钥匙串组件、网关和桌面的运行签名。"""

import base64
import json
from pathlib import Path
import re
import subprocess
import sys
from tempfile import TemporaryDirectory


def checked(*command):
    return subprocess.run(command, capture_output=True, text=True, check=True, timeout=30)


def code_hash(path):
    result = checked("/usr/bin/codesign", "--display", "--verbose=4", path)
    hashes = re.findall(r"^CDHash=([a-f0-9]{40})$", result.stderr, re.M)
    if len(hashes) != 1:
        raise ValueError(f"无法核对 {path.name} 的 arm64 运行签名")
    return hashes[0]


def authorize(app, sign):
    binaries = app / "Contents/MacOS"
    roles = {"gateway": "keyportd", "desktop": "KeyPort", "helper": "keyport-vault"}
    statement = {"version": 1, **{role: code_hash(binaries / file) for role, file in roles.items()}}
    payload = json.dumps(statement, separators=(",", ":"), sort_keys=True).encode()
    with TemporaryDirectory(prefix="keyport-vault-sign-") as staging:
        document = Path(staging) / "authorization.json"
        document.write_bytes(payload)
        signature = sign(document).strip()
    if len(base64.b64decode(signature, validate=True)) != 64:
        raise ValueError("无法生成钥匙串组件的签名授权")
    envelope = json.dumps({"payload": base64.b64encode(payload).decode(), "signature": signature}, separators=(",", ":"))
    checked("/usr/bin/xattr", "-w", "org.keyport.vault.authorization", envelope, binaries / "keyportd")


if __name__ == "__main__":
    authorize(Path(sys.argv[1]), lambda document: checked(sys.argv[2], "--account", sys.argv[3], "-p", document).stdout)
