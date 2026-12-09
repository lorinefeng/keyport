"""构建和复验 KeyPort 磁盘映像。签名版在提交公证前写入独立目录。"""

import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys
from tempfile import TemporaryDirectory

from upgrade import APP, BUNDLE_ID, UpgradeError, checked, exchange, expected_hash, inspect_bundle, run, sha256, stage_archive


def developer_identity(selection):
    identities = checked("/usr/bin/security", "find-identity", "-p", "codesigning", "-v")
    matches = [
        (digest, team) for digest, name, team in re.findall(
            r'^\s*\d+\)\s+([0-9A-Fa-f]{40})\s+"(Developer ID Application: [^"]+ \(([A-Z0-9]{10})\))"',
            identities, re.MULTILINE,
        )
        if selection.upper() == digest.upper() or selection == name
    ]
    if len(matches) != 1:
        raise UpgradeError("未找到唯一匹配的 Developer ID Application 签名身份")
    return matches[0]


def verify_developer_signature(path, team, *, executable):
    requirement = ('anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists '
                   f'and certificate leaf[subject.OU] = "{team}"')
    checked("/usr/bin/codesign", "--verify", "--strict", "-R", requirement, path)
    display = run("/usr/bin/codesign", "--display", "--verbose=4", path)
    if display.returncode or not re.search(r"^Timestamp=.+$", display.stderr, re.MULTILINE):
        raise UpgradeError(f"{path.name} 缺少可核验的安全时间戳")
    if executable:
        flags = re.search(r"\bflags=0x([0-9a-f]+)", display.stderr, re.IGNORECASE)
        if not flags or not int(flags[1], 16) & 0x10000:
            raise UpgradeError(f"{path.name} 缺少 Hardened Runtime")
        entitlements = checked("/usr/bin/codesign", "--display", "--xml", "--entitlements", "-", path)
        if entitlements.strip() and plistlib.loads(entitlements.encode()).get("com.apple.security.get-task-allow"):
            raise UpgradeError(f"{path.name} 包含调试授权")


def bundle_inventory(app):
    files = {}
    for item in app.rglob("*"):
        value = item.lstat()
        if stat.S_ISLNK(value.st_mode):
            files[item.relative_to(app)] = ("link", os.readlink(item))
        elif stat.S_ISREG(value.st_mode):
            files[item.relative_to(app)] = (stat.S_IMODE(value.st_mode), sha256(item))
    return files


@contextmanager
def mounted_image(image, mountpoint):
    mountpoint.mkdir()
    checked("/usr/bin/hdiutil", "attach", "-readonly", "-nobrowse", "-noautoopen",
            "-mountpoint", mountpoint, image)
    try:
        yield mountpoint
    finally:
        checked("/usr/bin/hdiutil", "detach", mountpoint)


def verify_copied_runtime(app):
    binaries = app / "Contents" / "MacOS"
    cli = binaries / "keyport-cli"
    requests = (
        '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}\n'
        '{"jsonrpc":"2.0","id":2,"method":"tools/list"}\n'
    )
    result = subprocess.run([cli, "mcp"], input=requests, capture_output=True, text=True, timeout=15)
    if result.returncode:
        raise UpgradeError("从磁盘映像复制后的 CLI 无法启动 MCP")
    init, listing = (json.loads(line) for line in result.stdout.splitlines())
    tools = {item["name"] for item in listing["result"]["tools"]}
    expected = {"keyport_list","keyport_describe","keyport_invoke","keyport_result","keyport_calls","keyport_call_status","keyport_call_refresh","keyport_doctor"} | {
        f"keyport_resource_{verb}" for verb in ("spec","capabilities","validate","submit","revise","status","cancel")
    }
    with (app / "Contents/Info.plist").open("rb") as info:
        version = plistlib.load(info)["CFBundleShortVersionString"]
    if tuple(int(part) for part in version.split(".")) >= (0, 6, 1):
        expected |= {f"keyport_project_{verb}" for verb in ("list","resolve","create","bind","describe","status","use")}
    if tuple(int(part) for part in version.split(".")) >= (0, 6, 2):
        expected.add("keyport_project_assign")
    if init["result"]["serverInfo"]["name"] != "keyport" or tools != expected:
        raise UpgradeError("从磁盘映像复制后的 MCP 工具清单不一致")
    version = checked(binaries / "keyport-node", "--version").strip()
    if not re.fullmatch(r"v[0-9]+\.[0-9]+\.[0-9]+", version):
        raise UpgradeError("从磁盘映像复制后的 Node 版本不可用")
    result = {"mcpTools": sorted(tools), "bundledNodeVersion": version}
    if stable_vault_envelope(app) is not None:
        result["stableVaultAuthorizationPresent"] = True
        if "cmd LC_UUID" not in checked("/usr/bin/otool", "-l", binaries / "keyport-vault"):
            raise UpgradeError("随包钥匙串组件缺少运行所需的 LC_UUID")
        if checked(binaries / "keyportd", "--check-vault").strip() != "ready":
            raise UpgradeError("复制出的网关未能启动随包钥匙串组件")
        result["stableVaultStarted"] = True
        launcher = binaries / "keyport-launcher"
        if launcher.is_file():
            if checked(launcher, "--check-vault").strip() != "ready":
                raise UpgradeError("复制出的后台启动组件未能运行已验证的网关")
            result["stableGatewayLauncherStarted"] = True
            result["stableGatewayLauncherSHA256"] = sha256(launcher)
    return result


def stable_vault_envelope(app):
    contents = app / "Contents"
    with (contents / "Info.plist").open("rb") as stream:
        if not plistlib.load(stream).get("KeyPortStableVault"):
            return None
    if not (contents / "MacOS/keyport-vault").is_file():
        raise UpgradeError("包内缺少固定钥匙串组件")
    authorization = checked("/usr/bin/xattr", "-p", "org.keyport.vault.authorization", contents / "MacOS/keyportd").strip()
    if not authorization:
        raise UpgradeError("包内缺少钥匙串组件授权")
    return authorization


def publish_image(staged, output, variant):
    if output.is_symlink():
        raise UpgradeError("磁盘映像目录须为实际目录")
    replace = output.exists()
    if replace:
        receipt = output / "image-verification.json"
        if not receipt.is_file() or receipt.is_symlink():
            raise UpgradeError("输出目录已有其他文件")
        previous = json.loads(receipt.read_text())
        old_name = previous.get("file")
        entries = list(output.iterdir())
        if (previous.get("variant") != variant or not isinstance(old_name, str)
                or not re.fullmatch(r"KeyPort-[0-9.]+-macOS-arm64-" + variant + r"\.dmg", old_name)
                or {p.name for p in entries} != {old_name, "SHA256SUMS.txt", receipt.name}
                or any(p.is_symlink() or not p.is_file() for p in entries)):
            raise UpgradeError("输出目录已有其他文件")
    exchange(staged, output, replace=replace)


def make_image(app, output, signing):
    build = inspect_bundle(app)
    contents = app / "Contents"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    version = info.get("CFBundleShortVersionString")
    if not isinstance(version, str) or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
        raise UpgradeError("KeyPort 发布版本格式无效")
    binaries = sorted((contents / "MacOS").iterdir())
    for binary in binaries:
        if checked("/usr/bin/lipo", "-archs", binary).strip() != "arm64":
            raise UpgradeError(f"{binary.name} 的架构不符合 Apple Silicon 候选包")
    if signing:
        identity, team = signing
        for binary in [app, *binaries]:
            verify_developer_signature(binary, team, executable=True)

    expected = bundle_inventory(app)
    output.parent.mkdir(parents=True, exist_ok=True)
    variant = "signed" if signing else "development"
    filename = f"KeyPort-{version}-macOS-arm64-{variant}.dmg"
    with TemporaryDirectory(prefix=".keyport-dmg-", dir=output.parent) as tmp:
        root = Path(tmp)
        payload = root / "payload"
        payload.mkdir()
        checked("/usr/bin/ditto", app, payload / APP)
        (payload / "Applications").symlink_to("/Applications")
        image = root / filename
        checked("/usr/bin/hdiutil", "create", "-srcfolder", payload, "-volname", "KeyPort",
                "-fs", "HFS+", "-format", "UDZO", image)
        if signing:
            checked("/usr/bin/codesign", "--sign", identity, "--timestamp",
                    "--identifier", BUNDLE_ID + ".dmg", image)
            verify_developer_signature(image, team, executable=False)
        checked("/usr/bin/hdiutil", "verify", image)

        with mounted_image(image, root / "volume") as mount:
            alias = mount / "Applications"
            if not alias.is_symlink() or os.readlink(alias) != "/Applications":
                raise UpgradeError("磁盘映像缺少 Applications 快捷方式")
            if inspect_bundle(mount / APP) != build or bundle_inventory(mount / APP) != expected:
                raise UpgradeError("磁盘映像中的应用内容与原包不一致")
            destination = root / "Installed Copy" / APP
            checked("/usr/bin/ditto", mount / APP, destination)
        if inspect_bundle(destination) != build or bundle_inventory(destination) != expected:
            raise UpgradeError("从磁盘映像复制后的应用内容不一致")
        runtime = verify_copied_runtime(destination)

        evidence = {
            "build": build, "variant": variant, "file": filename, "bytes": image.stat().st_size,
            "sha256": sha256(image), "appFilesAndLinks": len(expected), "sourceAndCopiedAppMatched": True,
            "readOnlyMountVerified": True, "applicationsLinkVerified": True, "runtimeFromCopy": runtime,
            "developerIDVerified": bool(signing), "notarization": "pending" if signing else "not_submitted",
        }
        manifest = root / "SHA256SUMS.txt"
        manifest.write_text(f"{evidence['sha256']}  {filename}\n")
        receipt = root / "image-verification.json"
        receipt.write_text(json.dumps(evidence, ensure_ascii=False, indent=2) + "\n")
        publication = root / "publication"
        publication.mkdir()
        for file in (image, manifest, receipt):
            file.replace(publication / file.name)
        publish_image(publication, output, variant)
    return evidence


def verify_existing_image(image, archive):
    image_hash = sha256(image)
    if image_hash != expected_hash(image):
        raise UpgradeError("磁盘映像的 SHA-256 不匹配")
    checked("/usr/bin/hdiutil", "verify", image)
    with TemporaryDirectory(prefix="keyport-verify-image-") as temporary:
        root = Path(temporary)
        zipped, build = stage_archive(archive, root)
        archive_inventory = bundle_inventory(zipped)
        expected_vault = stable_vault_envelope(zipped)
        with mounted_image(image, root / "volume") as mount:
            source = mount / APP
            alias = mount / "Applications"
            if not alias.is_symlink() or os.readlink(alias) != "/Applications":
                raise UpgradeError("磁盘映像缺少 Applications 快捷方式")
            if (inspect_bundle(source) != build or bundle_inventory(source) != archive_inventory
                    or stable_vault_envelope(source) != expected_vault):
                raise UpgradeError("DMG 与 ZIP 中的签名应用内容不一致")
            installed = root / "Installed App" / APP
            installed.parent.mkdir()
            checked("/usr/bin/ditto", source, installed)
        if (inspect_bundle(installed) != build or bundle_inventory(installed) != archive_inventory
                or stable_vault_envelope(installed) != expected_vault):
            raise UpgradeError("复制后的应用与候选包不一致")
        runtime = verify_copied_runtime(installed)
    return {"build":build,"imageSHA256":image_hash,"zipSHA256":expected_hash(archive),
            "macOS":checked("/usr/bin/sw_vers","-productVersion").strip(),
            "macOSBuild":checked("/usr/bin/sw_vers","-buildVersion").strip(),
            "architecture":checked("/usr/bin/uname","-m").strip(),
            "archiveAndInstalledAppMatched":True,"runtimeFromCopiedApp":runtime}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=Path(".build/KeyPort.app"))
    parser.add_argument("--out", type=Path, default=Path(".build/disk-image"))
    parser.add_argument("--developer-id", help="已安装的 Developer ID Application 身份名称或 SHA-1")
    parser.add_argument("--verify-image", type=Path, help="复验已有候选 DMG，不重新打包")
    parser.add_argument("--archive", type=Path, help="同版本的候选 ZIP")
    args = parser.parse_args()
    if args.verify_image or args.archive:
        if not (args.verify_image and args.archive):
            parser.error("--verify-image 与 --archive 需一起使用")
        result = verify_existing_image(args.verify_image.resolve(strict=True), args.archive.resolve(strict=True))
    else:
        signing = developer_identity(args.developer_id) if args.developer_id else None
        output = args.out.resolve() / ("signed" if signing else "development")
        result = make_image(args.app.resolve(strict=True), output, signing)
    print(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    try:
        main()
    except (UpgradeError, ValueError, KeyError, OSError, plistlib.InvalidFileException, subprocess.TimeoutExpired) as error:
        print(json.dumps({"error": str(error)}, ensure_ascii=False), file=sys.stderr)
        sys.exit(1)
