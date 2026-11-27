"""管理 KeyPort 自己的 Skill 与可选 MCP 项，冲突时保留原件。"""
import argparse
import fcntl
import hashlib
import json
import os
import pathlib
import shutil
import subprocess
import tempfile

def atomic(path, content):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as tmp:
        tmp.write(content)
        tmp.flush()
        os.fsync(tmp.fileno())
    os.replace(tmp.name, path)

def cli_run(cmd):
    return subprocess.run(cmd, capture_output=True, timeout=30)

def manage_mcp(agent,action,client,exe):
    if not client:
        raise ValueError("全局 MCP 管理需要已安装 CLI")
    # get 的输出只在进程内核对命令归属，避免暴露第三方配置。
    get = [client,"mcp","get","keyport"] + (["--json"] if agent == "codex" else [])
    status = cli_run(get)
    if status.returncode == 0:
        value = status.stdout.decode()
        if agent == "codex":
            spec = json.loads(value)["transport"]
            same = spec.get("command") == str(exe) and spec.get("args") == ["mcp"] and spec.get("type") == "stdio"
        else:
            lines = [line.strip() for line in value.splitlines()]
            same = "Command: " + str(exe) in lines and "Args: mcp" in lines and any("User config" in s for s in lines)
        if not same:
            raise ValueError("同名 MCP 配置非 KeyPort 托管")
        if action == "remove":
            args = [client,"mcp","remove","keyport"] + (["--scope","user"] if agent == "claude" else [])
            if cli_run(args).returncode:
                raise ValueError("客户端未完成 MCP 卸载")
    else:
        reason=(status.stdout+status.stderr).decode(errors="replace").lower()
        if not (("no mcp server" in reason or "not found" in reason) and "keyport" in reason):
            raise ValueError("无法确认现有 MCP 配置")
        if action != "install":
            return
        args = [client,"mcp","add"] + (["--scope","user"] if agent == "claude" else []) + ["keyport","--",str(exe),"mcp"]
        if cli_run(args).returncode:
            raise ValueError("客户端未完成 MCP 配置")

def manage(agent, action, mcp, project):
    resources = pathlib.Path(__file__).resolve().parent
    exe = resources.parent / "MacOS" / "keyport-cli"
    home = pathlib.Path.home()
    client = shutil.which(agent) or next((str(p / agent) for p in [pathlib.Path("/opt/homebrew/bin"), pathlib.Path("/usr/local/bin"), home/".local/bin"] if (p / agent).is_file()), None)
    root = pathlib.Path(os.getenv("CODEX_HOME", home/".codex") if agent == "codex" else os.getenv("CLAUDE_CONFIG_DIR", home/".claude"))
    installed = bool(client or root.is_dir())
    skills = (project / (".agents" if agent == "codex" else ".claude") / "skills" if project else
              home / ".agents/skills" if agent == "codex" else root / "skills")
    dest = skills / "keyport"
    if action == "detect":
        return {"agent":agent,"detected":installed,"target":str(dest),"synced":(dest/".keyport-owned").is_file()}
    if not installed and not project:
        raise ValueError("未检测到客户端")
    skills.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (skills/".keyport-sync.lock").open("a+") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if dest.is_symlink():
            raise ValueError("目标为用户链接")
        marker, md = dest/".keyport-owned", dest/"SKILL.md"
        owned = False
        if dest.exists():
            if not dest.is_dir() or marker.is_symlink() or md.is_symlink() or not marker.is_file() or not md.is_file():
                raise ValueError("同名 Skill 未托管")
            owned = marker.read_text().strip() == hashlib.sha256(md.read_bytes()).hexdigest()
            if not owned:
                raise ValueError("发现手动修改，保留原件")
        if action == "install":
            content = (resources/"SKILL.md").read_text().replace("__KEYPORT_CLI__",str(exe)).encode()
            dest.mkdir(mode=0o700, exist_ok=True)
            atomic(md, content)
            atomic(marker, hashlib.sha256(content).hexdigest().encode())
        elif owned:
            md.unlink()
            marker.unlink()
            if not any(dest.iterdir()):
                dest.rmdir()
        if mcp:
            manage_mcp(agent,action,client,exe)
    return {"agent":agent,"action":action,"target":str(dest)}

if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("action",choices=["detect","install","remove"])
    p.add_argument("agent",choices=["codex","claude"])
    p.add_argument("--mcp",action="store_true")
    p.add_argument("--project",type=pathlib.Path)
    a = p.parse_args()
    try:
        print(json.dumps(manage(a.agent,a.action,a.mcp,a.project), ensure_ascii=False))
    except Exception as e:
        raise SystemExit(str(e) if isinstance(e,ValueError) else "同步失败，请检查客户端与文件权限")
