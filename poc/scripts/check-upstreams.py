"""核对固定上游输入、派生文件与发布依赖。网络获取的文件只作为数据核验。"""

import argparse
import base64
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path, PurePosixPath
import re
import subprocess
import sys
import tempfile
import urllib.request


ROOT = Path(__file__).resolve().parents[2]
MAX_SOURCE = 2 * 1024 * 1024


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def fetch(location, path, check, offline):
    if path.is_file():
        data = path.read_bytes()
        if len(data) <= MAX_SOURCE and check(data):
            return data
    require(not offline, f"本机缓存缺失或校验失败：{path.name}")
    try:
        with urllib.request.urlopen(location, timeout=20) as remote:
            data = remote.read(MAX_SOURCE + 1)
    except OSError as error:
        raise SystemExit(f"无法获取锁定来源 {location}：{error}") from error
    require(len(data) <= MAX_SOURCE and check(data), f"上游文件的大小或 SHA 不匹配：{location}")
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as temporary:
        temporary.write(data)
    Path(temporary.name).replace(path)
    return data


def github_source(source, cache, offline):
    repo = re.fullmatch(r"https://github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)", source["repository"])
    commit = source["commit"]
    require(repo and re.fullmatch(r"[a-f0-9]{40}", commit), "来源需使用 GitHub 仓库和完整提交")
    inputs = source["files"] | source.get("licenseFiles", {})

    def load(entry):
        name, sha = entry
        relative = PurePosixPath(name)
        require(not relative.is_absolute() and relative.parts and ".." not in relative.parts
                and re.fullmatch(r"[A-Za-z0-9_.@/+.-]+",name) and re.fullmatch(r"[a-f0-9]{64}",sha),
                f"来源锁包含无效路径或 SHA：{name}")
        url = f"https://raw.githubusercontent.com/{repo[1]}/{commit}/{name}"
        fetch(url, cache / relative, lambda data: hashlib.sha256(data).hexdigest() == sha, offline)

    with ThreadPoolExecutor(max_workers=6) as workers:
        list(workers.map(load, inputs.items()))
    return len(inputs)


def verify_onecli(source, cache, offline):
    count = github_source(source,cache,offline)
    evidence = (cache / "LICENSE-ENTERPRISE").read_text()
    paths = set(re.findall(r"^ {4}((?:apps|packages)/[^\s]+/)$", evidence, flags=re.MULTILINE))
    require(paths and paths == set(source["exclude"]), "OneCLI 企业许可目录发生变化，请审阅范围")
    require(not any(name.startswith(prefix) for name in source["files"] for prefix in paths),
            "OneCLI 导入范围含企业许可目录")
    for name in ("LICENSE","NOTICE"):
        require((ROOT/"integrations/onecli"/name).read_bytes() == (cache/name).read_bytes(),
                f"OneCLI {name} 与固定来源不一致")
    subprocess.run([sys.executable, ROOT/"integrations/onecli/extract.py", cache, "--check"], check=True)
    return {"commit":source["commit"],"files":count,"derivedFilesVerified":True,"enterprisePathsExcluded":len(paths)}


def verify_cc(source, cache, offline):
    count = github_source(source,cache,offline)
    vendor = ROOT/"integrations/registry/cc-switch"
    for name in source["files"]:
        path = PurePosixPath(name)
        if name == "LICENSE" or name.startswith("src/config/"):
            local = vendor / path.name
        elif name.startswith("src/icons/extracted/"):
            local = vendor / "icons" / path.name
        else:
            require(name in ("src-tauri/src/mcp/codex.rs", "src-tauri/src/mcp/claude.rs"),
                    f"未登记的 CC Switch 输入：{name}")
            continue
        require(local.read_bytes() == (cache/path).read_bytes(), f"随库 CC Switch 文件与固定来源不同：{name}")
    subprocess.run(["node",ROOT/"integrations/registry/generate.mjs","--check"],check=True,stdout=sys.stderr)
    return {"commit":source["commit"],"files":count,"catalogVerified":True}


def verify_skills(source, cache, offline):
    package = json.loads((ROOT/"integrations/agent/package-lock.json").read_bytes())["packages"]["node_modules/skills"]
    name, version = source["npm"].split("@")
    str_version = re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+",version)
    require(name == "skills" and str_version, "Skills 的 npm 来源锁无效")
    artifact = f"https://registry.npmjs.org/{name}/-/{name}-{version}.tgz"
    require(package["resolved"] == artifact and package["version"] == version and package["license"] == source["license"]
            and package["integrity"] == source["integrity"], "Skills 的 npm 锁与来源锁不一致")

    def same_metadata(data):
        try:
            record = json.loads(data)
            dist = record.get("dist",{})
            repo = record.get("repository",{}).get("url","").removeprefix("git+").removesuffix(".git")
            return (record["version"] == version and record["gitHead"] == source["commit"] and repo == source["repository"]
                    and record["license"] == source["license"] and dist["tarball"] == artifact
                    and dist["integrity"] == source["integrity"])
        except (KeyError,ValueError,AttributeError):
            return False

    fetch(f"https://registry.npmjs.org/{name}/{version}",cache/"npm.json",same_metadata,offline)
    def integrity(data):
        return "sha512-" + base64.b64encode(hashlib.sha512(data).digest()).decode() == source["integrity"]
    fetch(artifact,cache/f"{name}-{version}.tgz",integrity,offline)
    return {"commit":source["commit"],"npm":source["npm"],"registryAndTarballVerified":True}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--offline",action="store_true",help="仅使用已验证的本机缓存")
    parser.add_argument("--cache",type=Path,default=ROOT/".build/upstreams-locked")
    args = parser.parse_args()
    lock = json.loads((ROOT/"upstreams.lock.json").read_bytes())
    require(lock["format"] == 1,"来源锁格式无效")
    result = {}
    for name, verifier in [("onecli",verify_onecli),("cc-switch",verify_cc),("skills",verify_skills)]:
        source = lock["sources"][name]
        require(re.fullmatch(r"[a-f0-9]{40}",source["commit"]),f"无效的提交锁：{name}")
        result[name] = verifier(source,args.cache/name/source["commit"],args.offline)
    print(json.dumps(result,ensure_ascii=False,indent=2))


if __name__ == "__main__":
    main()
