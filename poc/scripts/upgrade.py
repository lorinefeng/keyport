"""校验 KeyPort 候选包，按原路径替换应用并保留本地回退包。"""

import argparse
from contextlib import closing
import ctypes
import fcntl
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import posixpath
import re
import shutil
import sqlite3
import stat
import subprocess
import sys
from tempfile import TemporaryDirectory, mkdtemp
from zipfile import BadZipFile, ZipFile


APP = "KeyPort.app"
BUNDLE_ID = "org.keyport.poc.desktop"
GATEWAY = "org.keyport.poc.gateway"
STABLE_JOB = GATEWAY + ".launcher"
RENAME_SWAP = 0x00000002
RENAME_EXCL = 0x00000004


class UpgradeError(Exception):
    pass


def run(*command):
    return subprocess.run(command, capture_output=True, text=True, timeout=90)


def checked(*command):
    result = run(*command)
    if result.returncode:
        raise UpgradeError(f"{Path(command[0]).name} 执行失败：{result.stderr.strip()}")
    return result.stdout


def sha256(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def expected_hash(archive):
    manifest = archive.with_name("SHA256SUMS.txt")
    with manifest.open() as stream:
        matches = [
            match[1] for line in stream
            if (match := re.fullmatch(r"([0-9a-f]{64}) [ *](.+)", line.rstrip("\n")))
            and match[2] == archive.name
        ]
    if len(matches) != 1:
        raise UpgradeError("SHA256SUMS.txt 须包含候选压缩包的唯一校验项")
    return matches[0]


def stage_archive(archive, directory):
    verified = directory / archive.name
    shutil.copyfile(archive, verified)
    if sha256(verified) != expected_hash(archive):
        raise UpgradeError("候选压缩包的 SHA-256 不匹配")
    return extract_bundle(verified, directory)


def inspect_archive(archive):
    with ZipFile(archive) as bundle:
        names = set()
        links = set()
        for item in bundle.infolist():
            path = PurePosixPath(item.filename)
            if (not path.parts or path.parts[0] not in {APP, "__MACOSX"} or ".." in path.parts
                    or "\\" in item.filename or path in names):
                raise UpgradeError("候选压缩包包含无效路径")
            names.add(path)
            mode = item.external_attr >> 16
            if stat.S_ISLNK(mode):
                if item.file_size > 4096:
                    raise UpgradeError("候选压缩包包含无效链接")
                target = bundle.read(item).decode("utf-8")
                resolved = posixpath.normpath(posixpath.join(str(path.parent), target))
                if path.parts[0] != APP or not resolved.startswith(APP + "/"):
                    raise UpgradeError("候选压缩包的链接指向包外")
                links.add(path)
            elif stat.S_IFMT(mode) not in (0, stat.S_IFREG, stat.S_IFDIR):
                raise UpgradeError("候选压缩包包含不受支持的条目")
        if any(link in path.parents for path in names for link in links):
            raise UpgradeError("候选压缩包包含经符号链接写入的路径")


def inspect_bundle(path):
    if path.is_symlink() or not path.is_dir():
        raise UpgradeError("目标须为完整的 KeyPort 应用包")
    contents = path / "Contents"
    with (contents / "Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    if (info.get("CFBundleIdentifier") != BUNDLE_ID or info.get("CFBundleName") != "KeyPort"
            or info.get("CFBundleExecutable") != "KeyPort"):
        raise UpgradeError("应用名称或 bundle ID 与 KeyPort 不符")
    build = info.get("CFBundleVersion")
    if not isinstance(build, str) or not re.fullmatch(r"[1-9][0-9]*", build):
        raise UpgradeError("KeyPort 构建版本格式无效")
    for executable in ("KeyPort", "keyportd", "keyport-cli"):
        program = contents / "MacOS" / executable
        if program.is_symlink() or not program.is_file() or not os.access(program, os.X_OK):
            raise UpgradeError("KeyPort 应用包缺少可执行组件")
    manifest = contents / "Library" / "LaunchAgents" / (GATEWAY + ".plist")
    with manifest.open("rb") as stream:
        job = plistlib.load(stream)
    services = job.get("MachServices")
    if (job.get("Label") != GATEWAY or job.get("BundleProgram") != "Contents/MacOS/keyportd"
            or not isinstance(services, dict)
            or not all(services.get(GATEWAY + "." + name) is True for name in ("public", "admin"))):
        raise UpgradeError("KeyPort 后台组件配置无效")
    launcher_config = manifest.with_name(STABLE_JOB + ".plist")
    if launcher_config.exists():
        with launcher_config.open("rb") as stream:
            launcher = plistlib.load(stream)
        executable = contents / "MacOS" / "keyport-launcher"
        if (launcher != {**job, "Label": STABLE_JOB, "BundleProgram": "Contents/MacOS/keyport-launcher"}
                or executable.is_symlink() or not executable.is_file() or not os.access(executable, os.X_OK)):
            raise UpgradeError("KeyPort 固定启动组件配置无效")
    checked("/usr/bin/codesign", "--verify", "--deep", "--strict", path)
    return int(build)


def extract_bundle(archive, directory):
    inspect_archive(archive)
    checked("/usr/bin/ditto", "-x", "-k", archive, directory)
    app = directory / APP
    return app, inspect_bundle(app)


def blocked(target):
    home = Path.home() / "Applications" / APP
    system = Path("/Applications") / APP
    reasons = []
    for path in (home, system):
        if path.resolve() != target.resolve() and (path.exists() or path.is_symlink()):
            reasons.append("另一个标准安装路径已存在 KeyPort")
    for name, message in (("KeyPort", "KeyPort 前台仍在运行"), ("keyportd", "KeyPort 后台仍在运行")):
        result = run("/usr/bin/pgrep", "-x", name)
        if result.returncode == 0:
            reasons.append(message)
        elif result.returncode != 1:
            raise UpgradeError("无法确认 KeyPort 进程状态")
    for job_label in (GATEWAY, STABLE_JOB):
        job = run("/bin/launchctl", "print", f"gui/{os.getuid()}/{job_label}")
        if job.returncode == 0:
            reasons.append("KeyPort 后台项仍已加载")
        elif "Could not find service" not in job.stderr and "Could not find domain" not in job.stderr:
            raise UpgradeError("无法确认 KeyPort 后台项状态")
    return reasons


def require_idle(target):
    reasons = blocked(target)
    if reasons:
        raise UpgradeError("；".join(reasons))


def exchange(source, target, *, replace):
    # 标志值来自 macOS SDK 的 sys/stdio.h。
    rename = ctypes.CDLL("/usr/lib/libSystem.B.dylib", use_errno=True).renamex_np
    rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    rename.restype = ctypes.c_int
    flag = RENAME_SWAP if replace else RENAME_EXCL
    if rename(os.fsencode(source), os.fsencode(target), flag) != 0:
        raise UpgradeError(f"无法原位替换应用包：{os.strerror(ctypes.get_errno())}")


def private_backups(backups):
    backups.mkdir(mode=0o700, parents=True, exist_ok=True)
    attributes = backups.stat(follow_symlinks=False)
    if not stat.S_ISDIR(attributes.st_mode) or attributes.st_uid != os.getuid() or attributes.st_mode & 0o077:
        raise UpgradeError("升级备份目录须为当前用户的私有目录")


def save_backup(target, current, database, backups):
    private_backups(backups)
    directory = Path(mkdtemp(prefix=f"build-{current}-", dir=backups))
    old_package = directory / f"KeyPort-build-{current}.zip"
    checked("/usr/bin/ditto", "-c", "-k", "--keepParent", "--sequesterRsrc", target, old_package)
    with TemporaryDirectory(prefix=".backup-check-", dir=directory) as tmp:
        _, archived = extract_bundle(old_package, Path(tmp))
        if archived != current:
            raise UpgradeError("回退包中的构建版本不符")
    (directory / "SHA256SUMS.txt").write_text(f"{sha256(old_package)}  {old_package.name}\n")
    if database.exists():
        if database.is_symlink() or not database.is_file():
            raise UpgradeError("无法确认 KeyPort 数据库文件")
        with closing(sqlite3.connect(database.as_uri() + "?mode=ro", uri=True)) as source:
            with closing(sqlite3.connect(directory / "catalog.sqlite")) as snapshot:
                source.backup(snapshot)
    return directory


def apply_bundle(staged, target, wanted, current, database, backups, *, idle=require_idle):
    idle(target)
    original = target.stat(follow_symlinks=False) if current is not None else None
    if original is not None and inspect_bundle(target) != current:
        raise UpgradeError("现有应用已变化，请重新检查升级")
    previous = save_backup(target, current, database, backups) if current is not None else None
    idle(target)
    if original is not None:
        observed = target.stat(follow_symlinks=False)
        if (original.st_dev, original.st_ino) != (observed.st_dev, observed.st_ino) or inspect_bundle(target) != current:
            raise UpgradeError("现有应用在备份期间发生变化")
    exchange(staged, target, replace=current is not None)
    try:
        if inspect_bundle(target) != wanted:
            raise UpgradeError("安装后的构建版本不符")
        if current is not None and inspect_bundle(staged) != current:
            raise UpgradeError("未能确认交换后的旧应用包")
    except (UpgradeError, OSError, plistlib.InvalidFileException, subprocess.TimeoutExpired):
        if current is not None and staged.is_dir() and not staged.is_symlink():
            exchange(staged, target, replace=True)
        elif current is None:
            exchange(target, staged, replace=False)
        raise
    return previous


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path, help="候选或回退 ZIP，须与 SHA256SUMS.txt 位于同一目录")
    parser.add_argument("--system", action="store_true", help="目标为 /Applications，默认使用 ~/Applications")
    parser.add_argument("--apply", action="store_true", help="执行替换。缺省仅检查候选包与安装状态")
    parser.add_argument("--rollback", action="store_true", help="允许应用包回退到较早构建")
    args = parser.parse_args()
    target = (Path("/Applications") if args.system else Path.home() / "Applications") / APP
    support = Path.home() / "Library" / "Application Support"
    archive = args.archive.resolve(strict=True)
    current = inspect_bundle(target) if target.exists() or target.is_symlink() else None

    if args.apply:
        require_idle(target)
        target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with TemporaryDirectory(prefix=".keyport-upgrade-", dir=target.parent if args.apply else None) as tmp:
        staged, wanted = stage_archive(archive, Path(tmp))
        if current is not None and wanted < current and not args.rollback:
            raise UpgradeError("早于当前构建的候选包请使用 --rollback")
        result = {"action": "check", "currentBuild": current, "candidateBuild": wanted,
                  "target": str(target), "blockers": blocked(target)}
        if args.apply:
            backups = support / "KeyPort-Upgrade"
            private_backups(backups)
            lock = backups / ".upgrade.lock"
            descriptor = os.open(lock, os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600)
            with os.fdopen(descriptor, "r+b") as guard:
                try:
                    fcntl.flock(guard, fcntl.LOCK_EX | fcntl.LOCK_NB)
                except BlockingIOError:
                    raise UpgradeError("已有一次 KeyPort 升级正在运行") from None
                backup = apply_bundle(staged, target, wanted, current, support / "KeyPort-PoC" / "catalog.sqlite", backups)
            result.update(action="applied", blockers=[], backup=str(backup) if backup else None)
        print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    try:
        main()
    except (UpgradeError, OSError, plistlib.InvalidFileException, BadZipFile, sqlite3.Error,
            UnicodeError, subprocess.TimeoutExpired) as error:
        print(json.dumps({"error": str(error)}, ensure_ascii=False), file=sys.stderr)
        sys.exit(1)
