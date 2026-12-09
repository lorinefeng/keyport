"""通过后台辅助功能验证原生项目文件夹、图库和用量界面。"""
import json
import os
import plistlib
import re
import struct
import subprocess
import sys
import time
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Thread
from uuid import uuid4

root = Path(__file__).resolve().parents[2]
sys.path.insert(0,str(root / "poc/tests"))
import structure_trial as trial

appearance = "dark" if "--dark" in sys.argv else "light"
out = root / (".build/v061-ui-dark" if appearance == "dark" else ".build/v061-ui")
out.mkdir(exist_ok=True)
trial.WORK.mkdir(exist_ok=True,parents=True)

def png(variant):
    def chunk(kind,data):
        return struct.pack(">I",len(data)) + kind + data + struct.pack(">I",zlib.crc32(kind+data))
    palettes = ((34, 86, 157), (145, 64, 42), (40, 111, 83), (82, 61, 135))
    red, green, blue = palettes[variant % len(palettes)]
    def pixel(x, y):
        distance = ((x - 138 - variant * 8) ** 2 + (y - 70) ** 2) ** 0.5
        if 29 < distance < 46:
            return bytes((214, 199 - variant * 9, 170 + variant * 16, 255))
        return bytes((red + x // 4, green + y // 3, blue + x // 6, 255))
    pixels = b"".join(b"\0" + b"".join(pixel(x,y) for x in range(240)) for y in range(160))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR",struct.pack(">IIBBBBB",240,160,8,6,0,0,0)) +
            chunk(b"IDAT",zlib.compress(pixels)) + chunk(b"IEND",b""))

class API(BaseHTTPRequestHandler):
    calls = 0
    def log_message(self,*args): pass
    def do_GET(self):
        data = png(API.calls)
        API.calls += 1
        self.send_response(200)
        self.send_header("Content-Type","image/png")
        self.send_header("Content-Length",str(len(data)))
        self.end_headers()
        self.wfile.write(data)

def desktop(*args):
    p = subprocess.run(["agent-desktop",*map(str,args)],capture_output=True,text=True,timeout=12)
    return json.loads(p.stdout)

def nodes(node):
    yield node
    for child in node.get("children",[]): yield from nodes(child)

def await_ui(test,timeout=14):
    deadline = time.monotonic()+timeout
    response = {}
    while time.monotonic()<deadline:
        response = desktop("snapshot","--app",bundle_id,"--compact")
        if response.get("ok"):
            data=response["data"]
            matches=[row for row in nodes(data["tree"]) if test(row)]
            if matches: return data,matches[0]
        time.sleep(.25)
    (out/"last-snapshot.json").write_text(json.dumps(response,ensure_ascii=False,indent=2))
    raise RuntimeError(f"界面元素未出现 {response.get('error')}")

def press(*names):
    for _ in range(5):
        _, node=await_ui(lambda row:row.get("name") in names and row.get("role")=="button" and row.get("ref_id"))
        result=desktop("click",node["ref_id"])
        if result["ok"]: return
        if result.get("error",{}).get("disposition",{}).get("retry")!="safe":
            raise RuntimeError(result)
    raise RuntimeError(names)

def capture(state, name):
    path = out / name
    path.unlink(missing_ok=True)
    result = desktop("screenshot", "--window-id", state["window"]["id"], path)
    assert result["ok"] and path.is_file(), result

with TemporaryDirectory(prefix="keyport-project-ui-",dir=out) as path, ThreadingHTTPServer(("127.0.0.1",0),API) as http:
    directory=Path(path).resolve()
    Thread(target=http.serve_forever,daemon=True).start()
    print("编译原生界面隔离试验",flush=True)
    mac,label=trial.build()
    app,bundle_id,service=trial.bundle(directory,mac,label,trial.free_port())
    info_path=app/"Contents/Info.plist"
    info=plistlib.loads(info_path.read_bytes())
    info.update(CFBundleShortVersionString="0.6.1",CFBundleVersion="44",LSUIElement=True)
    info_path.write_bytes(plistlib.dumps(info))
    trial.run("codesign","--force","--sign","-","--options","runtime",app)
    cli=app/"Contents/MacOS/keyport-cli"
    domain=f"gui/{os.getuid()}"
    try:
        trial.run(trial.REGISTER,"-f",app)
        trial.run("launchctl","bootstrap",domain,service)
        launch=desktop("launch",bundle_id,"--arg=-KeyPortLanguage","--arg=zh-Hans","--arg=-desktopAppearance",f"--arg={appearance}")
        assert launch["ok"],launch
        await_ui(lambda node:node.get("name")=="资源" and node.get("role")=="button")
        manifest={"version":1,"name":"项目出图测试","baseURL":f"http://127.0.0.1:{http.server_port}/v1",
            "docsURL":"https://example.org/api","authentication":{"type":"none"},"operations":[{"name":"makeCover",
            "method":"GET","path":"/cover","inputSchema":trial.object_schema({}),"requestEncoding":"none",
            "responseFormat":"file","mediaType":"image/png","metering":{"unit":"request","unitPrice":"0.04","currency":"USD"}}]}
        request=json.loads(trial.run(cli,"resource","submit","-","--request-id",str(uuid4()),input=json.dumps(manifest)))
        queue=trial.admin(app,"provisionQueue")["draft"]
        resource=trial.admin(app,"provisionApprove",ticket=request["ticket"],revision=queue["hash"],operations=["makeCover"])["uri"]
        press("生成状态与资产")
        saved={}
        preview_names={}
        for name in ("礼盒主视觉","产品细节"):
            project=directory/name
            project.mkdir()
            ask=json.loads(trial.run(cli,"project","create",name,project))
            press("刷新调用记录")
            await_ui(lambda row:row.get("name")==f"创建项目 {name}",timeout=22)
            press("创建")
            ready=json.loads(trial.run(cli,"project","status",ask["id"]))
            assert ready["state"]=="ready",ready
            proj=ready["projectID"]
            bind=json.loads(trial.run(cli,"project","bind",proj,resource))
            press("刷新调用记录")
            await_ui(lambda row:row.get("name")==f"关联资源到 {name}",timeout=22)
            press("关联")
            assert json.loads(trial.run(cli,"project","status",bind["id"]))["state"]=="ready"
            preview_names[name]=set()
            for _ in range(3 if not saved else 1):
                answer=json.loads(trial.run(cli,"invoke",resource,"makeCover",cwd=project))
                assert answer["projectID"]==proj and Path(answer["file"]).is_file()
                preview_names[name].add(Path(answer["file"]).name)
            trial.admin(app,"projectBudget",projectID=proj,currency="USD",limit="0.15")
            saved[name]=proj
        press("刷新调用记录")
        state,_=await_ui(lambda row:row.get("name")=="礼盒主视觉" and row.get("role")=="button")
        await_ui(lambda row:"4 条记录" in (row.get("name") or ""),timeout=22)
        time.sleep(1)
        capture(state,"project-assets.png")
        press("礼盒主视觉")
        state,_=await_ui(lambda row:row.get("name")=="在访达显示" and row.get("role")=="button")
        asset_ids={row.get("name") for row in nodes(state["tree"]) if row.get("role")=="button"}
        assert preview_names["礼盒主视觉"] <= asset_ids,asset_ids
        assert not (preview_names["产品细节"] & asset_ids),asset_ids
        time.sleep(.6)
        capture(state,"gallery.png")
        press("关闭图库")
        await_ui(lambda row:"4 条记录" in (row.get("name") or ""))
        press("用量统计")
        state,_=await_ui(lambda row:row.get("name")=="费用与预算")
        await_ui(lambda row:row.get("name")=="0.16")
        capture(state,"usage.png")
        _, selector = await_ui(lambda row:row.get("name")=="筛选项目" and row.get("ref_id"))
        selection = desktop("select",selector["ref_id"],"礼盒主视觉")
        assert selection["ok"],selection
        state,_ = await_ui(lambda row:row.get("name")=="已接近月预算")
        capture(state,"budget.png")
        evidence={"projectFolders":len(saved),"galleryAssets":3,"otherProjectExcluded":True,"callListPreserved":True,
                  "finderControlVisible":True,"assetFiles":4,"estimatedUSD":"0.16",
                  "monthlyWarningVisible":True,"appearance":appearance,
                  "nativeProjectApproval":True,"nativeScreenshots":True}
        if "--sync-prices" in sys.argv:
            sync=trial.admin(app,"syncModelPrices")
            assert sync["count"] > 0
            evidence["priceFeedModelCount"] = sync["count"]
        (out/"evidence.json").write_text(json.dumps(evidence,ensure_ascii=False,indent=2)+"\n")
        print(evidence,flush=True)
    finally:
        desktop("close-app",bundle_id)
        subprocess.run(["launchctl","bootout",f"{domain}/{label}"],capture_output=True)
        subprocess.run([trial.REGISTER,"-u",str(app)],capture_output=True)
        http.shutdown()
