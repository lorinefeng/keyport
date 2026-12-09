import Foundation
import Darwin

final class GrantCancellation {
    private let lock = NSLock()
    private var revocations = [String:Int]()
    private var preparing = [String:Process]()

    func request(_ id: String) {
        lock.lock()
        defer { lock.unlock() }
        revocations[id,default:0] += 1
        if let process = preparing[id], process.isRunning { kill(process.processIdentifier,SIGKILL) }
    }
    func acknowledge(_ id: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let count = revocations[id] else { return }
        revocations[id] = count > 1 ? count - 1 : nil
    }
    func start(_ process: Process, for id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try check(id)
        try process.run()
        preparing[id] = process
    }
    func beginOutbound(_ id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try check(id)
        preparing.removeValue(forKey:id)
    }
    func verify(_ id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try check(id)
    }
    #if KEYPORT_BOUNDARY_TEST
    func isPreparing(_ id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return preparing[id] != nil
    }
    #endif
    func end(_ id: String) {
        lock.lock()
        preparing.removeValue(forKey:id)
        lock.unlock()
    }
    private func check(_ id: String) throws {
        if revocations[id] != nil { throw Failure("授权已撤销",code:"authorization_revoked") }
    }
}

extension Engine {
    func runtimeHash() throws -> String {
        // Homebrew 的 node 可执行文件可能只是一个链接到 libnode 的小启动器。
        let p = Process(), pipe = Pipe()
        p.executableURL = runtime
        p.arguments = ["--permission","--no-addons","-e","console.log(JSON.stringify(process.report.getReport().sharedObjects))"]
        p.environment = [:]
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        try p.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0, let libs = try JSONSerialization.jsonObject(with:output) as? [String], !libs.isEmpty else {
            throw Failure("Node 运行时或权限模式不可用")
        }
        let external = Set(libs.filter { !$0.hasPrefix("/usr/lib/") && !$0.hasPrefix("/System/") } + [runtime.path])
        var manifest: Object = ["macOS":ProcessInfo.processInfo.operatingSystemVersionString]
        for path in external.sorted() {
            try require(path.hasPrefix("/"), "运行库路径无效")
            manifest[path] = digest(try Data(contentsOf:URL(fileURLWithPath:path),options:.mappedIfSafe))
        }
        return digest(try bytes(manifest))
    }

    func approve(_ m: Object) throws -> Object {
        let id = try field(m,"id")
        guard let p = try db.get("pending",id) else { throw Failure("提案不存在") }
        let r = try resource(field(p,"uri")), op = try field(p,"operation"), input = p["input"] as? Object ?? [:]
        try require(now() - (p["created"] as? Int ?? 0) < approvalLifetime, "提案已过期")
        try require(p["resourceHash"] as? String == digest(bytes(r)), "资源版本发生变化，请重新申请")
        if p["kind"] as? String == "invoke" {
            try db.remove("pending",id)
            let receipt = p["receiptID"] as? String
            do {
                let projectID = try receipt.flatMap { try db.get(callReceiptKind,$0)?["projectID"] as? String }
                let call = try prepareAudited(r,op,input,paid:false,requestID:receipt,projectID:projectID)
                if let receipt { try markReceiptSending(receipt) }
                var value = try call.run()
                if let receipt { value = try finishReceipt(receipt,.success(value)) }
                try db.put("result",id,["state":"done","result":value])
                return ["state":"done"]
            } catch {
                try db.put("result",id,["state":"failed"])
                if let receipt { _ = try? finishReceipt(receipt,.failure(error)) }
                throw error
            }
        }
        let paid = op == "createVideo"
        if paid { try require(m["quoteConfirmed"] as? Bool == true, "请先核实账户区域、现有余额及含税总价不超过 1 美元") }
        try require(try field(p,"runtime") == runtimeHash(), "Node 已更新，请重新提交")
        var grant = p
        grant["binding"] = digest(try bytes(r))
        grant["expires"] = now() + 86400
        grant["paid"] = paid
        grant["maxCalls"] = paid || r["provider"] as? String == "custom" ? 1 : (op == "getVideo" ? 120 : 30)
        // 审批的代码、参数和端点均由钥匙串中的摘要绑定。
        try vault.add("grant-" + id,Data(digest(try bytes(grant)).utf8))
        do {
            try db.transaction {
                try db.put("grant",id,grant,insertOnly:true)
                try db.remove("pending",id)
                try db.put("schedule",id,["due":now() + 8])
            }
        } catch { vault.remove("grant-" + id); throw error }
        return ["state":"scheduled","delaySeconds":8]
    }
    func reconcileFailedSubmission(_ g: Object, userInitiated: Bool = false) throws {
        let id = try field(g,"id"), uri = try field(g,"uri")
        guard g["operation"] as? String == "createVideo", g["paid"] as? Bool == true else { return }
        let previous = try db.get("reconciliation",id)
        let due = previous?["nextQuery"] as? Int
        let expires = g["expires"] as? Int ?? 0
        if !userInitiated {
            if let due { guard due <= now() else { return } }
            else {
                guard previous == nil, expires > now(), try db.get("task",uri) == nil,
                      try db.get("result",id)?["state"] as? String == "failed" else { return }
            }
        }
        do {
            try require(expires > now(),"原授权已到期")
            try require(try vault.read("grant-" + id) == Data(digest(try bytes(g)).utf8),"新版网关无法核验原授权")
            let r = try resource(uri)
            try require(r["provider"] as? String == "vidu","原授权类型不符")
            let video = try audited(r,"getVideo",[:],paid:false)
            let state = try field(video,"state")
            let count = userInitiated ? 1 : (previous?["queries"] as? Int ?? 0) + 1
            var progress: Object = ["queries":count,"state":state]
            if ["created","queueing","processing"].contains(state) {
                try require(count < 120 && now() + 30 < expires,"本轮只读查询已达时限，保留原任务")
                progress["nextQuery"] = now() + 30
            }
            try db.transaction {
                try db.put("reconciliation",id,progress)
                try db.put("result",id,["state":"done","result":video])
            }
        } catch {
            try db.transaction {
                try db.put("reconciliation",id,["state":"unresolved"])
                try db.put("result",id,["state":"unresolved","reason":failure(error)["error"] ?? "只读核对失败"])
            }
        }
    }
    func tick() throws {
        let currentTime = now()
        if nextHistoryMaintenance <= currentTime {
            try db.compactHistory(before:currentTime - detailedHistoryDays * 86400)
            nextHistoryMaintenance = currentTime + 3600
        }
        try finalizeRetiredResources()
        try pruneProvisioning()
        for p in try db.all("pending") where currentTime - (p["created"] as? Int ?? 0) >= approvalLifetime {
            if let receipt = p["receiptID"] as? String {
                _ = try? finishReceipt(receipt,.failure(Failure("等待批准已过期",code:"approval_expired")))
            }
            try db.remove("pending",field(p,"id"))
        }
        for grant in try db.all("grant") {
            try reconcileFailedSubmission(grant)
            let id = try field(grant,"id")
            if let s = try db.get("schedule",id), (s["due"] as? Int ?? Int.max) <= now() {
                try db.remove("schedule",id)
                do { _ = try runGrant(id) }
                catch { try db.put("result",id,["state":"failed","reason":failure(error)["error"] ?? "执行失败"]) }
            }
        }
    }
    func runGrant(_ id: String) throws -> Object {
        guard let g = try db.get("grant",id) else { throw Failure("授权已撤销") }
        try require(try vault.read("grant-" + id) == Data(digest(try bytes(g)).utf8), "授权完整性检查失败")
        try require((g["expires"] as? Int ?? 0) > now(), "授权已过期")
        let r = try resource(field(g,"uri")), source = try field(g,"source")
        let op = try field(g,"operation"), input = g["input"] as? Object ?? [:]
        try require(try field(g,"binding") == digest(bytes(r)), "资源版本发生变化")
        try require(try field(g,"runtime") == runtimeHash() && field(g,"sha256") == digest(Data(source.utf8)), "程序版本发生变化")
        let used = try db.get("usage",id)?["used"] as? Int ?? 0
        try require(used < (g["maxCalls"] as? Int ?? 1),"调用次数额度已用尽")
        let process = Process(), incoming = Pipe(), outgoing = Pipe()
        process.executableURL = runtime
        process.arguments = ["--permission","--no-addons","--no-global-search-paths","--input-type=module","--eval",source]
        process.environment = [:]
        process.currentDirectoryURL = URL(fileURLWithPath:"/var/empty")
        process.standardInput = incoming; process.standardOutput = outgoing; process.standardError = FileHandle.nullDevice
        try grantCancellation.start(process,for:id)
        let timer = DispatchSource.makeTimerSource(queue:.global())
        timer.schedule(deadline:.now() + 45)
        timer.setEventHandler { if process.isRunning { kill(process.processIdentifier,SIGKILL) } }
        timer.resume()
        defer {
            grantCancellation.end(id)
            timer.cancel()
            if process.isRunning { kill(process.processIdentifier,SIGKILL) }
            try? incoming.fileHandleForWriting.close()
            try? outgoing.fileHandleForReading.close()
        }
        var buffer = Data()
        while !buffer.contains(10) {
            let part = outgoing.fileHandleForReading.availableData
            if part.isEmpty { try grantCancellation.verify(id) }
            try require(!part.isEmpty && buffer.count + part.count <= 8192, "程序未发出有效请求")
            buffer.append(part)
        }
        let claim = try decode(Data(buffer.prefix(while: { $0 != 10 })))
        try require(try field(claim,"operation") == op && bytes(claim["input"] ?? [:]) == bytes(input), "程序请求超出批准范围")
        try grantCancellation.beginOutbound(id)
        try db.put("usage",id,["used":used + 1])
        let result = try runGrantedOperation(r,op,input,grant:g)
        try db.transaction {
            try db.put("result",id,["state":"done","result":result])
            if op == "createVideo", result["state"] as? String == "submitted" {
                try db.put("reconciliation",id,["queries":0,"nextQuery":now()+30])
            }
        }
        try incoming.fileHandleForWriting.write(contentsOf:try bytes(result) + Data([10]))
        try incoming.fileHandleForWriting.close()
        process.waitUntilExit()
        try require(process.terminationStatus == 0,"上游已返回，业务程序未正常退出")
        if op == "getVideo", let state = result["state"] as? String,
           ["created","queueing","processing"].contains(state), now() < (g["expires"] as? Int ?? 0) - 30 {
            try db.put("schedule",id,["due":now() + 30])
        }
        return ["state":"done","result":result]
    }

    private func runGrantedOperation(_ resource: Object,_ operation: String,_ input: Object,grant: Object) throws -> Object {
        let paid = grant["paid"] as? Bool == true
        guard let projectID = grant["projectID"] as? String, (try? db.project(projectID)) != nil else {
            return try audited(resource,operation,input,paid:paid)
        }
        let message: Object = ["uri":try field(resource,"uri"),"operation":operation,"input":input,"projectID":projectID,"client":"CLI"]
        switch try beginReceipt(message) {
        case .existing(let receipt): return receipt
        case .queued(let receipt):
            let result = Result {
                let call = try prepareAudited(resource,operation,input,paid:paid,requestID:receipt,projectID:projectID)
                try markReceiptSending(receipt)
                return try call.run()
            }
            return try finishReceipt(receipt,result)
        }
    }
}
