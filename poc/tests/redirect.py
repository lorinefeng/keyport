"""在专用 Unix socket 上检查各类重定向都不会产生第二次请求。"""
import ctypes, http.server, itertools, pathlib, socketserver, subprocess, tempfile, threading
base=pathlib.Path(__file__).resolve().parents[2]
with tempfile.TemporaryDirectory(prefix="kp-redirect-") as tmp:
    root=pathlib.Path(tmp)
    lib=root/"net.dylib"
    core=base/".build/onecli-core/release/libkeyport_onecli.a"
    subprocess.run(["clang","-dynamiclib",str(base/"poc/native/Network.c"),str(core),"-lcurl","-o",str(lib)],check=True)
    seen=[]
    targets=["/other","//other.invalid/other","http://fixture.invalid/other","https://other.invalid/other"]
    class Handler(http.server.BaseHTTPRequestHandler):
        def respond(self):
            seen.append((self.command,self.path,self.headers.get("Authorization")))
            if not self.path.startswith("/first/"):
                self.send_error(404)
                return
            _,_,status,target=self.path.split("/")
            self.send_response(int(status))
            self.send_header("Location",targets[int(target)])
            self.end_headers()

        do_GET = do_POST = respond

        def log_message(self,*args): pass
    sock=str(root/"http.sock")
    with socketserver.UnixStreamServer(sock,Handler) as server:
        thread=threading.Thread(target=server.serve_forever,daemon=True)
        thread.start()
        fn=ctypes.CDLL(str(lib)).kp_request
        fn.argtypes=[ctypes.c_char_p]*4 + [ctypes.c_size_t,ctypes.c_char_p,ctypes.c_ushort,
                    ctypes.POINTER(ctypes.c_void_p),ctypes.POINTER(ctypes.c_size_t),ctypes.POINTER(ctypes.c_long)]
        expected=[]
        for method,code,target in itertools.product(("GET","POST"),(301,302,303,307,308),range(len(targets))):
            path=f"/first/{code}/{target}"
            expected.append((method,path,"Bearer fixture-only"))
            out=ctypes.c_void_p()
            length=ctypes.c_size_t()
            status=ctypes.c_long()
            body=b"{}" if method=="POST" else None
            url=("http://fixture.invalid"+path).encode()
            result=fn(url,b"Authorization: Bearer fixture-only",body,sock.encode(),1024,None,0,
                      ctypes.byref(out),ctypes.byref(length),ctypes.byref(status))
            assert result==0 and status.value==code and seen==expected, (method,code,targets[target])
        server.shutdown()
        thread.join()
print("PASS 40 组重定向属性：GET、POST、状态码和目标地址变化都不会触发第二次出站")
