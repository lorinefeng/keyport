import Foundation

let callReceiptKind = "call-receipt"
private let taskPollInterval = 15
private let maxTaskTracking = 24 * 3600

enum ReceiptStart {
    case queued(String)
    case existing(Object)
}

private func publicReceipt(_ value: Object) -> Object {
    var result = value
    for key in ["fingerprint","taskBinding","taskContract","pollContract","pollAt","trackUntil","pollFailures","lastManualRefresh","costPlan"] {
        result[key] = nil
    }
    if canRefreshTask(value) { result["canRefreshTask"] = true }
    return result
}

private func canRefreshTask(_ row: Object) -> Bool {
    guard row["statusOperation"] is String, row["upstreamTask"] is String,
          row["trackingIssue"] as? String != "task_resource_changed" else { return false }
    let state = row["state"] as? String ?? ""
    return ["submitted","running","outcome_unknown"].contains(state) ||
        state == "succeeded" && !(row["assetErrors"] as? [String] ?? []).isEmpty
}

extension Store {
    func generationDashboard(_ input: Object) throws -> Object {
        let projectID = input["projectID"] as? String
        let snapshot = try generationReceipts(input["filter"] as? String ?? "all",projectID:projectID)
        let calls = snapshot.rows.map { receipt -> Object in
            var row = publicReceipt(receipt)
            row["canArchive"] = ["succeeded","failed","not_sent"].contains(receipt["state"] as? String ?? "")
                && receipt["pollAt"] == nil
            return row
        }
        var panel = try projectPanel()
        let covers = try projectCoverReceipts()
        panel["projectCovers"] = covers.mapValues { $0.map(publicReceipt) }
        return panel.merging(["calls":calls,"hasArchived":snapshot.archived,"hasActive":snapshot.active]) { _, new in new }
    }

    func listReceipts(_ input: Object) throws -> Object {
        ["calls":try recentCallReceipts(input["uri"] as? String).map(publicReceipt)]
    }

    func readReceipt(_ input: Object) throws -> Object {
        guard let id = UUID(uuidString:try field(input,"receiptID")),
              let row = try get(callReceiptKind,id.uuidString) else {
            throw Failure("调用回执不存在",code:"receipt_not_found")
        }
        return publicReceipt(row)
    }
}

extension Engine {
    func trashGenerationAsset(_ input: Object) throws -> Object {
        let receipt = try db.readReceipt(input)
        let path = try field(input,"file")
        let assets = receipt["assets"] as? [Object] ?? (receipt["asset"] as? Object).map { [$0] } ?? []
        let folder = root.resolvingSymlinksInPath().standardizedFileURL
            .appendingPathComponent("assets",isDirectory:true)
        let url = URL(fileURLWithPath:path).standardizedFileURL
        guard assets.contains(where:{ $0["file"] as? String == path }),
              url.path == path, url.deletingLastPathComponent().path == folder.path,
              folder.resolvingSymlinksInPath().path == folder.path,
              UUID(uuidString:url.deletingPathExtension().lastPathComponent) != nil else {
            throw Failure("只能移走由 KeyPort 保存的产物",code:"asset_not_owned")
        }
        do {
            let values = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink == false else {
                throw Failure("这个产物已移走，或文件类型已改变",code:"asset_not_available")
            }
            try FileManager.default.trashItem(at:url,resultingItemURL:nil)
        } catch let error as Failure { throw error }
        catch { throw Failure("无法移到废纸篓，请检查文件是否还在",code:"asset_trash_failed") }
        return ["message":"产物已移到废纸篓"]
    }

    func beginReceipt(_ message: Object) throws -> ReceiptStart {
        let uri = try field(message,"uri"), operation = try field(message,"operation")
        let resource = try self.resource(uri)
        guard matches(operation,#"[a-zA-Z][a-zA-Z0-9]{0,31}"#) else {
            throw Failure("操作名称无效",code:"operation_not_found")
        }
        let input = message["input"] as? Object ?? [:]
        var identity: Object = ["uri":uri,"operation":operation,"input":input]
        // Same request can be polled after a client changes working directory.
        if let explicit = message["projectID"] as? String { identity["projectID"] = explicit }
        let fingerprint = digest(try bytes(identity))
        let id: UUID
        if message["requestID"] != nil {
            guard let raw = message["requestID"] as? String, let value = UUID(uuidString:raw) else {
                throw Failure("调用请求 ID 须为 UUID",code:"invalid_request_id")
            }
            id = value
        } else { id = UUID() }
        let receiptID = id.uuidString
        if let saved = try db.get(callReceiptKind,receiptID) {
            guard saved["fingerprint"] as? String == fingerprint else {
                throw Failure("此调用请求 ID 已用于不同的参数",code:"request_id_conflict")
            }
            return .existing(publicReceipt(saved))
        }
        let reportedClient = message["client"] as? String
        let clients = ["Codex","Claude Code","OpenCode","WorkBuddy","DeepSeek Harness","MCP","CLI","桌面"]
        let client = clients.first { $0 == reportedClient } ?? "本机调用"
        let call = (descriptor(resource)["operations"] as? [Object])?.first {
            $0["name"] as? String == operation
        }
        let method = call?["method"] as? String ?? ""
        let at = now()
        var row: Object = ["receiptID":receiptID,"uri":uri,"operation":operation,
            "provider":resource["provider"] ?? "","client":client,"fingerprint":fingerprint,
            "state":"queued","method":method,"createdAt":at,"updatedAt":at]
        let project = try db.projectForCall(message)
        row["projectID"] = project?["id"]
        if let call, let task = call["task"] as? Object {
            let binding = try taskBinding(resource)
            row["taskBinding"] = binding
            row["taskContract"] = digest(try bytes(call))
            if task["kind"] as? String == "status", let pointer = task["idInput"] as? String,
               let upstreamID = ManifestTask.member(input,pointer) as? String,
               let tracked = try db.trackedTask(uri:uri,task:upstreamID,binding:binding,operation:operation) {
                row["projectID"] = tracked["projectID"]
            }
        }
        try db.transaction {
            if let project, row["projectID"] as? String == project["id"] as? String {
                try db.linkProjectResource(project,uri)
            }
            try db.put(callReceiptKind,receiptID,row,insertOnly:true)
        }
        return .queued(receiptID)
    }

    func markReceiptSending(_ id: String) throws {
        guard var row = try db.get(callReceiptKind,id) else { return }
        row["state"] = "sending"
        row["updatedAt"] = now()
        try db.put(callReceiptKind,id,row)
    }

    func recordMediaProgress(_ id: String, bytes: Int) throws {
        guard bytes > 0, var row = try db.get(callReceiptKind,id),
              ["sending","submitted","running"].contains(row["state"] as? String ?? "") else { return }
        row["bytesReceived"] = bytes
        row["updatedAt"] = now()
        try db.put(callReceiptKind,id,row)
    }

    func finishReceipt(_ id: String,_ outcome: Result<Object,Error>) throws -> Object {
        guard var row = try db.get(callReceiptKind,id) else { return try outcome.get() }
        let wasSent = row["state"] as? String == "sending"
        let readOnly = ["GET","HEAD"].contains(row["method"] as? String ?? "")
        row["updatedAt"] = now()
        switch outcome {
        case .success(var value):
            let state = value["state"] as? String
            row["state"] = state == "awaiting_approval" ? "awaiting_approval" :
                state == "submitted" ? "submitted" : state == "failed" ? "failed" : "succeeded"
            row["approvalTicket"] = value["ticket"]
            if let task = value["task"] as? String, matches(task,#"[a-zA-Z0-9._:~-]{1,256}"#) {
                row["upstreamTask"] = task
                try recordTaskOutcome(row:&row,task:task,value:value)
            }
            recordAssets(value,in:&row)
            row["charge"] = try db.get("audit",id)?["charge"]
            try db.put(callReceiptKind,id,row)
            value["receiptID"] = id
            value["projectID"] = row["projectID"]
            return value
        case .failure(let error):
            let details = failure(error)
            let code = details["code"] as? String ?? "operation_failed"
            let rejected = ["upstream_auth","upstream_rate_limit"].contains(code)
            row["state"] = !wasSent ? "not_sent" : readOnly || rejected ? "failed" : "outcome_unknown"
            row["code"] = code
            row["details"] = details["details"]
            row["retryable"] = !wasSent || readOnly
            try db.put(callReceiptKind,id,row)
            throw Failure(details["error"] as? String ?? "调用失败",code:code,receiptID:id,details:details["details"] as? Object)
        }
    }

    func recoverCallReceipts() throws {
        for var row in try db.unfinishedReceipts() {
            let wasQueued = row["state"] as? String == "queued"
            row["state"] = wasQueued ? "not_sent" : "outcome_unknown"
            row["code"] = "gateway_restarted"
            row["retryable"] = wasQueued || ["GET","HEAD"].contains(row["method"] as? String ?? "")
            row["updatedAt"] = now()
            let id = try field(row,"receiptID")
            try db.transaction {
                if var entry = try db.get("audit",id), let plan = entry["costPlan"] as? Object {
                    entry["charge"] = operationCharge(plan,state:"unknown")
                    entry["costPlan"] = nil
                    entry["status"] = "失败或结果未知"
                    row["charge"] = entry["charge"]
                    try db.put("audit",id,entry)
                }
                try db.put(callReceiptKind,id,row)
            }
        }
    }

    func diagnostics() throws -> Object {
        let rows = try db.recentCallReceipts(nil).filter {
            ["failed","not_sent","outcome_unknown"].contains($0["state"] as? String ?? "") || $0["trackingIssue"] is String
        }.prefix(20)
        let receipts: [Object] = rows.compactMap { row in
            guard let raw = row["receiptID"] as? String, let id = UUID(uuidString:raw) else { return nil }
            let code = row["trackingIssue"] as? String ?? row["code"] as? String ?? "operation_failed"
            let safeCode = matches(code,#"[a-z_]{1,64}"#) ? code : "operation_failed"
            return ["id":id.uuidString,"stage":diagnosticStage(safeCode),"code":safeCode,
                    "state":row["state"] as? String ?? "failed"]
        }
        return ["schemaVersion":1,"gateway":"connected","receipts":receipts]
    }

    func requestTaskRefresh(_ input: Object) throws -> Object {
        guard let id = UUID(uuidString:try field(input,"receiptID")),
              var row = try db.get(callReceiptKind,id.uuidString) else {
            throw Failure("调用回执不存在",code:"receipt_not_found")
        }
        guard canRefreshTask(row) else {
            throw Failure("此回执没有可继续查询的上游任务",code:"task_lookup_unavailable")
        }
        let at = now()
        if (row["lastManualRefresh"] as? Int ?? 0) + 5 <= at {
            row["lastManualRefresh"] = at
            row["pollAt"] = at
            if row["state"] as? String == "outcome_unknown" {
                row["state"] = "submitted"
                row["trackUntil"] = at + maxTaskTracking
            }
            if row["state"] as? String == "succeeded" { row["trackUntil"] = at + 120 }
            try db.put(callReceiptKind,id.uuidString,row)
        }
        return publicReceipt(row)
    }

    private func taskBinding(_ resource: Object) throws -> String {
        let fields = ["uri","origin","path","credentialRef","authKind","header","prefix"]
        return digest(try bytes(resource.filter { fields.contains($0.key) }))
    }

    private func recordTaskOutcome(row: inout Object,task: String,value: Object) throws {
        guard let binding = row["taskBinding"] as? String,
              let uri = row["uri"] as? String, let resource = try? self.resource(uri),
              binding == (try? taskBinding(resource)),
              let definitions = resource["manifestOperations"] as? [Object],
              let op = row["operation"] as? String,
              let definition = definitions.first(where:{ $0["name"] as? String == op }),
              row["taskContract"] as? String == (try? digest(bytes(definition))),
              let taskSpec = definition["task"] as? Object else { return }
        if let query = taskSpec["statusOperation"] as? String,
           let lookup = definitions.first(where:{ $0["name"] as? String == query }) {
            row["statusOperation"] = query
            row["pollContract"] = digest(try bytes(lookup))
            row["pollAt"] = now() + taskPollInterval
            row["trackUntil"] = now() + maxTaskTracking
        } else if taskSpec["kind"] as? String == "status" {
            row["state"] = "succeeded"
            if var original = try db.trackedTask(uri:uri,task:task,binding:binding,operation:op),
               original["pollContract"] as? String == digest(try bytes(definition)) {
                try updateTaskStatus(&original,value)
            }
        }
    }

    func prepareTaskQuery(_ row: Object,progress: @escaping (Object) -> Void) throws -> AuditedCall {
        let resource: Object
        do { resource = try self.resource(field(row,"uri")) }
        catch { throw Failure("原资源已停用",code:"task_resource_changed") }
        guard try taskBinding(resource) == row["taskBinding"] as? String,
              let raw = resource["manifest"] as? Object else {
            throw Failure("原任务对应的端点或凭证已改变",code:"task_resource_changed")
        }
        let manifest = try ResourceManifest(raw)
        let name = try field(row,"statusOperation")
        guard let operation = manifest.operations.first(where:{ $0.name == name }), let task = operation.task,
              task.kind == .status, try digest(bytes(operation.descriptor)) == row["pollContract"] as? String else {
            throw Failure("原任务的查询定义已改变",code:"task_resource_changed")
        }
        guard let policy = try preauthorized(resource,name) else {
            throw Failure("原任务的查询授权已停用",code:"task_query_not_authorized")
        }
        let input = task.statusInput(try field(row,"upstreamTask"))
        return try prepareAudited(resource,name,input,paid:false,progress:progress,callPolicy:policy,
                                  projectID:row["projectID"] as? String)
    }

    func finishTaskQuery(_ id: String,_ outcome: Result<Object,Error>) throws {
        guard var row = try db.get(callReceiptKind,id), row["pollAt"] is Int else { return }
        switch outcome {
        case .success(let value): try updateTaskStatus(&row,value)
        case .failure(let error):
            let code = failure(error)["code"] as? String ?? "operation_failed"
            let failures = min(6,(row["pollFailures"] as? Int ?? 0) + 1)
            row["pollFailures"] = failures
            row["trackingIssue"] = code
            row["pollAt"] = now() + min(120,taskPollInterval * failures)
            if code == "task_resource_changed" {
                try expireTaskTracking(row,issue:code)
                return
            }
            row["updatedAt"] = now()
            try db.put(callReceiptKind,id,row)
        }
    }

    func expireTaskTracking(_ row: Object,issue: String = "task_tracking_expired") throws {
        var row = row
        if row["state"] as? String != "succeeded" { row["state"] = "outcome_unknown" }
        row["trackingIssue"] = issue
        row["pollAt"] = nil
        row["updatedAt"] = now()
        let id = try field(row,"receiptID")
        try db.transaction {
            if var entry = try db.get("audit",id), let plan = entry["costPlan"] as? Object {
                entry["charge"] = operationCharge(plan,state:"unknown")
                row["charge"] = entry["charge"]
                try db.put("audit",id,entry)
            }
            try db.put(callReceiptKind,id,row)
        }
    }

    private func updateTaskStatus(_ row: inout Object,_ value: Object) throws {
        guard row["upstreamTask"] as? String == value["task"] as? String,
              let state = value["state"] as? String, ManifestTask.states.contains(state),
              row["state"] as? String != "failed" else { return }
        if row["state"] as? String == "succeeded" {
            guard row["pollAt"] is Int else { return }
            row["pollAt"] = nil
            if state == "succeeded" { recordAssets(value,in:&row) }
            row["trackingIssue"] = nil
            row["updatedAt"] = now()
            try db.put(callReceiptKind,field(row,"receiptID"),row)
            return
        }
        if row["state"] as? String != "running" || state != "submitted" { row["state"] = state }
        row["progressPercent"] = value["progressPercent"] ?? row["progressPercent"]
        row["trackingIssue"] = nil
        row["pollFailures"] = nil
        row["pollAt"] = ["submitted","running"].contains(state) ? now() + taskPollInterval : nil
        row["updatedAt"] = now()
        if ["succeeded","failed"].contains(state), let id = row["receiptID"] as? String,
           var entry = try db.get("audit",id), let plan = entry["costPlan"] as? Object {
            entry["charge"] = operationCharge(plan,response:value,state:state == "succeeded" ? "estimated" : "unknown")
            entry["costPlan"] = nil
            row["charge"] = entry["charge"]
            try db.transaction {
                try db.put("audit",id,entry)
                recordAssets(value,in:&row)
                try db.put(callReceiptKind,id,row)
            }
            return
        }
        recordAssets(value,in:&row)
        try db.put(callReceiptKind,field(row,"receiptID"),row)
    }

    private func recordAssets(_ value: Object,in row: inout Object) {
        let sources = value["assets"] as? [Object] ?? [value]
        let files = sources.compactMap { source -> Object? in
            guard let file = source["file"] as? String, var asset = localAsset(file) else { return nil }
            asset["bytes"] = source["bytes"] as? Int
            asset["sha256"] = source["sha256"] as? String
            if let name = source["name"] as? String { asset["name"] = name }
            if let type = source["contentType"] as? String, manifestMediaTypes[type] != nil {
                asset["contentType"] = type
            }
            return asset
        }
        if !files.isEmpty {
            if let errors = value["assetErrors"] as? [String], !errors.isEmpty, let previous = row["assets"] as? [Object] {
                row["assets"] = previous + files.filter { file in
                    !previous.contains { $0["sha256"] as? String == file["sha256"] as? String }
                }
            } else { row["assets"] = files }
        }
        row["assetErrors"] = value["assetErrors"]
        row["assetDiagnostics"] = value["assetDiagnostics"]
        row["assetReused"] = value["assetReused"]
    }

    private func localAsset(_ path: String) -> Object? {
        let file = URL(fileURLWithPath:path).resolvingSymlinksInPath().standardizedFileURL
        let base = root.resolvingSymlinksInPath().standardizedFileURL
        guard file.path.hasPrefix(base.path + "/"), FileManager.default.fileExists(atPath:file.path),
              ["png","jpg","jpeg","webp","gif","mp4","mov","m4a","mp3","wav"].contains(file.pathExtension.lowercased()) else {
            return nil
        }
        return ["file":file.path,"name":file.lastPathComponent]
    }
}
