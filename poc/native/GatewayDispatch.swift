import Foundation

final class GatewayDispatch {
    typealias Reply = (Result<Object,Error>) -> Void

    private struct Request {
        let message: Object
        let uri: String
        let deadline: DispatchTime
        let callerConnected: () -> Bool
        let progress: (Object) -> Void
        let reply: Reply
    }

    private let engine: Engine
    private let wakeDesktop: () -> Void
    private let network = DispatchQueue(label:"org.keyport.outbound")
    private var waiting = [Request]()
    private var active = false
    private var timerWorkDue = false
    private var updateUntil: DispatchTime?

    private var preparingUpdate: Bool { updateUntil.map { $0 > .now() } ?? false }

    init(_ engine: Engine,wakeDesktop: @escaping () -> Void = {}) {
        self.engine = engine
        self.wakeDesktop = wakeDesktop
    }

    func submit(_ message: Object, admin: Bool, callerConnected: @escaping () -> Bool = { true },
                progress: @escaping (Object) -> Void = { _ in },
                reply: @escaping Reply) {
        let revoking = admin && message["action"] as? String == "revoke" ? message["id"] as? String : nil
        if let revoking { engine.grantCancellation.request(revoking) }
        engine.queue.async { [self] in
            defer { if let revoking { engine.grantCancellation.acknowledge(revoking) } }
            let action = message["action"] as? String ?? ""
            if admin && action == "prepareForUpdate" {
                guard callerConnected(), !active, waiting.isEmpty else {
                    reply(.failure(Failure("网关正在处理调用，请稍后重试更新",code:"gateway_busy")))
                    return
                }
                updateUntil = .now() + .seconds(30)
                reply(.success(["state":"ready_for_update"]))
                return
            }
            if admin && action == "updateReadiness" {
                reply(.success(["idle":!active && waiting.isEmpty]))
                return
            }
            if admin && action == "cancelUpdatePreparation" {
                updateUntil = nil
                reply(.success(["state":"resumed"]))
                return
            }
            if preparingUpdate && !["list","describe","overview","result"].contains(action) {
                reply(.failure(Failure("KeyPort 正在安装更新，请稍后重试",code:"gateway_updating")))
                return
            }
            #if KEYPORT_RESOURCE_TRIAL
            if admin, message["action"] as? String == "testQueueCount" {
                reply(.success(["queued":waiting.count]))
                return
            }
            #endif
            if message["action"] as? String == "invoke" {
                guard waiting.count < 16 else {
                    reply(.failure(Failure("网关调用队列已满，请稍后重试",code:"gateway_busy")))
                    return
                }
                waiting.append(Request(message:message,uri:message["uri"] as? String ?? "",
                                       deadline:.now() + .seconds(15),callerConnected:callerConnected,progress:progress,reply:reply))
                advance()
                return
            }
            if admin && message["action"] as? String == "restoreCredentialAccess" && !callerConnected() {
                reply(.failure(Failure("桌面已断开，请重新发起钥匙串恢复",code:"caller_disconnected")))
                return
            }
            let result = Result {
                var answer = try engine.handle(message,admin:admin,progress:progress)
                if answer.removeValue(forKey:"_wakeDesktop") as? Bool == true { wakeDesktop() }
                return answer
            }
            if admin, case .success(let answer) = result {
                switch message["action"] as? String {
                case "retire":
                    discard(uri:message["uri"] as? String,reason:"资源已停用",code:"resource_not_found")
                case "access" where message["enabled"] as? Bool != true:
                    discard(uri:message["uri"] as? String,reason:"资源授权已撤销",code:"authorization_revoked")
                case "access":
                    discard(uri:message["uri"] as? String,reason:"资源授权已更新，请重新发起调用",code:"authorization_changed")
                case "editResource" where answer["configurationChanged"] as? Bool == true, "replace":
                    discard(uri:answer["uri"] as? String,reason:"资源凭证已更新，请重新发起调用",code:"resource_changed")
                default: break
                }
            }
            reply(result)
        }
    }

    private func discard(uri: String?, reason: String, code: String) {
        guard let uri, !uri.isEmpty else { return }
        let discarded = waiting.filter { $0.uri == uri }
        waiting.removeAll { $0.uri == uri }
        for request in discarded { request.reply(.failure(Failure(reason,code:code))) }
    }

    private func advance() {
        guard !active && !preparingUpdate else { return }
        if timerWorkDue {
            timerWorkDue = false
            try? engine.tick()
        }
        guard !waiting.isEmpty else { return }
        let request = waiting.removeFirst()
        active = true
        do {
            guard request.callerConnected() else {
                throw Failure("调用方已断开连接",code:"caller_disconnected")
            }
            guard request.deadline > .now() else {
                throw Failure("网关等待上游超时，请重新发起调用",code:"gateway_busy")
            }
            switch try engine.invocation(request.message,progress:request.progress) {
            case .answer(let value):
                finish(request,.success(value))
            case .call(let call) where call.execution.background:
                network.async { [self] in
                    let result = Result { try call.execution.perform() }
                    engine.queue.async { [self] in finish(request,Result { try call.record(result) }) }
                }
            case .call(let call):
                finish(request,Result { try call.run() })
            }
        } catch {
            finish(request,.failure(error))
        }
    }

    private func finish(_ request: Request, _ result: Result<Object,Error>) {
        request.reply(result)
        active = false
        // 让已到达的管理命令先于下一项待执行请求处理。
        engine.queue.async { [self] in advance() }
    }

    // 定时器使用同一个决策队列，保持既有视频任务恢复的单线程语义。
    func tick() {
        timerWorkDue = true
        advance()
    }
}
