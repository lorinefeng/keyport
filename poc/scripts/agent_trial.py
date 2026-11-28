"""在临时项目运行真实客户端，只保存证据白名单字段。"""
import argparse, datetime, hashlib, json, pathlib, tomllib, re, subprocess, tempfile, time
from collections import Counter

p = argparse.ArgumentParser()
p.add_argument("agent",choices=["codex","claude"])
p.add_argument("channel",choices=["skill","mcp"])
p.add_argument("--app",type=pathlib.Path,default=pathlib.Path.home()/"Applications/KeyPort.app")
p.add_argument("--image",action="store_true")
p.add_argument("--approve-demo-tools",action="store_true")
p.add_argument("--trusted-repo",type=pathlib.Path)
p.add_argument("--evidence",type=pathlib.Path,required=True)
a = p.parse_args()
cli = a.app/"Contents/MacOS/keyport-cli"
runtime = cli.with_name("keyport-node")
integration = a.app/"Contents/Resources/AgentSupport/sync.mjs"
prompt = "请用 keyport://api/studio-demo 查出工作室名称、帧数和本次回执。"
if a.image:
    prompt="用 keyport://api/quickchart 为公开文本 keyport://api/studio-demo 生成二维码图片，返回文件名和完整 SHA-256。"
with tempfile.TemporaryDirectory(prefix="keyport-trial-") as tmp:
    project=pathlib.Path(tmp).resolve()
    subprocess.run(["git","init","-q",tmp],check=True)
    if a.channel == "skill":
        command = [str(runtime),str(integration)] if runtime.is_file() else ["/usr/bin/python3",str(integration.parents[1]/"integrate.py")]
        subprocess.run(command+["install",a.agent,"--project",tmp],stdout=subprocess.DEVNULL,check=True)
    if a.agent == "codex":
        cmd=["codex","exec","--ephemeral","-C",str(project),"-s","read-only","--json","--ignore-user-config","-c",'projects.'+json.dumps(str(project))+'.trust_level="trusted"']
        if a.trusted_repo:
            if a.channel != "mcp": raise ValueError("已有项目只做 MCP 验证")
            project = a.trusted_repo.resolve()
            config = tomllib.loads((pathlib.Path.home()/".codex/config.toml").read_text())
            if config.get("projects",{}).get(str(project),{}).get("trust_level")!="trusted":
                raise ValueError("此项目尚未受信任")
            cmd=["codex","exec","--ephemeral","--trust","-C",str(project),"-s","read-only","--json"]
            for name in config.get("mcp_servers",{}):
                if re.fullmatch("[A-Za-z0-9_-]+",name):
                    cmd+=["-c","mcp_servers."+name+".enabled=false"]
        if a.channel == "mcp":
            cmd+=["-c","mcp_servers.keyport.tool_timeout_sec=12","-c","mcp_servers.keyport.command="+json.dumps(str(cli)),"-c",'mcp_servers.keyport.args=["mcp"]']
        if a.approve_demo_tools:
            # 仅本次无交互试验的专用工具集。真实资源仍需 Gateway 独立审批。
            cmd+=["-c",'mcp_servers.keyport.enabled_tools=["keyport_describe","keyport_invoke"]']
            for tool in ["keyport_describe","keyport_invoke"]:
                cmd+=["-c",'mcp_servers.keyport.tools.'+tool+'.approval_mode="approve"']
        cmd.append(prompt)
    else:
        config={"mcpServers":{"keyport":{"command":str(cli),"args":["mcp"]}} if a.channel=="mcp" else {}}
        cmd=["claude","-p","--no-session-persistence","--strict-mcp-config","--mcp-config",json.dumps(config),"--output-format","stream-json","--verbose","--allowedTools","Skill","Bash("+str(cli)+" *)","mcp__keyport__keyport_describe","mcp__keyport__keyport_invoke","--",prompt]
    started=time.time()
    ev={"client":a.agent,"channel":a.channel,"version":subprocess.check_output([a.agent,"--version"],text=True).strip(),"start":datetime.datetime.now().astimezone().isoformat(timespec="seconds"),"prompt":prompt,"existingTrustedProject":bool(a.trusted_repo),"perRunDemoToolsApproved":a.approve_demo_tools}
    try:
        run=subprocess.run(cmd,cwd=project,stdin=subprocess.DEVNULL,capture_output=True,timeout=170)
        output=run.stdout.decode(errors="replace")
        ev["exit"]=run.returncode
        actual=[]
        types=Counter()
        tools=set()
        saw_mcp=False
        saw_cli=False
        saw_skill=False
        observed_receipts=set()
        image_hashes=set()
        def observe(node):
            global saw_mcp,saw_cli,saw_skill
            if isinstance(node,list):
                for child in node: observe(child)
            elif isinstance(node,dict):
                kind=node.get("type")
                if kind in ("tool_use","mcp_tool_call","command_execution","function_call","mcpToolCall","commandExecution"):
                    name=str(node.get("name") or node.get("tool") or "")
                    if name in ("Bash","Skill","Read","keyport_invoke","keyport_describe") or re.fullmatch(r"mcp__keyport__keyport_[a-z]+",name): tools.add(name)
                    saw_mcp |= name in ("mcp__keyport__keyport_invoke","keyport_invoke")
                    command=str(node.get("command",""))+" "+str(node.get("input",{}))
                    saw_cli |= "keyport-cli" in command and "invoke" in command
                    saw_skill |= ("SKILL.md" in command and "keyport" in command) or (name=="Skill" and "keyport" in command)
                if kind in ("tool_result","mcp_tool_call","command_execution","mcpToolCall","commandExecution"):
                    payload=str(node.get("content") or node.get("result") or node.get("aggregated_output") or node.get("aggregatedOutput") or "")
                    if "sha256" in payload and "qr-" in payload:
                        image_hashes.update(re.findall(r"[0-9a-f]{64}",payload))
                    if "receipt" in payload and "青禾" in payload:
                        observed_receipts.update(re.findall(r"[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}",payload.lower()))
                for value in node.values(): observe(value)
        for line in output.splitlines():
            try: event=json.loads(line)
            except ValueError: continue
            observe(event)
            types[str(event.get("type","unknown"))[:60]]+=1
            if a.agent=="codex" and event.get("type")=="item.completed":
                item=event.get("item",{})
                if item.get("type") in ("mcp_tool_call","command_execution"):
                    ev.setdefault("attempts",[]).append({"type":item.get("type"),"tool":item.get("tool"),"status":item.get("status"),"exit":item.get("exit_code"),"errorKind":str(item.get("error") or "")[:250] if item.get("server")=="keyport" else None})
            if event.get("type")=="result": actual.append(str(event.get("result","")))
            item=event.get("item",{})
            if item.get("type")=="agent_message": actual.append(str(item.get("text","")))
        answer=" ".join(actual)
        receipts=re.findall(r"\b[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}\b",answer.lower())
        ev.update({"returnedStudio":"青禾" in answer,"returned24":bool(re.search(r"\b24\b",answer)) or "24" in answer,"receipt":receipts[-1] if receipts else None,"observedSkill":saw_skill,"observedCLIInvoke":saw_cli,"observedMCPInvoke":saw_mcp,"toolNames":sorted(tools),"receiptMatchedToolOutput":bool(set(receipts)&observed_receipts),"events":dict(types)})
        text=(output+" "+run.stderr.decode(errors="replace")).lower()
        ev["diagnostics"]=[tag for tag in ["not logged in","invalid api key","authentication failed","rate limit","usage limit","sandbox","operation not permitted","untrusted","permission denied","connection refused","reconnecting","failed to connect","not found","timed out"] if tag in text]
        ev["passed"]=bool(run.returncode==0 and ev["returnedStudio"] and ev["returned24"] and receipts and set(receipts)&observed_receipts and (saw_mcp if a.channel=="mcp" else saw_cli))
        if a.image:
            hashes=set(re.findall(r"[0-9a-f]{64}",answer.lower())) & image_hashes
            ev["passed"]=False
            for sha in hashes:
                file=pathlib.Path.home()/"Library/Application Support/KeyPort-PoC"/("qr-"+sha[:16]+".png")
                if file.is_file() and hashlib.sha256(file.read_bytes()).hexdigest()==sha:
                    a.evidence.parent.mkdir(parents=True,exist_ok=True)
                    (a.evidence.parent/"quickchart.png").write_bytes(file.read_bytes())
                    ev["artifact"]="quickchart.png"
                    ev["sha256"]=sha
                    ev["passed"]=bool(run.returncode==0 and (saw_mcp if a.channel=="mcp" else saw_cli))
            for k in ("returnedStudio","returned24","receipt","receiptMatchedToolOutput"):ev.pop(k,None)
    except subprocess.TimeoutExpired:
        ev.update({"passed":False,"timeoutSeconds":170})
    ev["elapsedSeconds"]=round(time.time()-started,2)
    a.evidence.parent.mkdir(exist_ok=True,parents=True)
    a.evidence.write_text(json.dumps(ev,ensure_ascii=False,indent=2)+"\n")
    print(json.dumps(ev,ensure_ascii=False))
