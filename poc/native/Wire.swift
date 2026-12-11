import Foundation
import Security
import CryptoKit
import MachO
import ServiceManagement

typealias Object = [String: Any]
let controlMessageLimit = 32 * 1024
let invokeMessageLimit = 1024 * 1024
let resourceArchiveLimit = 8 * 1024 * 1024
let detailedHistoryDays = 90
let approvalLifetime = 24 * 3600

func checkMessageSize(_ count: Int, action: String) throws {
    let maximum: Int
    switch action {
    case "invoke": maximum = invokeMessageLimit
    case "inspectResourceArchive","importResourceArchive": maximum = resourceArchiveLimit + controlMessageLimit
    default: maximum = controlMessageLimit
    }
    guard count <= maximum else {
        throw Failure("请求超出消息体积上限",code:"request_too_large")
    }
}

struct Failure: Error {
    let message: String
    let code: String
    let registration: GatewayRegistration?
    let receiptID: String?
    let details: Object?
    #if KEYPORT_DESKTOP_RECOVERY
    let transportRejected: Bool
    init(_ message: String, code: String = "operation_failed", registration: GatewayRegistration? = nil,
         transportRejected: Bool = false, receiptID: String? = nil, details: Object? = nil) {
        self.message = message
        self.code = code
        self.registration = registration
        self.transportRejected = transportRejected
        self.receiptID = receiptID
        self.details = details
    }
    #else
    init(_ message: String, code: String = "operation_failed", registration: GatewayRegistration? = nil,
         receiptID: String? = nil, details: Object? = nil) {
        self.message = message
        self.code = code
        self.registration = registration
        self.receiptID = receiptID
        self.details = details
    }
    #endif
}
func require(_ value: Bool, _ message: String) throws { if !value { throw Failure(message) } }
func bytes(_ object: Any, fragments: Bool = false) throws -> Data {
    var options: JSONSerialization.WritingOptions = [.sortedKeys,.withoutEscapingSlashes]
    if fragments { options.insert(.fragmentsAllowed) }
    return try JSONSerialization.data(withJSONObject:object,options:options)
}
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
let provisionNotification = Notification.Name(label + ".provision")
let projectNotification = Notification.Name(label + ".projectsChanged")

enum GatewayRegistration: String {
    case notRegistered = "not_registered"
    case requiresApproval = "approval_required"
    case registered
    case notFound = "component_missing"
    case notDiscovered = "not_discovered"
    case unknown

    static let stableJob = label + ".launcher"
    static var legacyService: SMAppService { .agent(plistName:label + ".plist") }
    static var usesStableJob: Bool {
        FileManager.default.fileExists(atPath:agentDirectory.appendingPathComponent(stableJob + ".plist").path)
    }
    private static var agentDirectory: URL {
        macDir.deletingLastPathComponent().appendingPathComponent("Library/LaunchAgents")
    }
    static var jobLabel: String { usesStableJob ? stableJob : label }
    static var jobProgram: String { "Contents/MacOS/" + (usesStableJob ? "keyport-launcher" : "keyportd") }
    static var service: SMAppService { .agent(plistName:jobLabel + ".plist") }
    static var current: Self {
        let plist = agentDirectory.appendingPathComponent(jobLabel + ".plist")
        guard FileManager.default.isReadableFile(atPath:plist.path),
              FileManager.default.isExecutableFile(atPath:macDir.appendingPathComponent("keyportd").path) else { return .notFound }
        let registration = Self(service.status)
        if usesStableJob, registration == .notRegistered || registration == .notDiscovered,
           Self(legacyService.status) == .requiresApproval {
            return .requiresApproval
        }
        return registration
    }
    init(_ status: SMAppService.Status) {
        switch status {
        case .notRegistered: self = .notRegistered
        case .requiresApproval: self = .requiresApproval
        case .enabled: self = .registered
        case .notFound: self = .notDiscovered
        @unknown default: self = .unknown
        }
    }
    var summary: String {
        switch self {
        case .notRegistered: return "后台服务未启用"
        case .requiresApproval: return "后台服务待系统允许"
        case .registered: return "后台已启用，等待连接"
        case .notFound: return "后台组件不可用"
        case .notDiscovered: return "系统尚未识别后台服务"
        case .unknown: return "后台服务暂不可用"
        }
    }
    var connectionFailure: Failure {
        let recovery: String
        switch self {
        case .notRegistered, .notDiscovered: recovery = "请在 KeyPort 中启用后台服务。"
        case .requiresApproval: recovery = "请在系统设置的「登录项与扩展」中允许 KeyPort。"
        case .registered: recovery = "请打开 KeyPort 并重新连接。"
        case .notFound: recovery = "请从完整的 KeyPort 应用包运行。"
        case .unknown: recovery = "请打开 KeyPort 检查后台服务。"
        }
        return Failure(summary + "。" + recovery,code:"gateway_unavailable",registration:self)
    }
}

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
    var result: Object = ["error":known?.message ?? "操作失败","code":known?.code ?? "operation_failed"]
    result["registration"] = known?.registration?.rawValue
    result["receiptID"] = known?.receiptID
    result["details"] = known?.details
    if let code = known?.code { result["stage"] = diagnosticStage(code) }
    return result
}
func diagnosticStage(_ code: String) -> String {
    if code.hasPrefix("gateway_") || code == "caller_disconnected" { return "gateway" }
    if code.hasPrefix("keychain_") || code == "credential_required" { return "keychain" }
    if code.hasPrefix("upstream_") || code == "credential_echo" || code.hasPrefix("asset_") { return "upstream" }
    if code.hasPrefix("client_") { return "client" }
    if code.contains("quota") || code.hasPrefix("authorization_") || code.hasPrefix("token_") { return "policy" }
    return "request"
}
func upstreamHTTPFailure(_ status: Int) -> Failure {
    switch status {
    case 401,403: return Failure("上游拒绝凭证，请核对 API Key 和服务站点（HTTP \(status)）",code:"upstream_auth")
    case 429: return Failure("上游暂时限制调用，请稍后重试（HTTP 429）",code:"upstream_rate_limit")
    default: return Failure("上游 HTTP " + String(status),code:"upstream_http")
    }
}
func rpc(_ message: Object, admin: Bool = false, progress: ((Object) -> Void)? = nil) throws -> Object {
    #if KEYPORT_STABLE_VAULT
    let authorization = try VaultAuthorization.load()
    let requirement = VaultAuthorization.requirement(authorization.gateway)
    #else
    guard let requirement = try? signingRequirement(macDir.appendingPathComponent("keyportd")) else {
        throw GatewayRegistration.notFound.connectionFailure
    }
    #endif
    let c = NSXPCConnection(machServiceName: label + (admin ? ".admin" : ".public"))
    c.remoteObjectInterface = NSXPCInterface(with: KPChannel.self)
    c.setCodeSigningRequirement(requirement)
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
    guard let remote = c.remoteObjectProxyWithErrorHandler({ _ in done.signal() }) as? KPChannel else {
        throw GatewayRegistration.current.connectionFailure
    }
    let payload = try bytes(message)
    try checkMessageSize(payload.count,action:message["action"] as? String ?? "")
    remote.exchange(payload) { data = $0; done.signal() }
    let fast = ["list","describe","result","calls","callStatus","refreshCall","generationDashboard","projectAssetPage","diagnosticReport","overview","usageDashboard","prepareForUpdate","cancelUpdatePreparation",
                "provisionSpec","provisionCapabilities","provisionValidate","provisionSubmit","provisionRevise","provisionStatus","provisionCancel","provisionQueue"]
        .contains(message["action"] as? String ?? "")
    let action = message["action"] as? String
    let timeout = fast ? 5 : action == "gatewayHealth" ? 2 : action == "invoke" ? 330 : action == "doctor" ? 8 : 100
    #if KEYPORT_DESKTOP_RECOVERY
    let completed = done.wait(timeout: .now() + .seconds(timeout)) == .success
    guard completed, let data else {
        let unavailable = GatewayRegistration.current.connectionFailure
        throw Failure(unavailable.message,code:unavailable.code,registration:unavailable.registration,
                      transportRejected:completed)
    }
    #else
    guard done.wait(timeout: .now() + .seconds(timeout)) == .success, let data else {
        throw GatewayRegistration.current.connectionFailure
    }
    #endif
    let result = try decode(data)
    if let message = result["error"] as? String {
        let registration = (result["registration"] as? String).flatMap(GatewayRegistration.init(rawValue:))
        throw Failure(message,code:result["code"] as? String ?? "operation_failed",registration:registration,
                      receiptID:result["receiptID"] as? String,details:result["details"] as? Object)
    }
    return result
}
