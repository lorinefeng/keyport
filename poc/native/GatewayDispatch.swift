import Foundation

final class GatewayDispatch {
    typealias Reply = (Result<Object,Error>) -> Void

    private struct Request {
        let message: Object
        let uri: String
        let receiptID: String
        let deadline: DispatchTime
        let callerConnected: () -> Bool
        let progress: (Object) -> Void
        let reply: Reply
    }

    private let engine: Engine
    private let wakeDesktop: () -> Void
    private let projectChanged: () -> Void
    private let network = DispatchQueue(label:"org.keyport.outbound",attributes:.concurrent)
    private let receipts = DispatchQueue(label:"org.keyport.receipts")
    private let receiptReader: Store
    private var activeConnectionTests = 0
    private var syncingPrices = false
    private var waiting = [Request]()
    private var activeByResource: [String:Int] = [:]
    private var checkingTasks = Set<String>()
    private let globalLimit = 12
    private let resourceLimit: Int
    private var timerWorkDue = false
    private var updateUntil: DispatchTime?

    private var preparingUpdate: Bool { updateUntil.map { $0 > .now() } ?? false }
    private var activeCount: Int { activeByResource.values.reduce(0,+) }
    private var idle: Bool { activeByResource.isEmpty && waiting.isEmpty }

    init(_ engine: Engine,resourceLimit: Int = 4,wakeDesktop: @escaping () -> Void = {},
         projectChanged: @escaping () -> Void = {}) throws {
        self.engine = engine
        receiptReader = try Store(engine.root,readOnly:true)
        self.resourceLimit = resourceLimit
        self.wakeDesktop = wakeDesktop
        self.projectChanged = projectChanged
    }

    func submit(_ message: Object, admin: Bool, callerConnected: @escaping () -> Bool = { true },
                progress: @escaping (Object) -> Void = { _ in },
                reply: @escaping Reply) {
        let action = message["action"] as? String ?? ""
        if admin && action == "gatewayHealth" {
            reply(.success(["connected":true]))
            return
        }
        if action == "calls" || action == "callStatus" {
            receipts.async { [receiptReader] in
                reply(Result {
                    try action == "calls" ? receiptReader.listReceipts(message) : receiptReader.readReceipt(message)
                })
            }
            return
        }
        if admin && action == "generationDashboard" {
            receipts.async { [receiptReader] in reply(Result { try receiptReader.generationDashboard(message) }) }
            return
        }
        if admin && action == "projectAssetPage" {
            receipts.async { [receiptReader] in reply(Result { try receiptReader.projectAssetPage(message) }) }
            return
        }
        if admin && action == "projectFinancials" {
            receipts.async { [receiptReader] in reply(Result { try receiptReader.projectFinancials(message) }) }
            return
        }
        let revoking = admin && action == "revoke" ? message["id"] as? String : nil
        if let revoking { engine.grantCancellation.request(revoking) }
        engine.queue.async { [self] in
            defer { if let revoking { engine.grantCancellation.acknowledge(revoking) } }
            if admin && action == "syncModelPrices" {
                guard !syncingPrices else { reply(.failure(Failure("正在同步公开价格",code:"pricing_sync_active"))); return }
                syncingPrices = true
                network.async { [self] in
                    let result = Result { try fetchPublicModelRates() }
                    engine.queue.async { [self] in
                        syncingPrices = false
                        reply(Result { ["count":try engine.db.savePublicRates(result.get())] })
                    }
                }
                return
            }
            if admin && action == "prepareForUpdate" {
                guard callerConnected(), idle else {
                    reply(.failure(Failure("网关正在处理调用，请稍后重试更新",code:"gateway_busy")))
                    return
                }
                updateUntil = .now() + .seconds(30)
                reply(.success(["state":"ready_for_update"]))
                return
            }
            if admin && action == "updateReadiness" {
                reply(.success(["idle":idle]))
                return
            }
            if admin && action == "cancelUpdatePreparation" {
                updateUntil = nil
                reply(.success(["state":"resumed"]))
                return
            }
            if preparingUpdate && !["list","describe","overview","result","calls","callStatus"].contains(action) {
                reply(.failure(Failure("KeyPort 正在安装更新，请稍后重试",code:"gateway_updating")))
                return
            }
            #if KEYPORT_RESOURCE_TRIAL
            if admin, message["action"] as? String == "testQueueCount" {
                reply(.success(["queued":waiting.count,"resourceLimit":resourceLimit]))
                return
            }
            #endif
            if admin && (action == "testConnection" || action == "modelList") {
                guard activeConnectionTests < 4 else {
                    reply(.failure(Failure("连接测试较多，请稍后再试",code:"gateway_busy")))
                    return
                }
                do {
                    let test = action == "testConnection" ? try engine.prepareConnectionTest(message) : try engine.prepareModelList(message)
                    activeConnectionTests += 1
                    network.async { [self] in
                        let result = Result { try test() }
                        engine.queue.async { [self] in
                            activeConnectionTests -= 1
                            reply(result)
                        }
                    }
                } catch { reply(.failure(error)) }
                return
            }
            if message["action"] as? String == "invoke" {
                do {
                    switch try engine.beginReceipt(message) {
                    case .existing(let receipt): reply(.success(receipt))
                    case .queued(let id):
                        guard waiting.count < 48 else {
                            let error = Failure("网关调用队列已满，请稍后重试",code:"gateway_busy")
                            reply(Result { try engine.finishReceipt(id,.failure(error)) })
                            return
                        }
                        var tracked = message
                        tracked["_receiptID"] = id
                        waiting.append(Request(message:tracked,uri:try field(message,"uri"),receiptID:id,
                                               deadline:.now() + .seconds(15),callerConnected:callerConnected,progress:progress,reply:reply))
                        advance()
                    }
                } catch {
                    reply(.failure(error))
                }
                return
            }
            if action == "doctor", message["uri"] == nil || message["uri"] as? String == demoURI {
                guard activeCount < globalLimit, activeByResource[demoURI,default:0] < resourceLimit else {
                    reply(.failure(Failure("网关正在处理调用，请稍后重试",code:"gateway_busy")))
                    return
                }
                do {
                    let check = try engine.prepareDoctor()
                    activeByResource[demoURI,default:0] += 1
                    network.async { [self] in
                        let result = Result { try check.perform() }
                        engine.queue.async { [self] in
                            releaseSlot(demoURI)
                            reply(result)
                            advance()
                        }
                    }
                } catch { reply(.failure(error)) }
                return
            }
            if admin && message["action"] as? String == "restoreCredentialAccess" && !callerConnected() {
                reply(.failure(Failure("桌面已断开，请重新发起钥匙串恢复",code:"caller_disconnected")))
                return
            }
            let result = Result {
                var answer = try engine.handle(message,admin:admin,progress:progress)
                let newDraft = answer.removeValue(forKey:"_wakeDesktop") as? Bool == true
                if newDraft || (action == "propose" && answer["state"] as? String == "awaiting_approval") { wakeDesktop() }
                if ["projectCreate","projectBind","projectAssign","projectDelete","projectRestore"].contains(action) { projectChanged() }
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
        for request in discarded { complete(request,.failure(Failure(reason,code:code))) }
    }

    private func advance() {
        guard !preparingUpdate else { return }
        let now = DispatchTime.now()
        let expired = waiting.filter { $0.deadline <= now }
        waiting.removeAll { $0.deadline <= now }
        for request in expired {
            complete(request,.failure(Failure("网关等待上游超时，请重新发起调用",code:"gateway_busy")))
        }
        // 旧版视频恢复可能执行同步的上游查询，仅在网关空闲时运行。
        if timerWorkDue && activeByResource.isEmpty {
            timerWorkDue = false
            try? engine.tick()
        }
        guard activeCount < globalLimit,
              let index = waiting.firstIndex(where:{ activeByResource[$0.uri,default:0] < resourceLimit }) else { return }
        let request = waiting.remove(at:index)
        activeByResource[request.uri,default:0] += 1
        do {
            guard request.callerConnected() else {
                throw Failure("调用方已断开连接",code:"caller_disconnected")
            }
            guard request.deadline > .now() else {
                throw Failure("网关等待上游超时，请重新发起调用",code:"gateway_busy")
            }
            switch try engine.invocation(request.message,progress:{ [self] value in
                if let received = value["bytesReceived"] as? Int {
                    engine.queue.async { [self] in
                        try? engine.recordMediaProgress(request.receiptID,bytes:received)
                    }
                } else { request.progress(value) }
            }) {
            case .answer(let value):
                finish(request,.success(value))
            case .call(let call) where call.execution.background:
                try engine.markReceiptSending(request.receiptID)
                network.async { [self] in
                    let result = Result { try call.execution.perform() }
                    engine.queue.async { [self] in finish(request,Result { try call.record(result) }) }
                }
                engine.queue.async { [self] in advance() }
            case .call(let call):
                try engine.markReceiptSending(request.receiptID)
                finish(request,Result { try call.run() })
            }
        } catch {
            finish(request,.failure(error))
        }
    }

    private func finish(_ request: Request, _ result: Result<Object,Error>) {
        complete(request,result)
        releaseSlot(request.uri)
        // 让已到达的管理命令先于下一项待执行请求处理。
        engine.queue.async { [self] in advance() }
    }

    private func releaseSlot(_ uri: String) {
        let remaining = activeByResource[uri,default:1] - 1
        activeByResource[uri] = remaining > 0 ? remaining : nil
    }

    private func checkDueTasks() {
        guard !preparingUpdate, waiting.isEmpty, checkingTasks.count < 2,
              let due = try? engine.db.tasksDue(at:now()) else { return }
        for row in due {
            guard checkingTasks.count < 2, activeCount < globalLimit else { break }
            guard let id = row["receiptID"] as? String, let uri = row["uri"] as? String,
                  !checkingTasks.contains(id), activeByResource[uri,default:0] < resourceLimit else { continue }
            guard (row["trackUntil"] as? Int ?? 0) > now() else {
                try? engine.expireTaskTracking(row)
                continue
            }
            do {
                let query = try engine.prepareTaskQuery(row) { [self] value in
                    if let bytes = value["bytesReceived"] as? Int {
                        engine.queue.async { [self] in try? engine.recordMediaProgress(id,bytes:bytes) }
                    }
                }
                checkingTasks.insert(id)
                activeByResource[uri,default:0] += 1
                network.async { [self] in
                    let result = Result { try query.execution.perform() }
                    engine.queue.async { [self] in
                        try? engine.finishTaskQuery(id,Result { try query.record(result) })
                        if row["projectID"] != nil { projectChanged() }
                        checkingTasks.remove(id)
                        releaseSlot(uri)
                        advance()
                    }
                }
            } catch { try? engine.finishTaskQuery(id,.failure(error)) }
        }
    }

    private func complete(_ request: Request,_ result: Result<Object,Error>) {
        let result = Result { try engine.finishReceipt(request.receiptID,result) }
        if case .success(let receipt) = result {
            if receipt["state"] as? String == "awaiting_approval" { wakeDesktop() }
            if receipt["projectID"] != nil { projectChanged() }
        }
        request.reply(result)
    }

    // 定时器使用同一个决策队列，保持既有视频任务恢复的单线程语义。
    func tick() {
        timerWorkDue = true
        advance()
        checkDueTasks()
    }
}
