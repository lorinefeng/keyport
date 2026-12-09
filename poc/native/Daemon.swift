import Foundation
import Darwin
import AppKit
import os

private final class ProvisionDesktopWake {
    private var nextLaunch = DispatchTime(uptimeNanoseconds:0)
    private var scheduled = false
    private var projectChangeScheduled = false

    func projectChanged() {
        DispatchQueue.main.async { [self] in
            guard !projectChangeScheduled else { return }
            projectChangeScheduled = true
            DispatchQueue.main.asyncAfter(deadline:.now() + .milliseconds(120)) { [self] in
                projectChangeScheduled = false
                DistributedNotificationCenter.default().postNotificationName(projectNotification,object:nil,userInfo:nil,deliverImmediately:true)
            }
        }
    }
    func signal() {
        DispatchQueue.main.async { [self] in
            let url = macDir.deletingLastPathComponent().deletingLastPathComponent()
            guard let id = Bundle(url:url)?.bundleIdentifier else { return }
            if notifyRunningApp(id,at:url) { return }
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.asyncAfter(deadline:max(.now(),nextLaunch)) { [self] in
                scheduled = false
                if notifyRunningApp(id,at:url) { return }
                nextLaunch = .now() + .seconds(5)
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = false
                configuration.addsToRecentItems = false
                configuration.allowsRunningApplicationSubstitution = false
                configuration.arguments = ["--keyport-provisioning"]
                NSWorkspace.shared.openApplication(at:url,configuration:configuration)
            }
        }
    }

    private func notifyRunningApp(_ id: String,at url: URL) -> Bool {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier:id)
        guard running.contains(where:{ $0.bundleURL?.resolvingSymlinksInPath().path == url.path }) else { return false }
        // 信号只通知刷新。桌面从签名 XPC 读取审批内容。
        DistributedNotificationCenter.default().postNotificationName(provisionNotification,object:nil,userInfo:nil,deliverImmediately:true)
        return true
    }
}

final class Handler: NSObject, KPChannel {
    let dispatcher: GatewayDispatch, admin: Bool
    weak var connection: NSXPCConnection?
    private let lifecycle = NSLock()
    private var disconnected = false
    init(_ dispatcher: GatewayDispatch, _ admin: Bool, _ connection: NSXPCConnection) {
        self.dispatcher = dispatcher; self.admin = admin; self.connection = connection
    }
    func disconnect() {
        lifecycle.lock()
        disconnected = true
        lifecycle.unlock()
    }
    private func isConnected() -> Bool {
        lifecycle.lock()
        defer { lifecycle.unlock() }
        return !disconnected
    }
    func exchange(_ data: Data, reply: @escaping (Data) -> Void) {
        do {
            try checkMessageSize(data.count,action:admin ? "importResourceArchive" : "invoke")
            let message = try decode(data)
            try checkMessageSize(data.count,action:message["action"] as? String ?? "")
            var wantsProgress = message["progress"] as? Bool == true
            dispatcher.submit(message,admin:admin,callerConnected:isConnected,progress:{ [self] chunk in
                guard wantsProgress, let data = try? bytes(chunk),
                      let sink = connection?.remoteObjectProxy as? KPProgress else { return }
                let acknowledged = DispatchSemaphore(value:0)
                sink.emit(data) { acknowledged.signal() }
                wantsProgress = acknowledged.wait(timeout:.now() + .milliseconds(200)) == .success
            }) { result in
                let value: Object
                switch result {
                case .success(let response): value = response
                case .failure(let error): value = failure(error)
                }
                reply((try? bytes(value)) ?? Data())
            }
        } catch { reply((try? bytes(failure(error))) ?? Data()) }
    }
}
final class Service: NSObject, NSXPCListenerDelegate {
    let dispatcher: GatewayDispatch, admin: Bool
    init(_ dispatcher: GatewayDispatch, _ admin: Bool) { self.dispatcher = dispatcher; self.admin = admin }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        guard c.effectiveUserIdentifier == getuid() else { return false }
        c.exportedInterface = NSXPCInterface(with:KPChannel.self)
        c.remoteObjectInterface = NSXPCInterface(with:KPProgress.self)
        let handler = Handler(dispatcher,admin,c)
        c.exportedObject = handler
        c.invalidationHandler = { [weak handler] in handler?.disconnect() }
        c.interruptionHandler = { [weak handler] in handler?.disconnect() }
        c.resume()
        return true
    }
}
@main struct Daemon {
    static func main() throws {
        let started = ProcessInfo.processInfo.systemUptime
        umask(0o077)
        signal(SIGPIPE,SIG_IGN)
        #if KEYPORT_STABLE_VAULT
        let authorization = try VaultAuthorization.load()
        try VaultAuthorization.verifyProcess(getpid(),authorization.gateway)
        if CommandLine.arguments.dropFirst().elementsEqual(["--check-vault"]) {
            _ = try StableVaultClient(authorization:authorization)
            print("ready")
            return
        }
        let adminRequirement = VaultAuthorization.requirement(authorization.desktop)
        #if KEYPORT_RESOURCE_TRIAL
        let directory = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let service = label + "." + directory.deletingLastPathComponent().lastPathComponent
        let trialLegacyVault = CommandLine.arguments.contains("--trial-legacy-vault")
        let trialVault = trialLegacyVault ? Vault(service:service) : Vault(service:service,authorization:authorization)
        let engine = try Engine(root:directory,service:service,credentialVault:trialVault)
        #else
        let engine = try Engine(credentialVault:Vault(service:label,authorization:authorization))
        #endif
        #else
        #if KEYPORT_RESOURCE_TRIAL
        let directory = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let engine = try Engine(root:directory,service:label + "." + directory.deletingLastPathComponent().lastPathComponent)
        #else
        let engine = try Engine()
        #endif
        let adminRequirement = try signingRequirement(macDir.appendingPathComponent("KeyPort"))
        #endif
        let user = NSXPCListener(machServiceName:label + ".public"), admin = NSXPCListener(machServiceName:label + ".admin")
        admin.setConnectionCodeSigningRequirement(adminRequirement)
        let desktopWake = ProvisionDesktopWake()
        let dispatcher = try GatewayDispatch(engine,wakeDesktop:desktopWake.signal,projectChanged:desktopWake.projectChanged)
        let publicService = Service(dispatcher,false), adminService = Service(dispatcher,true)
        user.delegate = publicService; admin.delegate = adminService
        let timer = DispatchSource.makeTimerSource(queue:engine.queue)
        timer.schedule(deadline:.now()+1,repeating:2)
        timer.setEventHandler { dispatcher.tick() }; timer.resume()
        user.resume(); admin.resume()
        let milliseconds = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
        Logger(subsystem:"org.keyport.poc.desktop",category:"gateway-startup").info("Gateway listeners ready after \(milliseconds, privacy: .public) ms")
        withExtendedLifetime((publicService,adminService,timer,user,admin)) { dispatchMain() }
    }
}
