import Foundation
import Security
import CryptoKit
import MachO

typealias Object = [String: Any]
struct Failure: Error {
    let message: String
    let code: String
    init(_ message: String, code: String = "operation_failed") {
        self.message = message
        self.code = code
    }
}
func require(_ value: Bool, _ message: String) throws { if !value { throw Failure(message) } }
func bytes(_ object: Any) throws -> Data { try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]) }
func decode(_ data: Data) throws -> Object {
    guard let object = try JSONSerialization.jsonObject(with: data) as? Object else { throw Failure("需要 JSON 对象") }
    return object
}
func digest(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
func matches(_ s: String, _ pattern: String) -> Bool {
    s.range(of: pattern, options: .regularExpression).map { $0 == s.startIndex..<s.endIndex } ?? false
}
#if KEYPORT_RESOURCE_TRIAL
let label = "org.keyport.poc.gateway.resource-trial"
#else
let label = "org.keyport.poc.gateway"
#endif
let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/KeyPort-PoC")
let macDir: URL = {
    var size: UInt32 = 0
    _ = _NSGetExecutablePath(nil,&size)
    var buffer = [CChar](repeating:0,count:Int(size))
    _ = _NSGetExecutablePath(&buffer,&size)
    return URL(fileURLWithPath:String(cString:buffer)).standardizedFileURL.resolvingSymlinksInPath().deletingLastPathComponent()
}()
let assets = macDir.deletingLastPathComponent().appendingPathComponent("Resources")
let now: () -> Int = { Int(Date().timeIntervalSince1970) }

func signingRequirement(_ url: URL) throws -> String {
    var code: SecStaticCode?
    var info: CFDictionary?
    try require(SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, "无法识别签名文件")
    guard let code, SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let hash = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data else { throw Failure("缺少程序签名") }
    return "cdhash H\"" + hash.map { String(format: "%02x", $0) }.joined() + "\""
}

@objc(KPChannel) protocol KPChannel {
    func exchange(_ data: Data, reply: @escaping (Data) -> Void)
}
@objc(KPProgress) protocol KPProgress {
    func emit(_ data: Data, reply: @escaping () -> Void)
}
private final class ProgressReceiver: NSObject, KPProgress {
    let receive: (Object) -> Void
    init(_ receive: @escaping (Object) -> Void) { self.receive = receive }
    func emit(_ data: Data, reply: @escaping () -> Void) {
        if let value = try? decode(data) { receive(value) }
        reply()
    }
}
func failure(_ error: Error) -> Object {
    let known = error as? Failure
    return ["error":known?.message ?? "操作失败","code":known?.code ?? "operation_failed"]
}
func rpc(_ message: Object, admin: Bool = false, progress: ((Object) -> Void)? = nil) throws -> Object {
    let c = NSXPCConnection(machServiceName: label + (admin ? ".admin" : ".public"))
    c.remoteObjectInterface = NSXPCInterface(with: KPChannel.self)
    c.setCodeSigningRequirement(try signingRequirement(macDir.appendingPathComponent("keyportd")))
    var message = message
    if let progress {
        c.exportedInterface = NSXPCInterface(with:KPProgress.self)
        c.exportedObject = ProgressReceiver(progress)
        message["progress"] = true
    }
    let done = DispatchSemaphore(value: 0)
    c.invalidationHandler = { done.signal() }
    c.interruptionHandler = { done.signal() }
    c.resume()
    defer { c.invalidate() }
    var data: Data?
    guard let remote = c.remoteObjectProxyWithErrorHandler({ _ in done.signal() }) as? KPChannel else { throw Failure("后台连接失败") }
    remote.exchange(try bytes(message)) { data = $0; done.signal() }
    let fast = ["list","describe","result","overview"].contains(message["action"] as? String ?? "")
    guard done.wait(timeout: .now() + (fast ? 5 : 100)) == .success, let data else {
        throw Failure("后台服务未就绪，或调用方签名未获授权",code:"gateway_unavailable")
    }
    let result = try decode(data)
    if let message = result["error"] as? String { throw Failure(message,code:result["code"] as? String ?? "operation_failed") }
    return result
}
