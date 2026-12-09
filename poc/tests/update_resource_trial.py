"""用隔离网关和合成凭证复验 Sparkle 更新后同一 URI 的授权与额度。"""

from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
import re
import secrets
import shutil
import subprocess
import sys
from threading import Thread
from time import monotonic, sleep, time
from uuid import uuid4

ROOT = Path(__file__).resolve().parents[2]
BUILD = ROOT / ".build"
RELEASE = "cf53ad5"
DOMAIN = f"gui/{os.getuid()}"
sys.path.insert(0, str(ROOT / "poc/scripts"))
from upgrade import checked, exchange, sha256


class ResourceContinuity:
    """每次运行只操作随机命名的 LaunchAgent、钥匙串服务和临时目录。"""

    def __init__(self, root, *, stable_public_key, old_stable):
        self.root = root
        root.mkdir()
        self.label = "org.keyport.update-trial.gateway." + uuid4().hex[:12]
        self.service = self.label + "." + root.name
        self.job = root / "isolated.plist"
        self.store = root / "data"
        self.original_app = root / "original.app"
        self.uri = "keyport://api/upgrade-fixture"
        self.secret = secrets.token_hex(24)
        self.calls = []
        self.server = None
        self.registered = False
        self.old_stable = old_stable
        self.key_source = root / "StableVaultKey.swift"
        self.key_source.write_text(f'let stableVaultPublicKey = "{stable_public_key}"\n')
        self.helper = None
        self.previous, _ = self.compile_gateway(previous=True)
        self.current, self.current_wire = self.compile_gateway(previous=False)

    def compile_gateway(self, previous):
        source = self.root / ("old-sources" if previous else "candidate-sources")
        destination = self.root / ("old-bin" if previous else "candidate-bin")
        source.mkdir()
        destination.mkdir()
        common = ["Wire","Catalog","Resources","Manifest","ManifestHTTP","Provisioning","Usage","Streaming",
                  "Store","Video","Engine","Grants","GatewayDispatch","Daemon"]
        historical = previous and not self.old_stable
        if not historical:
            common += ["MediaTransfer", "EmbeddedMedia", "ResourceTransfer", "CallReceipts", "Projects"]
        if not historical:
            common += ["VaultTransport"]
        for name in [*(name + ".swift" for name in common), "CLI.swift", "Bridge.h", "Network.c"]:
            relative = "poc/native/" + name
            raw = (subprocess.check_output(["git","show",RELEASE + ":" + relative],cwd=ROOT)
                   if historical else (ROOT / relative).read_bytes())
            if name == "Wire.swift":
                raw = raw.replace(b"org.keyport.poc.gateway.resource-trial",self.label.encode())
            (source / name).write_bytes(raw)

        network = source / "network.o"
        checked("clang","-O2","-c",source / "Network.c","-o",network)
        swift = ["swiftc","-O","-swift-version","5","-D","KEYPORT_RESOURCE_TRIAL"]
        flags = [] if historical else ["-D", "KEYPORT_STABLE_VAULT", self.key_source]
        checked(*swift,"-import-objc-header",source / "Bridge.h",network,
                BUILD / "onecli-core/release/libkeyport_onecli.a","-lcurl","-lsqlite3",
                *flags,*(source / (name + ".swift") for name in common),"-o",destination / "keyportd")
        checked(*swift,source / "Wire.swift",source / "CLI.swift","-o",destination / "keyport-cli")
        for name in ("keyportd","keyport-cli"):
            identifier = self.label + f".{name}.{'old' if previous else 'new'}"
            checked("codesign","--force","--sign","-","--options","runtime","--identifier",identifier,destination / name)
        shutil.copy2(BUILD / "KeyPort.app/Contents/MacOS/keyport-node", destination / "keyport-node")
        if not historical:
            local_helper = destination / "keyport-vault"
            if self.helper is None:
                checked(*swift,"-D","KEYPORT_VAULT_HELPER",source / "Wire.swift",source / "Store.swift",
                        source / "VaultTransport.swift",self.key_source,"-o",local_helper)
                checked("codesign","--force","--sign","-","--options","runtime",local_helper)
                self.helper = local_helper
            else:
                shutil.copy2(self.helper,local_helper)
        return destination, source / "Wire.swift"

    def start_gateway(self, app, *, legacy_vault=False):
        self.stop_gateway()
        started = monotonic()
        self.job.write_bytes(plistlib.dumps({"Label":self.label,"KeepAlive":True,"RunAtLoad":True,
            "ProgramArguments":[str(app / "Contents/MacOS/keyportd"),str(self.store)]
                + (["--trial-legacy-vault"] if legacy_vault else []),
            "MachServices":{self.label + ".public":True,self.label + ".admin":True}}))
        checked("launchctl","bootstrap",DOMAIN,self.job)
        self.registered = True
        deadline = monotonic() + 15
        while monotonic() < deadline:
            result = self.invoke_process(app,["list"])
            if result.returncode == 0:
                assert isinstance(json.loads(result.stdout).get("resources"),list)
                return round(monotonic() - started,3)
            sleep(0.1)
        raise RuntimeError("隔离网关启动后未能列出资源")

    def stop_gateway(self):
        if self.registered:
            checked("launchctl","bootout",DOMAIN + "/" + self.label)
            self.registered = False

    def invoke_process(self, app, arguments, *, admin=None, timeout=20):
        executable = app / "Contents/MacOS" / ("KeyPort" if admin is not None else "keyport-cli")
        return subprocess.run([executable,*arguments],input=json.dumps(admin) if admin is not None else None,
                              text=True,capture_output=True,timeout=timeout)

    def cli(self, app, *arguments):
        result = self.invoke_process(app,arguments)
        assert result.returncode == 0, json.loads(result.stderr).get("code")
        return json.loads(result.stdout)

    def admin(self, app, action, **values):
        result = self.invoke_process(app,["--manage-trial"],admin={"action":action,**values})
        assert result.returncode == 0, json.loads(result.stderr).get("code")
        return json.loads(result.stdout)

    def serve(self):
        trial = self

        class Fixture(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def do_POST(self):
                if self.path != "/v1/chat/completions" or self.headers.get("Authorization") != "Bearer " + trial.secret:
                    self.send_error(401)
                    return
                request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                if request.get("model") != "upgrade-echo":
                    self.send_error(400)
                    return
                trial.calls.append(len(trial.calls) + 1)
                response = json.dumps({"choices":[{"message":{"content":f"合成回执 {trial.calls[-1]}"}}]}).encode()
                self.send_response(200)
                self.send_header("Content-Type","application/json")
                self.send_header("Content-Length",str(len(response)))
                self.end_headers()
                self.wfile.write(response)

        self.server = ThreadingHTTPServer(("127.0.0.1",0),Fixture)
        self.thread = Thread(target=self.server.serve_forever,daemon=True)
        self.thread.start()

    def seed_previous(self, app):
        self.serve()
        self.old_gateway_hash = sha256(app / "Contents/MacOS/keyportd")
        checked("/usr/bin/ditto",app,self.original_app)
        self.start_gateway(app,legacy_vault=self.old_stable)
        if self.old_stable:
            helper = app / "Contents/MacOS/keyport-vault"
            assert sha256(helper) == sha256(self.helper)
            untrusted = subprocess.run([helper],input='{"action":"read","account":"test"}\n',
                                       capture_output=True,text=True,timeout=8)
            assert untrusted.returncode == 1 and untrusted.stdout == ""
        created = self.admin(app,"add",provider="openai-compatible",slug="upgrade-fixture",
                             origin=f"http://127.0.0.1:{self.server.server_port}/v1",secret=self.secret)
        assert created["uri"] == self.uri
        self.expires = int(time()) + 3600
        self.admin(app,"access",uri=self.uri,enabled=True,
                   options={"operations":["chat"],"dailyLimit":4,"expiresAt":self.expires})
        if self.old_stable:
            # 同一测试身份先建立旧条目，再模拟系统已允许新版读取这些条目。
            self.start_gateway(app)
        self.verify_scope(app)
        self.verify_call(app)

    def request(self, app):
        return self.invoke_process(app,["invoke",self.uri,"chat",json.dumps({"model":"upgrade-echo","prompt":"复验原授权"})])

    def verify_call(self, app):
        expected = len(self.calls) + 1
        result = self.request(app)
        if (app / "Contents/MacOS/keyport-vault").exists():
            assert sha256(app / "Contents/MacOS/keyport-vault") == sha256(self.helper)
        assert result.returncode == 0, json.loads(result.stderr).get("code")
        assert json.loads(result.stdout)["text"] == f"合成回执 {expected}" and len(self.calls) == expected
        assert self.secret not in result.stdout

    def resource(self, app):
        return next(item for item in self.admin(app,"overview")["catalog"]["resources"] if item["uri"] == self.uri)

    def verify_scope(self, app):
        settings = self.resource(app)["localAccessSettings"]
        assert settings["dailyLimit"] == 4 and settings["expiresAt"] == self.expires
        operations = self.cli(app,"describe",self.uri)["operations"]
        assert [op["name"] for op in operations if op["authorization"] == "authorized"] == ["chat"]

    def verify_interrupted_download(self, app):
        self.verify_scope(app)
        self.verify_call(app)

    def verify_legacy_replacement(self, app):
        self.stop_gateway()
        exchange(self.original_app,app,replace=True)
        self.start_gateway(app)
        affected = self.resource(app)
        options = {"operations":["chat"],"dailyLimit":5,"expiresAt":self.expires}
        edit = {"action":"editResource","uri":self.uri,"provider":"openai-compatible","slug":"upgrade-fixture",
                "configurationRevision":affected["configurationRevision"],"secret":self.secret}
        rejected = self.invoke_process(app,["--manage-trial"],admin={
            **edit,"replacementAuthorization":{"revision":"obsolete","options":options},
        })
        assert rejected.returncode != 0
        assert self.resource(app)["configurationRevision"] == affected["configurationRevision"]
        edit["replacementAuthorization"] = {"revision":affected["lockedAuthorizationRevision"],"options":options}
        assert self.admin(app,edit.pop("action"),**edit)["uri"] == self.uri
        self.start_gateway(app)
        saved = self.resource(app)
        assert saved["localAccessSettings"] == options and saved["access"] == "localAgents"
        self.verify_call(app)
        rejected = self.request(app)
        assert rejected.returncode != 0 and json.loads(rejected.stderr)["code"] == "quota_exceeded"
        assert len(self.calls) == 5

    def verify_upgrade_and_rollback(self, app, interrupted):
        assert interrupted and len(self.calls) == 2
        new_hash = sha256(app / "Contents/MacOS/keyportd")
        assert new_hash != self.old_gateway_hash, "Sparkle 安装后网关仍是旧签名"
        reconnect = self.start_gateway(app)
        before = len(self.calls)
        result = self.request(app)
        assert sha256(app / "Contents/MacOS/keyport-vault") == sha256(self.helper)
        if self.old_stable:
            assert result.returncode == 0, result.stderr
        recovery = False
        if result.returncode == 0:
            self.verify_scope(app)
            assert len(self.calls) == before + 1 and json.loads(result.stdout)["text"] == f"合成回执 {before + 1}"
        else:
            assert json.loads(result.stderr)["code"] == "keychain_access_denied"
            assert len(self.calls) == before and self.resource(app)["accessNeedsRecovery"] is True
            affected = self.resource(app)
            denied_edit = self.invoke_process(app,["--manage-trial"],admin={
                "action":"editResource","uri":self.uri,"provider":"openai-compatible","slug":"upgrade-fixture",
                "configurationRevision":affected["configurationRevision"],"secret":self.secret,
            })
            assert denied_edit.returncode != 0 and json.loads(denied_edit.stderr)["code"] == "keychain_access_denied"
            assert self.resource(app)["configurationRevision"] == affected["configurationRevision"]
            assert len(self.calls) == before
            recovery = True
            silent = self.invoke_process(app,["--manage-trial"],admin={
                "action":"restoreCredentialAccess","uri":self.uri,
            },timeout=5)
            assert silent.returncode != 0 and json.loads(silent.stderr)["code"] == "keychain_access_denied"
        self.stop_gateway()
        exchange(self.original_app,app,replace=True)
        assert sha256(app / "Contents/MacOS/keyportd") == self.old_gateway_hash
        self.start_gateway(app)
        self.verify_scope(app)
        while len(self.calls) < 4:
            self.verify_call(app)
        rejected = self.request(app)
        assert rejected.returncode != 0 and json.loads(rejected.stderr)["code"] == "quota_exceeded"
        assert len(self.calls) == 4
        if self.old_stable:
            self.admin(app,"access",uri=self.uri,enabled=False)
            self.start_gateway(app)
            assert not [row for row in self.cli(app,"describe",self.uri)["operations"] if row["authorization"] == "authorized"]
            self.admin(app,"retire",uri=self.uri)
            self.start_gateway(app)
            assert self.invoke_process(app,["describe",self.uri]).returncode != 0
        elif recovery:
            self.verify_legacy_replacement(app)
        return {"previousSourceCommit":None if self.old_stable else RELEASE,"sparkleChangedGateway":True,"interruptedOldResourceCallable":True,
                "sameURICallAfterReplacement":not recovery,"explicitKeychainRecoveryRequired":recovery,
                "legacyRecoveryWasNoninteractive":recovery,
                "gatewayFlaggedAffectedResource":recovery,"blockedEditPreservedResource":recovery,
                "originalAuthorizationAndQuotaAfterRollback":True,
                "outboundCalls":len(self.calls),"observedQuotaRejection":True,"isolatedReconnectSeconds":reconnect,
                **({"stableHelperUnchanged":True,"legacyEntriesMigratedUnderExistingPermission":True,
                    "rejectedUnauthenticatedHelperCaller":True,
                    "revocationSurvivedRestart":True,"retirementSurvivedRestart":True} if self.old_stable else
                   {"legacyCredentialReenteredOnce":recovery,"replacementPreservedUsage":recovery})}

    def close(self):
        try:
            self.stop_gateway()
        finally:
            # 只清除随机生成的合成试验条目。
            assert re.fullmatch(r"org\.keyport\.update-trial\.gateway\.[0-9a-f]{12}\.migration-support",self.service)
            while subprocess.run(["security","delete-generic-password","-s",self.service],capture_output=True).returncode == 0:
                pass
            while subprocess.run(["security","delete-generic-password","-s",self.label + ".vault-v1"],capture_output=True).returncode == 0:
                pass
            if self.server:
                self.server.shutdown()
                self.server.server_close()
                self.thread.join(timeout=5)
