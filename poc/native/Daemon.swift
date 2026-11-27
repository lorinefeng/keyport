import Foundation
import Darwin

final class Handler: NSObject, KPChannel {
    let engine: Engine, admin: Bool
    init(_ engine: Engine, _ admin: Bool) { self.engine = engine; self.admin = admin }
    func exchange(_ data: Data, reply: @escaping (Data) -> Void) {
        engine.queue.async { [self] in
            do {
                try require(data.count <= 32768, "消息过大")
                reply(try bytes(engine.handle(decode(data),admin:admin)))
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
        c.exportedObject = Handler(engine,admin)
        c.resume()
        return true
    }
}
@main struct Daemon {
    static func main() throws {
        umask(0o077)
        signal(SIGPIPE,SIG_IGN)
        let engine = try Engine()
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
