"""在专用 Unix socket 上证明 libcurl 不跟随重定向。"""
import ctypes, http.server, pathlib, socketserver, subprocess, tempfile, threading
base=pathlib.Path(__file__).resolve().parents[2]
with tempfile.TemporaryDirectory(prefix="kp-redirect-") as tmp:
    root=pathlib.Path(tmp)
    lib=root/"net.dylib"
    core=base/".build/onecli-core/release/libkeyport_onecli.a"
    subprocess.run(["clang","-dynamiclib",str(base/"poc/native/Network.c"),str(core),"-lcurl","-o",str(lib)],check=True)
    seen=[]
    class Handler(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            seen.append(self.path)
            self.send_response(302)
            self.send_header("Location","http://fixture.invalid/other")
            self.end_headers()
        def log_message(self,*args): pass
    sock=str(root/"http.sock")
    with socketserver.UnixStreamServer(sock,Handler) as server:
        thread=threading.Thread(target=server.serve_forever,daemon=True)
        thread.start()
        fn=ctypes.CDLL(str(lib)).kp_request
        out=ctypes.c_void_p()
        length=ctypes.c_size_t()
        status=ctypes.c_long()
        assert fn(b"http://fixture.invalid/first",None,None,sock.encode(),1024,None,0,ctypes.byref(out),ctypes.byref(length),ctypes.byref(status))==0
        assert status.value==302 and seen==["/first"]
        server.shutdown()
        thread.join()
print("PASS 302 响应没有触发第二个 HTTP 请求")
