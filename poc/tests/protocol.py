"""从普通终端独立启动 CLI 与 stdio MCP，核实协议和回执。"""
import json, pathlib, subprocess, sys, time
cli = pathlib.Path(sys.argv[1]).resolve()
uri = "keyport://api/studio-demo"
p = subprocess.Popen([str(cli),"mcp"],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
def send(message):
    p.stdin.write(json.dumps(message)+"\n")
    p.stdin.flush()
def call(i,method,params):
    send({"jsonrpc":"2.0","id":i,"method":method,"params":params})
    row = json.loads(p.stdout.readline())
    assert row["id"] == i and "result" in row
    return row["result"]
try:
    assert call(1,"initialize",{"protocolVersion":"2025-11-25"})["protocolVersion"] == "2025-11-25"
    send({"jsonrpc":"2.0","method":"notifications/initialized"})
    names={t["name"] for t in call(2,"tools/list",{})["tools"]}
    assert names == {"keyport_list","keyport_describe","keyport_invoke","keyport_result","keyport_calls","keyport_call_status","keyport_call_refresh","keyport_doctor"} | {
        f"keyport_resource_{verb}" for verb in ("spec","capabilities","validate","submit","revise","status","cancel")
    }
    out = call(3,"tools/call",{"name":"keyport_invoke","arguments":{"uri":uri,"operation":"inspect","input":{}}})
    result = json.loads(out["content"][0]["text"])
    assert result["studio"] == "青禾" and result["frames"] == 24 and len(result["receipt"]) == 36
    times=[]
    for _ in range(7):
        start=time.monotonic_ns()
        data=json.loads(subprocess.check_output([str(cli),"invoke",uri,"inspect"]))
        assert data["receipt"] != result["receipt"]
        times.append(round((time.monotonic_ns()-start)/1e6,2))
    print(json.dumps({"stdioMCP":"通过","tools":sorted(names),"fixtureReceipt":result["receipt"],"warmGatewayColdCLIMilliseconds":times}, ensure_ascii=False,indent=2))
finally:
    p.stdin.close()
    p.wait(timeout=5)
