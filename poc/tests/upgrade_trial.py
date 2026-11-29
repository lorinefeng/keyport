"""用签名应用包和临时数据验证原位安装、升级及回退。"""

import argparse
from contextlib import closing
import json
from pathlib import Path
import plistlib
import shutil
import sqlite3
import sys
from tempfile import TemporaryDirectory
from unittest.mock import patch


sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import upgrade


def prepare_previous(target, staged, wanted, previous_app):
    upgrade.checked("/usr/bin/ditto", previous_app or staged, target)
    if previous_app is None:
        # CI 没装历史构建时，重签带旧版本号的同结构测试包。
        info = target / "Contents" / "Info.plist"
        data = plistlib.loads(info.read_bytes())
        data["CFBundleVersion"] = str(wanted - 1)
        info.write_bytes(plistlib.dumps(data))
        upgrade.checked("/usr/bin/codesign", "--force", "--sign", "-", "--options", "runtime", target)
    return upgrade.inspect_bundle(target)


def expect_failure(action, reason):
    try:
        action()
    except upgrade.UpgradeError as error:
        assert reason in str(error), str(error)
    else:
        raise AssertionError("预期拒绝，实际成功")


def run(archive, previous_app):
    # 所有包和数据库均位于本次试验目录。系统后台项从未写入。
    with TemporaryDirectory(prefix="keyport-upgrade-trial-") as tmp:
        root = Path(tmp)
        staging = root / "candidate"
        staging.mkdir()
        staged, wanted = upgrade.stage_archive(archive, staging)
        applications = root / "Applications"
        applications.mkdir()
        target = applications / upgrade.APP
        state = root / "state"
        state.mkdir()
        database = state / "catalog.sqlite"
        media = state / "local-result.bin"
        media.write_bytes(b"keyport-generated-fixture")
        with closing(sqlite3.connect(database)) as connection:
            connection.executescript("CREATE TABLE resources(uri TEXT); INSERT INTO resources VALUES ('keyport://api/fixture');")
        original_db = upgrade.sha256(database)
        backups = root / "backups"

        invalid = root / "invalid-archive"
        invalid.mkdir()
        swapped = invalid / archive.name
        shutil.copyfile(archive, swapped)
        (invalid / "SHA256SUMS.txt").write_text("0" * 64 + f"  {swapped.name}\n")
        bad_stage = root / "bad-stage"
        bad_stage.mkdir()
        expect_failure(lambda: upgrade.stage_archive(swapped, bad_stage), "SHA-256")
        assert not (bad_stage / upgrade.APP).exists()

        old = prepare_previous(target, staged, wanted, previous_app)
        assert old < wanted
        executable = Path("Contents/MacOS/KeyPort")
        old_binary = upgrade.sha256(target / executable)
        new_binary = upgrade.sha256(staged / executable)

        invalid_app = invalid / upgrade.APP
        upgrade.checked("/usr/bin/ditto", target, invalid_app)
        icon = invalid_app / "Contents" / "Resources" / "AppIcon.icns"
        icon.write_bytes(b"invalid icon")
        expect_failure(lambda: upgrade.inspect_bundle(invalid_app), "codesign")

        def busy(_):
            raise upgrade.UpgradeError("前台仍在运行")

        expect_failure(lambda: upgrade.apply_bundle(staged, target, wanted, old, database, backups, idle=busy), "前台仍在运行")
        assert upgrade.sha256(target / executable) == old_binary and not backups.exists()

        def ready(_):
            pass

        inspect = upgrade.inspect_bundle

        def fail_after_swap(bundle):
            build = inspect(bundle)
            if bundle == target and build == wanted:
                raise upgrade.UpgradeError("模拟交换后校验失败")
            return build

        with patch.object(upgrade, "inspect_bundle", side_effect=fail_after_swap):
            expect_failure(lambda: upgrade.apply_bundle(staged, target, wanted, old, database, backups, idle=ready), "模拟交换后")
        assert inspect(target) == old and upgrade.sha256(target / executable) == old_binary
        assert inspect(staged) == wanted

        receipt = upgrade.apply_bundle(staged, target, wanted, old, database, backups, idle=ready)
        assert upgrade.sha256(target / executable) == new_binary and inspect(target) == wanted
        assert [entry.name for entry in applications.iterdir()] == [upgrade.APP]
        with closing(sqlite3.connect(receipt / "catalog.sqlite")) as check:
            assert check.execute("SELECT uri FROM resources").fetchone() == ("keyport://api/fixture",)
        assert upgrade.sha256(database) == original_db

        rollback_dir = root / "rollback"
        rollback_dir.mkdir()
        restored, version = upgrade.stage_archive(receipt / f"KeyPort-build-{old}.zip", rollback_dir)
        assert version == old
        upgrade.apply_bundle(restored, target, old, wanted, database, backups, idle=ready)
        assert upgrade.sha256(target / executable) == old_binary and inspect(target) == old
        assert upgrade.sha256(database) == original_db and media.read_bytes() == b"keyport-generated-fixture"
        assert [entry.name for entry in applications.iterdir()] == [upgrade.APP]

        fresh = root / "fresh"
        fresh.mkdir()
        fresh_app, _ = upgrade.stage_archive(archive, fresh)
        first_target = fresh / "Applications" / upgrade.APP
        first_target.parent.mkdir()
        assert upgrade.apply_bundle(fresh_app, first_target, wanted, None, database, backups, idle=ready) is None
        assert inspect(first_target) == wanted

        return {"previousBuild": old, "candidateBuild": wanted, "historicalAppBundle": previous_app is not None,
                "freshInstall": True, "checksumMismatchRejected": True, "tamperedBundleRejected": True, "runningAppGuard": True,
                "restoredAfterFailedValidation": True, "inPlaceUpgradeAndRollback": True,
                "catalogSnapshotVerified": True, "liveDatabaseAndMediaUnchanged": True, "oneApplicationPath": True}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--previous-app", type=Path)
    parser.add_argument("--evidence", type=Path, required=True)
    args = parser.parse_args()
    evidence = json.dumps(run(args.archive.resolve(), args.previous_app), ensure_ascii=False, indent=2)
    args.evidence.write_text(evidence + "\n")
    print(evidence)
