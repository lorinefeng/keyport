"""从签名应用包的 arm64 Mach-O 核对实际部署目标。"""

import argparse
import json
import plistlib
import re
import subprocess
from pathlib import Path


MACHO = {bytes.fromhex(value) for value in (
    "feedface", "cefaedfe", "feedfacf", "cffaedfe", "cafebabe", "bebafeca", "cafebabf", "bfbafeca"
)}


def version_parts(raw):
    parts = tuple(map(int, raw.split(".")))
    return parts + (0,) * (3 - len(parts))


def check(app):
    contents = app / "Contents"
    with (contents / "Info.plist").open("rb") as stream:
        declared = plistlib.load(stream)["LSMinimumSystemVersion"]
    expected = (Path(__file__).resolve().parents[1] / "release/minimum-macos.txt").read_text().strip()
    if version_parts(declared) != version_parts(expected):
        raise ValueError(f"应用声明最低 macOS {declared}，构建目标为 {expected}")
    binaries = {}
    for path in sorted(contents.rglob("*")):
        if path.is_symlink() or not path.is_file():
            continue
        with path.open("rb") as stream:
            if stream.read(4) not in MACHO:
                continue
        relative = path.relative_to(contents).as_posix()
        info = subprocess.run(["xcrun", "vtool", "-arch", "arm64", "-show-build", path],
                              check=False, capture_output=True, text=True)
        if info.returncode:
            raise ValueError(f"{relative} 无法读取 arm64 部署目标")
        declared_targets = []
        for command in info.stdout.split("Load command"):
            if "LC_BUILD_VERSION" in command and re.search(r"platform\s+(?:MACOS|1)\b", command):
                field = "minos"
            elif "LC_VERSION_MIN_MACOSX" in command:
                field = "version"
            else:
                continue
            match = re.search(rf"^\s*{field}\s+(\d+(?:\.\d+){{0,2}})\s*$", command, re.M)
            if match:
                declared_targets.append(match[1])
        if not declared_targets:
            raise ValueError(f"{relative} 缺少可核对的 macOS 部署目标")
        minimum = max(declared_targets, key=version_parts)
        if version_parts(minimum) > version_parts(declared):
            raise ValueError(f"{relative} 要求 macOS {minimum}，高于应用声明的 {declared}")
        binaries[relative] = minimum
    for required in ("KeyPort", "keyportd", "keyport-cli", "keyport-node", "keyport-config"):
        if "MacOS/" + required not in binaries:
            raise ValueError(f"应用缺少需要核对的 MacOS/{required}")
    return {"declaredMinimum": declared, "arm64DeploymentTargets": binaries}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    args = parser.parse_args()
    try:
        print(json.dumps(check(args.app), ensure_ascii=False, indent=2))
    except (OSError, ValueError, KeyError) as error:
        parser.exit(1, str(error) + "\n")
