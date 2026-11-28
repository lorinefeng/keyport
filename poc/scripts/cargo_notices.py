"""打包静态链接 Rust 组件的许可证。"""
import json
from pathlib import Path
import shutil
import subprocess
import sys


root = Path(__file__).resolve().parents[2]
output = Path(sys.argv[1])
for project in ("onecli", "mcp"):
    manifest = root / "integrations" / project / "Cargo.toml"
    metadata = json.loads(subprocess.check_output(
        ["cargo", "metadata", "--locked", "--format-version", "1", "--manifest-path", manifest],
        text=True,
    ))
    for package in metadata["packages"]:
        if not (package["source"] or "").startswith("registry+"):
            continue
        source = Path(package["manifest_path"]).parent
        notices = sorted(path for path in source.iterdir()
                         if path.is_file() and path.name.upper().startswith(("LICENSE", "LICENCE", "COPYING", "NOTICE")))
        destination = output / (package["name"] + "-" + package["version"])
        destination.mkdir(parents=True, exist_ok=True)
        for notice in notices:
            shutil.copyfile(notice, destination / notice.name)
        (destination / "SOURCE.txt").write_text(f"{package['name']} {package['version']}\n{package['license']}\nhttps://crates.io/crates/{package['name']}\n")
