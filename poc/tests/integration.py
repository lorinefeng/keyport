"""隔离项目和客户端配置下的实际安装、幂等更新、冲突保护与卸载。"""
import hashlib, json, os, pathlib, shutil, subprocess, tempfile, tomllib
base=pathlib.Path(__file__).resolve().parents[2]
app=base/".build/KeyPort.app/Contents"
script=app/"Resources/AgentSupport/sync.mjs"
runtime=app/"MacOS/keyport-node"
with tempfile.TemporaryDirectory(prefix="keyport-integration-") as tmp:
    root=pathlib.Path(tmp)
    env={**os.environ,"CODEX_HOME":str(root/"codex"),"CLAUDE_CONFIG_DIR":str(root/"claude")}
    for key in ("CODEX_HOME","CLAUDE_CONFIG_DIR"): pathlib.Path(env[key]).mkdir()
    for agent,subdir in [("codex",".agents"),("claude",".claude")]:
        md=root/subdir/"skills/keyport/SKILL.md"
        if agent == "codex":
            config = pathlib.Path(env["CODEX_HOME"]) / "config.toml"
            initial = '# 保留注释\n[mcp_servers.side]\ncommand = "/usr/bin/true"\nargs = []\n'
            server_key, parse = "mcp_servers", tomllib.loads
        else:
            config = pathlib.Path(env["CLAUDE_CONFIG_DIR"]) / ".claude.json"
            initial = json.dumps({"mcpServers": {"side": {"type":"stdio","command":"/usr/bin/true","args":[]}},
                                  "projects": {"fixture": {"value": 1}}})
            server_key, parse = "mcpServers", json.loads
        config.write_text(initial)
        sibling = parse(initial)[server_key]["side"]
        def check_mcp(installed):
            servers = parse(config.read_text()).get(server_key,{})
            assert servers.get("side") == sibling
            assert ("keyport" in servers) == installed

        def run(action,mcp=True,ok=True):
            args=[str(runtime),str(script),action,agent,"--project",str(root)]+(["--mcp"] if mcp else [])
            r=subprocess.run(args,cwd=root,env=env,capture_output=True)
            if (r.returncode==0)!=ok: raise RuntimeError((agent,action,r.stderr.decode()[:180]))
            if ok: assert json.loads(r.stdout)["sdk"] == "1.9.1"
        run("install"); first=md.read_bytes()
        check_mcp(True)
        if shutil.which(agent):
            queried = subprocess.run([agent,"mcp","get","keyport"],cwd=root,env=env,capture_output=True)
            assert queried.returncode == 0
        run("install"); assert md.read_bytes()==first
        md.write_bytes(first+"\n用户注释\n".encode())
        run("remove",ok=False);assert md.exists()
        md.write_bytes(first)
        run("remove"); assert not md.exists()
        run("remove")
        check_mcp(False)
        if agent == "codex":
            config.write_text(initial + '\n[mcp_servers.keyport]\ncommand = "/usr/bin/false"\n')
        else:
            initial_config = parse(initial)
            initial_config[server_key]["keyport"] = {"type":"stdio","command":"/usr/bin/false","args":[]}
            config.write_text(json.dumps(initial_config))
        original = config.read_bytes()
        run("install",ok=False)
        assert original == config.read_bytes() and not md.exists()

        # Interrupted uninstall: restore an owned Skill before any new operation.
        config.write_text(initial)
        run("install")
        work = md.parent.parent / ".keyport-syncing"
        work.mkdir()
        md.parent.rename(work / "backup")
        journal = work / "transaction.json"
        journal.write_text(json.dumps({"previous": hashlib.sha256(first).hexdigest(),
                                       "next": None, "action": "remove", "mcp": False}))
        config.write_bytes(original)
        run("install",ok=False)
        assert md.read_bytes() == first and not work.exists() and config.read_bytes() == original

        # Interrupted install after MCP changed: roll back the owned MCP entry too.
        config.write_text(initial)
        run("remove",mcp=False)
        run("install")
        work.mkdir()
        journal.write_text(json.dumps({"previous": None, "next": hashlib.sha256(first).hexdigest(),
                                       "action": "install", "mcp": True}))
        run("install",mcp=False)
        check_mcp(False)
        assert md.read_bytes() == first and not work.exists()

        # A second sync must wait for the process that actually holds the lock.
        lock = pathlib.Path(tempfile.gettempdir()) / "keyport-agent-locks" / hashlib.sha256(
            str(md.parent.parent.resolve()).encode()).hexdigest() / ".keyport-agent.lock"
        adapter = app / "MacOS/keyport-config"
        with subprocess.Popen([adapter,"--hold-lock",lock],stdin=subprocess.PIPE,stdout=subprocess.PIPE) as guard:
            assert guard.stdout.readline() == b"ready\n"
            run("remove",ok=False)
            assert md.read_bytes() == first
            guard.stdin.close()
            assert guard.wait(timeout=5) == 0
        run("remove")
        assert not md.exists()
        print("PASS",agent,"中断回滚、配置恢复、并发互斥及退出后释放")
        print("PASS",agent,"真实 CLI、独立配置、幂等安装、保护手改和卸载")

with tempfile.TemporaryDirectory(prefix="keyport-desktop-sync-") as tmp:
    home = pathlib.Path(tmp)
    codex_home, claude_home = home / ".codex", home / ".claude"
    codex_home.mkdir()
    claude_home.mkdir()
    env = {key: os.environ[key] for key in ("PATH","TMPDIR") if key in os.environ}
    env.update(HOME=str(home),CODEX_HOME=str(codex_home),CLAUDE_CONFIG_DIR=str(claude_home),XDG_CONFIG_HOME=str(home/".config"))
    for agent, destination in [("codex",home/".agents"),("claude",claude_home)]:
        md = destination / "skills/keyport/SKILL.md"
        config_path, server_key, decode = (
            (codex_home/"config.toml","mcp_servers",tomllib.loads) if agent == "codex"
            else (claude_home/".claude.json","mcpServers",json.loads)
        )

        def sync(action, mcp=True):
            command = [runtime,script,action,agent] + (["--mcp"] if action != "detect" and mcp else [])
            return json.loads(subprocess.run(command,cwd=home,env=env,capture_output=True,text=True,check=True).stdout)

        initial = sync("detect")
        assert initial["detected"] and not initial["installed"]
        assert initial["skill"] == initial["mcp"] == "missing"
        assert sync("refresh")["skill"] == "missing" and not md.exists() and not config_path.exists()
        installed = pathlib.Path(sync("install")["target"])
        assert installed.resolve() == md.parent.resolve(), (agent, installed, md.parent)
        status = sync("detect")
        assert md.is_file() and status["installed"] and status["skill"] == "synced" and status["mcp"] == "configured"
        entry = decode(config_path.read_text())[server_key]["keyport"]
        assert pathlib.Path(entry["command"]).resolve() == (app/"MacOS/keyport-cli").resolve() and entry["args"] == ["mcp"]
        config = config_path.read_text()
        if agent == "codex":
            config_path.write_text(config + "\nenabled = false\n")
            assert sync("detect")["mcp"] == "disabled"
            original_disabled = config_path.read_bytes()
            assert sync("refresh")["mcp"] == "disabled"
            assert config_path.read_bytes() == original_disabled
            config_path.write_text(config)
        first = md.read_bytes()
        prior = first + b"\nPrevious version\n"
        md.write_bytes(prior)
        (md.parent / ".keyport-owned").write_text(hashlib.sha256(prior).hexdigest() + "\n")
        assert sync("detect")["skill"] == "outdated"
        assert sync("refresh")["skill"] == "synced"
        assert md.read_bytes() == first and config_path.read_text() == config
        alternate = first.replace(str(app/"MacOS/keyport-cli").encode(), b"/other/KeyPort.app/Contents/MacOS/keyport-cli")
        md.write_bytes(alternate)
        (md.parent / ".keyport-owned").write_text(hashlib.sha256(alternate).hexdigest() + "\n")
        assert sync("refresh")["skill"] == "outdated" and md.read_bytes() == alternate
        md.write_bytes(first + b"\nuser changes\n")
        (md.parent / ".keyport-owned").write_text(hashlib.sha256(first).hexdigest() + "\n")
        assert sync("refresh")["skill"] == "conflict" and md.read_bytes() == first + b"\nuser changes\n"
        md.write_bytes(first)
        sync("remove")
        assert not md.exists() and not sync("detect")["installed"]
        assert "keyport" not in decode(config_path.read_text()).get(server_key,{})
        sync("install")
        foreign = config_path.read_text().replace(entry["command"],"/usr/bin/false")
        config_path.write_text(foreign)
        assert sync("detect")["mcp"] == "conflict"
        md.write_bytes(prior)
        (md.parent / ".keyport-owned").write_text(hashlib.sha256(prior).hexdigest() + "\n")
        assert sync("install", mcp=False)["mcp"] == "conflict"
        assert md.read_bytes() == first and config_path.read_text() == foreign
        assert sync("remove")["mcp"] == "conflict"
        assert not md.exists() and config_path.read_text() == foreign
        assert sync("refresh")["skill"] == "missing" and config_path.read_text() == foreign
        print("PASS",agent,"桌面全局安装、Skill 和 MCP 状态、更新和保留用户同名配置的卸载")

with tempfile.TemporaryDirectory(prefix="keyport-extra-agents-") as tmp:
    home = pathlib.Path(tmp)
    env = {key: os.environ[key] for key in ("PATH","TMPDIR") if key in os.environ}
    env.update(HOME=str(home), XDG_CONFIG_HOME=str(home/".config"), DSH_HOME=str(home/"harness"),
               XDG_DATA_HOME=str(home/"data"), XDG_CACHE_HOME=str(home/"cache"), XDG_STATE_HOME=str(home/"state"),
               OPENCODE_DISABLE_AUTOUPDATE="true", OPENCODE_DISABLE_DEFAULT_PLUGINS="true",
               OPENCODE_DISABLE_MODELS_FETCH="true")
    for agent, bundle, directory in (
        ("opencode","OpenCode.app",home/".config/opencode"),
        ("deepseek","DeepSeek Harness.app",home/"harness"),
        ("workbuddy","WorkBuddy.app",home/".workbuddy"),
    ):
        contents = home/"Applications"/bundle/"Contents"
        contents.mkdir(parents=True)
        (contents/"Info.plist").write_text("<plist><dict/></plist>")
        md = directory/"skills/keyport/SKILL.md"

        def sync_extra(action):
            return json.loads(subprocess.run([runtime,script,action,agent,"--mcp"], cwd=home, env=env,
                                             capture_output=True,text=True,check=True,timeout=20).stdout)

        first = sync_extra("refresh")
        assert first["detected"] and first["skill"] == "missing" and not md.exists()
        directory.mkdir(parents=True)
        config = None
        if agent == "opencode":
            config = directory/"opencode.jsonc"
            config.write_text('{\n  // 保留注释\n  "mcp": {"side":{"type":"local","command":["/usr/bin/true"],"enabled":false}},\n}\n')
        if agent == "workbuddy":
            config = directory/"mcp.json"
            config.write_text('{"mcpServers":{"side":{"type":"stdio","command":"/usr/bin/true"}}}\n')
        assert sync_extra("install")["mcp"] == ("configured" if config else "manual")
        initial = md.read_bytes()
        prior = initial + "\n旧版本\n".encode()
        md.write_bytes(prior)
        (md.parent/".keyport-owned").write_text(hashlib.sha256(prior).hexdigest() + "\n")
        assert sync_extra("detect")["skill"] == "outdated"
        previous_config = config.read_bytes() if config else None
        assert sync_extra("refresh")["skill"] == "synced" and md.read_bytes() == initial
        if config:
            assert config.read_bytes() == previous_config
            assert "side" in config.read_text() and "keyport" in config.read_text()
        if agent == "opencode":
            assert "// 保留注释" in config.read_text()
            if cli := shutil.which("opencode"):
                skills = subprocess.run([cli,"--pure","debug","skill"], cwd=home, env=env,
                                        capture_output=True,text=True,check=True,timeout=25)
                assert any(item.get("name") == "keyport" for item in json.loads(skills.stdout))
                servers = subprocess.run([cli,"--pure","mcp","list"], cwd=home, env=env,
                                         capture_output=True,text=True,check=True,timeout=25)
                assert any("keyport" in line and "connected" in line for line in servers.stdout.splitlines())
        sync_extra("remove")
        assert not md.exists()
        if config:
            assert "side" in config.read_text() and "keyport" not in config.read_text()
            sync_extra("install")
            config.write_text(config.read_text().replace(str(app/"MacOS/keyport-cli"), "/usr/bin/false"))
            foreign = config.read_bytes()
            assert sync_extra("detect")["mcp"] == "conflict"
            sync_extra("remove")
            assert config.read_bytes() == foreign and not md.exists()
        print("PASS",agent,"桌面检测、用户级 Skill 同步更新及保留同名配置的卸载")
