"""隔离项目和客户端配置下的实际安装、幂等更新、冲突保护与卸载。"""
import json, os, pathlib, subprocess, tempfile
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
        def run(action,mcp=True,ok=True):
            args=[str(runtime),str(script),action,agent,"--project",str(root)]+(["--mcp"] if mcp else [])
            r=subprocess.run(args,cwd=root,env=env,capture_output=True)
            if (r.returncode==0)!=ok: raise RuntimeError((agent,action,r.stderr.decode()[:180]))
            if ok: assert json.loads(r.stdout)["sdk"] == "1.9.1"
        run("install"); first=md.read_bytes()
        run("install"); assert md.read_bytes()==first
        md.write_bytes(first+"\n用户注释\n".encode())
        run("remove",ok=False);assert md.exists()
        md.write_bytes(first)
        run("remove"); assert not md.exists()
        run("remove")
        print("PASS",agent,"真实 CLI、独立配置、幂等安装、保护手改和卸载")
