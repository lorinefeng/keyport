import Foundation
import Darwin

final class Handler: NSObject, KPChannel {
    let engine: Engine, admin: Bool
    weak var connection: NSXPCConnection?
    init(_ engine: Engine, _ admin: Bool, _ connection: NSXPCConnection) {
        self.engine = engine; self.admin = admin; self.connection = connection
    }
    func exchange(_ data: Data, reply: @escaping (Data) -> Void) {
        engine.queue.async { [self] in
            do {
                try require(data.count <= 32768, "消息过大")
                let message = try decode(data)
                var wantsProgress = message["progress"] as? Bool == true
                let value = try engine.handle(message,admin:admin) { chunk in
                    guard wantsProgress, let data = try? bytes(chunk),
                          let sink = self.connection?.remoteObjectProxy as? KPProgress else { return }
                    let acknowledged = DispatchSemaphore(value:0)
                    sink.emit(data) { acknowledged.signal() }
                    wantsProgress = acknowledged.wait(timeout:.now() + .milliseconds(200)) == .success
                }
                reply(try bytes(value))
            } catch { reply((try? bytes(failure(error))) ?? Data()) }
        }
    }
}
final class Service: NSObject, NSXPCListenerDelegate {
    let engine: Engine, admin: Bool
    init(_ engine: Engine, _ admin: Bool) { self.engine = engine; self.admin = admin }
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection c: NSXPCConnection) -> Bool {
        guard c.effectiveUserIdentifier == getuid() else { return false }
        c.exportedInterface = NSXPCInterface(with:KPChannel.self)
        c.remoteObjectInterface = NSXPCInterface(with:KPProgress.self)
        c.exportedObject = Handler(engine,admin,c)
        c.resume()
        return true
    }
}
@main struct Daemon {
    static func main() throws {
        umask(0o077)
        signal(SIGPIPE,SIG_IGN)
        #if KEYPORT_RESOURCE_TRIAL
        let directory = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let engine = try Engine(root:directory,service:label + "." + directory.deletingLastPathComponent().lastPathComponent)
        #else
        let engine = try Engine()
        #endif
        let user = NSXPCListener(machServiceName:label + ".public"), admin = NSXPCListener(machServiceName:label + ".admin")
        admin.setConnectionCodeSigningRequirement(try signingRequirement(macDir.appendingPathComponent("KeyPort")))
        let publicService = Service(engine,false), adminService = Service(engine,true)
        user.delegate = publicService; admin.delegate = adminService
        let timer = DispatchSource.makeTimerSource(queue:engine.queue)
        timer.schedule(deadline:.now()+1,repeating:2)
        timer.setEventHandler { try? engine.tick() }; timer.resume()
        user.resume(); admin.resume()
        withExtendedLifetime((publicService,adminService,timer,user,admin)) { dispatchMain() }
    }
}
