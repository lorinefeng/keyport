"""生成安装候选包的 CycloneDX 运行时组件清单。"""
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tomllib
from urllib.parse import quote


root = Path(__file__).resolve().parents[2]
bundle = Path(sys.argv[1]) / "Contents"
version = plistlib.loads((bundle / "Info.plist").read_bytes())["CFBundleShortVersionString"]
components = {}


def add(ecosystem, name, version, license_id=None):
    reference = f"pkg:{ecosystem}/{quote(name, safe='/')}@{version}"
    item = {"type": "library", "bom-ref": reference, "name": name, "version": version, "purl": reference}
    if license_id:
        item["licenses"] = [{"license": {"id": license_id}}]
    components[reference] = item


lock = json.loads((bundle / "Resources/AgentSupport/package-lock.json").read_text())
for path, package in lock["packages"].items():
    if path.startswith("node_modules/") and (bundle / "Resources/AgentSupport" / path).is_dir():
        add("npm", path.rsplit("node_modules/", 1)[1], package["version"], package.get("license"))

for name in ("mcp", "onecli"):
    lock = tomllib.loads((root / "integrations" / name / "Cargo.lock").read_text())
    for package in lock["package"]:
        if package.get("source", "").startswith("registry+"):
            add("cargo", package["name"], package["version"])

node = subprocess.check_output([bundle / "MacOS/keyport-node", "--version"], text=True).strip()
add("generic", "node", node.removeprefix("v"), "MIT")
add("generic", "lucide-static", "1.83.0", "ISC")
add("github", "google/fonts/ofl/instrumentserif", "a313704ad294d2cf73bba5b12a3ce91464d1e520", "OFL-1.1")
add("github", "google/fonts/ofl/doto", "638909beadb2b3ed442b5c248750684d1ef91263", "OFL-1.1")
add("github", "EmergeTools/Pow", "1b4b1dda28c50b95f0872927ee2226fe8b58950e", "MIT")
sparkle_info = bundle / "Frameworks/Sparkle.framework/Resources/Info.plist"
if sparkle_info.is_file():
    sparkle = plistlib.loads(sparkle_info.read_bytes())
    add("github", "sparkle-project/Sparkle", sparkle["CFBundleShortVersionString"], "MIT")
origins = json.loads((root / "upstreams.lock.json").read_text())["sources"]
for project in ("onecli", "cc-switch"):
    source = origins[project]
    add("github", source["repository"].removeprefix("https://github.com/"), source["commit"], source["license"])

print(json.dumps({
    "bomFormat": "CycloneDX", "specVersion": "1.5", "version": 1,
    "metadata": {"component": {"type": "application", "name": "KeyPort", "version": version}},
    "components": [components[key] for key in sorted(components)],
}, ensure_ascii=False, indent=2))
