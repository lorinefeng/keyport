"""让隔离的 Codex App Server 读取同步配置并直接调用 KeyPort MCP。"""
import json
from queue import Empty, Queue
import subprocess
from threading import Thread
from time import monotonic


def probe(env, cwd, uri, cli, secret, *, with_inference=False):
    messages = Queue()
    with subprocess.Popen(["codex", "app-server", "--stdio"], cwd=cwd, env=env,
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True) as process:
        def reader():
            for line in process.stdout:
                messages.put(line)
            messages.put(None)

        receiver = Thread(target=reader, daemon=True)
        receiver.start()
        count = 0

        def request(method, params):
            nonlocal count
            count += 1
            process.stdin.write(json.dumps({"id": count, "method": method, "params": params}) + "\n")
            process.stdin.flush()
            deadline = monotonic() + 20
            while True:
                try:
                    line = messages.get(timeout=max(0, deadline - monotonic()))
                except Empty:
                    raise RuntimeError(f"Codex 未在时限内返回 {method}") from None
                if line is None:
                    raise RuntimeError(f"Codex 在 {method} 返回前退出")
                assert secret not in line, "Codex 响应包含测试凭证"
                reply = json.loads(line)
                if reply.get("id") != count:
                    continue
                if "error" in reply:
                    raise RuntimeError(f"Codex {method} 返回错误码 {reply['error'].get('code')}")
                return reply["result"]

        try:
            request("initialize", {"clientInfo": {"name": "keyport-check", "version": "0.1.0"}})
            process.stdin.write('{"method":"initialized"}\n')
            process.stdin.flush()
            config = request("config/read", {"cwd": str(cwd)})["config"]["mcp_servers"]["keyport"]
            assert config["command"] == str(cli) and config["args"] == ["mcp"]
            thread = request("thread/start", {"cwd": str(cwd), "ephemeral": True})["thread"]["id"]
            status = request("mcpServerStatus/list", {"threadId": thread, "serverName": "keyport"})
            assert any(server["name"] == "keyport" and "keyport_invoke" in server["tools"]
                       for server in status["data"]), "Codex 未发现 KeyPort MCP 工具"
            def invoke(operation, parameters):
                reply = request("mcpServer/tool/call", {"threadId": thread, "server": "keyport", "tool": "keyport_invoke",
                                                       "arguments": {"uri": uri, "operation": operation, "input": parameters}})
                assert not reply.get("isError"), "Codex MCP 调用失败"
                return reply["structuredContent"]

            assert invoke("models", {}) == {"models": ["stock-room"]}, "Codex MCP 未返回模型列表"
            result = {"effectiveConfigMatchesSync": True, "discoveredKeyPortTools": True, "invokedKeyPortTool": True}
            if with_inference:
                reply = invoke("chat", {"model": "stock-room", "prompt": "Report the warehouse inventory of 24 items in one sentence."})
                assert isinstance(reply.get("text"), str) and reply["text"].strip(), "Codex MCP 未返回模型回复"
                result["receivedModelText"] = True
            return result
        finally:
            process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait(timeout=5)
            receiver.join(timeout=5)
