"""用隔离的 App、回环更新源和测试钥匙验证 Sparkle 的实际替换与重启。"""

import argparse
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
from tempfile import TemporaryDirectory
from threading import Thread
import time
import uuid
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
HARNESS = r"""
import AppKit
import Combine
import Foundation

@MainActor final class TrialDelegate: NSObject, NSApplicationDelegate {
    let updates = KeyPortUpdates.shared
    private var observation: AnyCancellable?
    private var messageObservation: AnyCancellable?
    private var progressObservation: AnyCancellable?
    let root = Bundle.main.bundleURL.deletingLastPathComponent()
    let build = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as! String

    func applicationDidFinishLaunching(_ notification: Notification) {
        let stale = [
            "state = spawn scheduled",
            "managed_by = com.apple.xpc.ServiceManagement",
            "parent bundle identifier = org.keyport.poc.desktop",
            "program identifier = Contents/MacOS/keyportd (mode: 2)",
            "active count = 0",
            "last exit code = 78: EX_CONFIG",
            "job state = spawn failed"
        ].map { "\t" + $0 }.joined(separator:"\n")
        precondition(GatewayLaunchRepair.isStaleJob(stale,bundleID:"org.keyport.poc.desktop"))
        precondition(!GatewayLaunchRepair.isStaleJob(stale,bundleID:"org.keyport.other"))
        precondition(!GatewayLaunchRepair.isStaleJob(stale + "\n\tpid = 123",bundleID:"org.keyport.poc.desktop"))
        precondition(!GatewayLaunchRepair.isStaleJob(stale.replacingOccurrences(of:"spawn failed",with:"running"),
                                                    bundleID:"org.keyport.poc.desktop"))
        try! String(ProcessInfo.processInfo.processIdentifier).write(
            to:root.appendingPathComponent("pid-" + build),atomically:true,encoding:.utf8)
        if build == "2" {
            NSApp.terminate(nil)
            return
        }
        messageObservation = updates.$message.sink { [root] message in
            try? message.write(to:root.appendingPathComponent("status"),atomically:true,encoding:.utf8)
        }
        progressObservation = updates.$downloadFraction.sink { [root] fraction in
            guard let fraction, fraction > 0, fraction < 1 else { return }
            try? Data().write(to:root.appendingPathComponent("download-progress"),options:.atomic)
        }
        observation = updates.$availableVersion.sink { [weak self] version in
            guard let self, let version else { return }
            try? version.write(to:self.root.appendingPathComponent("offered"),atomically:true,encoding:.utf8)
        }
        updates.setEditingFinished(false)
        updates.start()
        Task { @MainActor in
            var requested = false
            var retried = false
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds:100_000_000)
                if NSApp.modalWindow != nil || NSApp.windows.contains(where:{ $0.isVisible || $0.attachedSheet != nil }) {
                    try? Data().write(to:root.appendingPathComponent("modal-window"))
                }
                if FileManager.default.fileExists(atPath:root.appendingPathComponent("editing-finished").path) {
                    updates.setEditingFinished(true)
                    return
                }
                if !retried && !updates.installing && !updates.checking &&
                    FileManager.default.fileExists(atPath:root.appendingPathComponent("retry-download").path) {
                    retried = true
                    requested = false
                }
                if !requested && updates.availableVersion != nil && !updates.checking && !updates.installing {
                    // 等待信息请求释放 Sparkle 的检查会话，再模拟用户点击一次。
                    try? await Task.sleep(nanoseconds:350_000_000)
                    updates.install()
                    requested = updates.installing
                }
            }
        }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        updates.prepareGatewayAndTerminate(sender)
    }
}

@main struct UpdateTrial {
    @MainActor static func main() {
        #if KEYPORT_RESOURCE_TRIAL
        if CommandLine.arguments.dropFirst().first == "--manage-trial" {
            do {
                let message = try decode(FileHandle.standardInput.readDataToEndOfFile())
                try FileHandle.standardOutput.write(contentsOf:bytes(rpc(message,admin:true)))
            } catch {
                try? FileHandle.standardError.write(contentsOf:bytes(failure(error)))
                exit(1)
            }
            return
        }
        #endif
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = TrialDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
"""


def run(*command, **kwargs):
    return subprocess.run(command, check=True, capture_output=True, text=True, timeout=90, **kwargs).stdout


def make_app(path, framework, executable, build, key, feed, identifier, gateway=None, authorize=None):
    contents = path / "Contents"
    (contents / "MacOS").mkdir(parents=True)
    (contents / "Frameworks").mkdir()
    name = "KeyPort" if gateway else "KeyPortUpdateTrial"
    shutil.copy2(executable, contents / "MacOS" / name)
    if gateway:
        for part in gateway.iterdir():
            shutil.copy2(part, contents / "MacOS" / part.name)
    run("ditto", framework, contents / "Frameworks/Sparkle.framework")
    info = {
        "CFBundleIdentifier": identifier, "CFBundlePackageType": "APPL",
        "CFBundleName": "KeyPort Update Trial", "CFBundleExecutable": name,
        "CFBundleVersion": str(build), "CFBundleShortVersionString": f"0.0.{build}",
        "LSMinimumSystemVersion": "13.0", "LSUIElement": True,
        "SUPublicEDKey": key, "SUFeedURL": feed, "SUEnableAutomaticChecks": True,
        "SUAllowsAutomaticUpdates": False, "SUVerifyUpdateBeforeExtraction": True, "SURequireSignedFeed": True,
        "NSAppTransportSecurity": {"NSAllowsLocalNetworking": True},
    }
    (contents / "Info.plist").write_bytes(plistlib.dumps(info))
    run("codesign", "--force", "--sign", "-", "--options", "runtime",
        "--entitlements", ROOT / "poc/release/development-entitlements.plist", path)
    if authorize:
        authorize(path)
    run("codesign", "--verify", "--strict", "--deep", path)


def trial(root, binaries, framework, executable, public_key, private_key, tamper=False, interruption=False, migration=None):
    root.mkdir()
    feed_dir = root / "feed"
    feed_dir.mkdir()
    requests = []

    class Handler(SimpleHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            requests.append(self.path.split("?", 1)[0])
            if interruption and self.path == "/update.zip" and not (root / "retry-download").exists():
                self.send_response(200)
                self.send_header("Content-Type", "application/octet-stream")
                self.send_header("Content-Length", str(archive.stat().st_size))
                self.end_headers()
                with archive.open("rb") as payload:
                    self.wfile.write(payload.read(4096))
                self.close_connection = True
                return
            super().do_GET()

    server = ThreadingHTTPServer(("127.0.0.1", 0), partial(Handler, directory=feed_dir))
    thread = Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        prefix = f"http://127.0.0.1:{server.server_port}/"
        identifier = "org.keyport.update-trial." + uuid.uuid4().hex
        app = root / "KeyPortUpdateTrial.app"
        candidate = root / "staging" / app.name
        authorize = None
        if migration:
            from authorize_vault import authorize as authorize_vault
            authorize = lambda app: authorize_vault(app,lambda document: run(
                binaries / "sign_update","--ed-key-file","-","-p",document,input=private_key))
        make_app(app, framework, executable, 1, public_key, prefix + "appcast.xml", identifier,
                 gateway=migration.previous if migration else None,
                 authorize=authorize if migration and migration.old_stable else None)
        make_app(candidate, framework, executable, 2, public_key, prefix + "appcast.xml", identifier,
                 gateway=migration.current if migration else None, authorize=authorize)
        archive = feed_dir / "update.zip"
        run("ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", candidate, archive)
        signature = run(binaries / "sign_update", "--ed-key-file", "-", "-p", archive,input=private_key).strip()
        namespace = "http://www.andymatuschak.org/xml-namespaces/sparkle"
        ET.register_namespace("sparkle",namespace)
        rss = ET.Element("rss", {"version":"2.0"})
        channel = ET.SubElement(rss,"channel")
        ET.SubElement(channel,"title").text = "KeyPort Update Trial"
        item = ET.SubElement(channel,"item")
        ET.SubElement(item,"title").text = "0.0.2"
        ET.SubElement(item,f"{{{namespace}}}version").text = "2"
        ET.SubElement(item,f"{{{namespace}}}shortVersionString").text = "0.0.2"
        ET.SubElement(item,"enclosure",{"url":prefix + archive.name, "length":str(archive.stat().st_size),
                                       "type":"application/octet-stream", f"{{{namespace}}}edSignature":signature})
        appcast = feed_dir / "appcast.xml"
        ET.ElementTree(rss).write(appcast,encoding="utf-8",xml_declaration=True)
        run(binaries / "sign_update", "--ed-key-file", "-", appcast,input=private_key)
        if tamper:
            original = appcast.read_bytes()
            damaged = original.replace(b"0.0.2", b"0.0.3", 1)
            assert damaged != original
            appcast.write_bytes(damaged)
        if migration:
            migration.seed_previous(app)
        with (root / "process.log").open("w") as log:
            name = "KeyPort" if migration else "KeyPortUpdateTrial"
            process = subprocess.Popen([app / "Contents/MacOS" / name], stdout=log, stderr=log)
            try:
                deadline = time.monotonic() + (22 if tamper else 85 if interruption else 65)
                waitedForEditing = False
                keptOldAfterInterruption = False
                while time.monotonic() < deadline:
                    if process.poll() not in (None,0):
                        break
                    if (root / "pid-2").exists():
                        break
                    if tamper and (root / "status").exists() and (root / "status").read_text() == "暂时无法检查更新":
                        break
                    if interruption and not keptOldAfterInterruption and (root / "status").exists() and (root / "status").read_text() == "更新未完成，可重试":
                        assert "/update.zip" in requests and process.poll() is None
                        assert plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleVersion"] == "1"
                        run("codesign", "--verify", "--strict", "--deep", app)
                        if migration:
                            migration.verify_interrupted_download(app)
                        keptOldAfterInterruption = True
                        (root / "retry-download").touch()
                    if not tamper and not waitedForEditing and (root / "status").exists() and (root / "status").read_text() == "更新已下载，编辑结束后重启":
                        assert "/update.zip" in requests and process.poll() is None
                        assert plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleVersion"] == "1"
                        waitedForEditing = True
                        if migration:
                            migration.stop_gateway()
                        (root / "editing-finished").touch()
                    time.sleep(0.15)
                installed = plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleVersion"]
                if tamper:
                    assert "/appcast.xml" in requests and "/update.zip" not in requests
                    assert (root / "status").read_text() == "暂时无法检查更新"
                    assert installed == "1" and not (root / "offered").exists()
                    return {"tamperedFeedRejected": True}
                if not (root / "pid-2").exists():
                    log.flush()
                    raise RuntimeError((root / "process.log").read_text(errors="replace")[-2500:])
                assert (root / "offered").read_text() == "0.0.2" and "/update.zip" in requests and waitedForEditing
                assert installed == "2" and (root / "pid-1").read_text() != (root / "pid-2").read_text()
                assert (root / "download-progress").exists(), "签名归档下载没有产生真实字节进度"
                assert not (root / "modal-window").exists(), "下载阶段打开了独立的更新窗口"
                if migration:
                    return migration.verify_upgrade_and_rollback(app, keptOldAfterInterruption)
                if interruption:
                    assert keptOldAfterInterruption and requests.count("/update.zip") >= 2
                    assert not (root / "modal-window").exists(), "中断或重试打开了模态更新窗口"
                    return {"partialDownloadKeptSignedOldApp":True,"retryAfterInterruptionRelaunched":True,
                            "noModalWindowDuringInterruption":True}
                return {"signedFeedRead": True, "archiveDownloaded": True, "installedInPlace": True, "relaunched": True,
                        "waitedForEditingAfterDownload": True, "downloadProgressFromReceivedBytes": True}
            finally:
                if process.poll() is None:
                    process.terminate()
                process.wait(timeout=8)
    finally:
        if migration:
            migration.close()
        server.shutdown()
        server.server_close()
        thread.join(timeout=5)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--evidence", required=True, type=Path)
    parser.add_argument("--resource-migration", action="store_true", help="用实际新旧网关源码复验合成凭证、授权与额度")
    parser.add_argument("--stable-vault", action="store_true", help="用两个签名不同的网关复验同一钥匙串组件")
    args = parser.parse_args()
    distribution = ROOT / ".build/sparkle-2.10.1/dist"
    binaries = distribution / "bin"
    framework = ROOT / ".build/KeyPort.app/Contents/Frameworks/Sparkle.framework"
    release_views = [ROOT / "poc/native" / name for name in ("Release.swift","KeyPortDotSpinner.swift","ProgressMotion.swift","KeyPortStyle.swift","KeyPortTheme.swift","KeyPortStrings.swift")]
    with TemporaryDirectory(prefix="keyport-update-trial-") as temp:
        root = Path(temp).resolve()
        # 测试使用一次性种子，生产签名仍通过钥匙串完成。
        public_key, private_key = run("swift","-e","""
            import CryptoKit
            import Foundation
            let key = Curve25519.Signing.PrivateKey()
            print(key.publicKey.rawRepresentation.base64EncodedString())
            print(key.rawRepresentation.base64EncodedString())
            """).splitlines()
        source = root / "Trial.swift"
        source.write_text(HARNESS)
        result = {"isolatedAppAndTestSigningKey": True, "launchFailureClassification": True}
        if args.resource_migration or args.stable_vault:
            from update_resource_trial import ResourceContinuity
            migration = ResourceContinuity(root / "migration-support",
                                           stable_public_key=public_key, old_stable=args.stable_vault)
            migration_binary = root / "KeyPort"
            run("swiftc", "-swift-version", "5", "-D", "KEYPORT_RESOURCE_TRIAL", "-F", framework.parent, "-framework", "Sparkle",
                "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                migration.current_wire, *release_views, source, "-o", migration_binary)
            result["resourceContinuity"] = trial(root / "resource-upgrade", binaries, framework, migration_binary,
                                                 public_key, private_key, interruption=True, migration=migration)
        else:
            binary = root / "KeyPortUpdateTrial"
            run("swiftc", "-swift-version", "5", "-F", framework.parent, "-framework", "Sparkle",
                "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
                ROOT / "poc/native/Wire.swift", *release_views, source, "-o", binary)
            result.update(trial(root / "signed", binaries, framework, binary, public_key, private_key))
            result.update(trial(root / "tampered", binaries, framework, binary, public_key, private_key,tamper=True))
            result.update(trial(root / "interrupted", binaries, framework, binary, public_key, private_key,interruption=True))
        args.evidence.parent.mkdir(parents=True, exist_ok=True)
        args.evidence.write_text(json.dumps(result, indent=2) + "\n")
        print(json.dumps(result))


if __name__ == "__main__":
    main()
