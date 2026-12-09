import Foundation

private let projectKind = "project"
private let projectRequestKind = "project-request"

private func projectFailure(_ message: String, _ code: String = "project_invalid") -> Failure {
    Failure(message,code:code)
}

private func workspace(_ path: String) throws -> (path: String, identity: String) {
    guard path.hasPrefix("/"), path.utf8.count <= 4096, !path.utf8.contains(0) else {
        throw projectFailure("请提供本机工作目录的绝对路径")
    }
    let url = URL(fileURLWithPath:path,isDirectory:true).resolvingSymlinksInPath().standardizedFileURL
    let values = try? FileManager.default.attributesOfItem(atPath:url.path)
    guard values?[.type] as? FileAttributeType == .typeDirectory,
          let device = values?[.systemNumber] as? NSNumber, let inode = values?[.systemFileNumber] as? NSNumber else {
        throw projectFailure("工作目录不可用","project_directory_unavailable")
    }
    return (url.path,"\(device):\(inode)")
}

extension Store {
    func projects() throws -> [Object] {
        try all(projectKind).sorted {
            let first = $0["createdAt"] as? Int ?? 0, second = $1["createdAt"] as? Int ?? 0
            if first != second { return first < second }
            return ($0["id"] as? String ?? "") < ($1["id"] as? String ?? "")
        }
    }

    func project(_ raw: String) throws -> Object {
        guard let id = UUID(uuidString:raw), let project = try get(projectKind,id.uuidString) else {
            throw projectFailure("项目不存在","project_not_found")
        }
        return project
    }

    func projectAtDirectory(_ path: String) throws -> Object? {
        let candidates = try projects()
        var location = URL(fileURLWithPath:try workspace(path).path,isDirectory:true)
        while true {
            let current = try? workspace(location.path)
            if let current, let match = candidates.first(where:{ $0["identity"] as? String == current.identity }) { return match }
            if location.path == "/" { return nil }
            location = location.deletingLastPathComponent()
        }
    }

    func projectForCall(_ message: Object,_ uri: String) throws -> String? {
        if let id = message["projectID"] as? String {
            if id == "unassigned" { return nil }
            let project = try project(id)
            guard (project["resources"] as? [String] ?? []).contains(uri) else {
                throw projectFailure("请先把资源关联到此项目","project_resource_unbound")
            }
            return project["id"] as? String
        }
        guard let directory = message["directory"] as? String,
              let project = try? projectAtDirectory(directory),
              (project["resources"] as? [String] ?? []).contains(uri) else { return nil }
        return project["id"] as? String
    }

    func publicProject(_ project: Object) -> Object {
        project.filter { ["id","name","resources","createdAt"].contains($0.key) }
    }

    func projectRequestReceipt(_ request: Object) -> Object {
        request.filter { ["id","state","projectID","uri","kind","name"].contains($0.key) }
    }

    func projectPanel() throws -> Object {
        let projects = try projects().map(publicProject)
        let pending = try all(projectRequestKind).filter {
            $0["state"] as? String == "pending" && ($0["createdAt"] as? Int ?? 0) + 86400 > now()
        }
        return ["projects":projects,"requests":pending.map { $0.filter { $0.key != "identity" } }]
    }

    func submitProjectRequest(_ request: Object) throws -> Object {
        let requests = try all(projectRequestKind)
        let at = now()
        for old in requests where (old["createdAt"] as? Int ?? 0) + 86400 * 7 < at {
            try remove(projectRequestKind,field(old,"id"))
        }
        let recent = requests.filter { ($0["createdAt"] as? Int ?? 0) + 86400 > at && $0["state"] as? String == "pending" }
        let identity = try field(request,"identity")
        if let existing = recent.first(where:{ $0["identity"] as? String == identity }) { return projectRequestReceipt(existing) }
        guard recent.count < 24 else { throw projectFailure("待处理的项目申请已满","project_queue_full") }
        let id = UUID().uuidString
        let pending = request.merging(["id":id,"createdAt":at,"state":"pending"]) { _, new in new }
        try put(projectRequestKind,id,pending,insertOnly:true)
        return projectRequestReceipt(pending)
    }
}

extension Engine {
    func projectCommand(_ action: String,_ message: Object) throws -> Object {
        switch action {
        case "projectList":
            return ["projects":try db.projects().map(db.publicProject)]
        case "projectResolve":
            if let found = try db.projectAtDirectory(field(message,"directory")) {
                return ["state":"ready","project":db.publicProject(found)]
            }
            return ["state":"unassigned","canRequestProject":true]
        case "projectDescribe":
            return ["project":try db.publicProject(db.project(field(message,"projectID")))]
        case "projectCreate":
            let w = try workspace(field(message,"directory"))
            if let existing = try db.projectAtDirectory(w.path) { return ["state":"ready","projectID":try field(existing,"id")] }
            let name = trimmed(try field(message,"name"))
            guard !name.isEmpty, name.count <= 64, !name.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else {
                throw projectFailure("请输入 1 至 64 个字符的项目名称")
            }
            return try db.submitProjectRequest(["kind":"create","name":name,"directory":w.path,"identity":w.identity])
        case "projectBind":
            let project = try db.project(field(message,"projectID"))
            let id = try field(project,"id"), uri = try field(message,"uri")
            _ = try resource(uri)
            if (project["resources"] as? [String] ?? []).contains(uri) { return ["state":"ready","projectID":id,"uri":uri] }
            return try db.submitProjectRequest(["kind":"bind","projectID":id,"uri":uri,"name":try field(project,"name"),
                                                "identity":id + "/" + uri])
        case "projectStatus":
            guard let id = UUID(uuidString:try field(message,"id")),
                  let row = try db.get(projectRequestKind,id.uuidString) else { throw projectFailure("项目申请不存在","project_request_not_found") }
            if row["state"] as? String == "pending", (row["createdAt"] as? Int ?? 0) + 86400 <= now() {
                return ["id":id.uuidString,"state":"expired"]
            }
            return db.projectRequestReceipt(row)
        default:
            throw projectFailure("项目命令不可用")
        }
    }

    func decideProjectRequest(_ message: Object) throws -> Object {
        guard let id = UUID(uuidString:try field(message,"id")), var row = try db.get(projectRequestKind,id.uuidString),
              row["state"] as? String == "pending", (row["createdAt"] as? Int ?? 0) + 86400 > now() else {
            throw projectFailure("此项目申请已处理或过期","project_request_not_found")
        }
        try db.transaction {
            if message["approve"] as? Bool == true {
                if row["kind"] as? String == "create" {
                    let directory = try field(row,"directory")
                    let current = try workspace(directory)
                    guard current.identity == row["identity"] as? String else { throw projectFailure("工作目录已变，请重新发起申请") }
                    if let existing = try db.projectAtDirectory(directory) { row["projectID"] = existing["id"] }
                    else {
                        guard try db.projects().count < 200 else { throw projectFailure("已达到本机项目数量上限") }
                        let projectID = UUID().uuidString
                        try db.put(projectKind,projectID,["id":projectID,"name":try field(row,"name"),"identity":current.identity,
                                                          "directory":current.path,"resources":[String](),"createdAt":now()],insertOnly:true)
                        row["projectID"] = projectID
                    }
                } else {
                    var project = try db.project(field(row,"projectID"))
                    let uri = try field(row,"uri")
                    _ = try resource(uri)
                    var resources = project["resources"] as? [String] ?? []
                    if !resources.contains(uri) { resources.append(uri) }
                    project["resources"] = resources
                    try db.put(projectKind,field(project,"id"),project)
                }
                row["state"] = "ready"
            } else { row["state"] = "declined" }
            try db.put(projectRequestKind,id.uuidString,row)
        }
        return db.projectRequestReceipt(row)
    }
}

extension Engine {
    func setProjectBudget(_ input: Object) throws -> Object {
        var project = try db.project(field(input,"projectID"))
        let currency = try field(input,"currency")
        let limit = try field(input,"limit")
        guard matches(currency,#"[A-Z]{3}"#), limit.isEmpty || (OperationMetering.decimal(limit) ?? 0) > 0 else {
            throw projectFailure("请填写有效的币种与正数金额")
        }
        project["budget"] = limit.isEmpty ? nil : ["currency":currency,"limit":limit]
        try db.put("project",field(project,"id"),project)
        return [:]
    }

    func setOperationPrice(_ input: Object) throws -> Object {
        let uri = try field(input,"uri"), operation = try field(input,"operation")
        let resource = try self.resource(uri)
        let operations = descriptor(resource)["operations"] as? [Object] ?? []
        guard operations.contains(where:{ $0["name"] as? String == operation }) else { throw projectFailure("找不到此操作") }
        let id = uri + "/" + operation
        if let rule = input["rule"] {
            let spec: OperationMetering
            do { spec = try OperationMetering(rule,"/rule",desktop:true) }
            catch let issue as ManifestIssue { throw Failure(issue.message,code:issue.code) }
            try db.put("operation-price",id,["uri":uri,"operation":operation,"rule":spec.value,
                                             "endpoint":try pricingEndpoint(resource)])
        } else {
            try db.remove("operation-price",id)
        }
        return [:]
    }

    func costPlan(_ resource: Object,_ op: String,input: Object) throws -> Object? {
        let uri = try field(resource,"uri")
        let saved = try db.get("operation-price",uri + "/" + op)
        let override = try saved?["endpoint"] as? String == pricingEndpoint(resource) ? saved?["rule"] : nil
        let declared = (descriptor(resource)["operations"] as? [Object])?.first { $0["name"] as? String == op }?["metering"]
        guard let raw = override ?? declared, let rule = try? OperationMetering(raw,"",desktop:override != nil) else { return nil }
        var plan: Object = ["rule":rule.value,"source":override == nil ? "manifest" : "desktop"]
        if rule.inputPointer != nil || rule.outputPointer == nil {
            plan["quantity"] = rule.quantity(input,rule.inputPointer).map(OperationMetering.string)
        }
        return plan
    }

    private func pricingEndpoint(_ resource: Object) throws -> String {
        let basis = resource.filter { ["origin","path","provider","endpoint"].contains($0.key) }
        return digest(try bytes(basis))
    }
}

func operationCharge(_ plan: Object?, response: Object? = nil, state: String, modelEstimate: Any? = nil) -> Object {
    guard let plan, let raw = plan["rule"], let rule = try? OperationMetering(raw,"",desktop:true) else {
        if state == "estimated", let estimate = OperationMetering.decimal(modelEstimate) {
            return ["state":state,"currency":"USD","amount":OperationMetering.string(estimate),"source":"model"]
        }
        return ["state":state == "reserved" ? "unknown" : state == "estimated" ? "unknown" : state]
    }
    let source = plan["source"] as? String ?? "manifest"
    var outcome: Object = ["currency":rule.currency,"source":source,"unit":rule.unit,"state":state]
    let data = response?["data"] ?? response ?? [:]
    let quantity = (response != nil && rule.outputPointer != nil ? rule.quantity(data,rule.outputPointer) : nil) ??
        OperationMetering.decimal(plan["quantity"])
    if let quantity { outcome["quantity"] = OperationMetering.string(quantity) }
    if state == "estimated", let pointer = rule.billedPointer, let actual = OperationMetering.decimal(ManifestTask.member(data,pointer)) {
        outcome["state"] = "confirmed"
        outcome["amount"] = OperationMetering.string(actual)
    } else if ["estimated","reserved"].contains(state), let quantity {
        outcome["amount"] = OperationMetering.string(quantity * rule.unitPrice)
    } else if ["estimated","reserved"].contains(state) {
        outcome["state"] = "unknown"
    }
    return outcome
}

/// Only the exact first-party account can use a public retail estimate.
/// Custom, routed and discounted accounts can provide per-operation overrides.
private let retailProviders = [
    "openai":("openai","https://api.openai.com"),
    "anthropic":("anthropic","https://api.anthropic.com"),
    "gemini":("google","https://generativelanguage.googleapis.com"),
    "deepseek":("deepseek","https://api.deepseek.com"),
    "xai":("xai","https://api.x.ai")
]

func fetchPublicModelRates() throws -> [String:Object] {
    let feed = try decode(request("https://models.dev/api.json",limit:16 * 1024 * 1024))
    var result = [String:Object]()
    for (provider, account) in retailProviders {
        guard let entry = feed[account.0] as? Object, let models = entry["models"] as? Object else { continue }
        var rates = Object()
        for (id, model) in models {
            guard id.utf8.count <= 256, let cost = (model as? Object)?["cost"] as? Object,
                  let input = OperationMetering.decimal(cost["input"]), let output = OperationMetering.decimal(cost["output"]) else { continue }
            var item: Object = ["input":OperationMetering.string(input),"output":OperationMetering.string(output)]
            for field in ["cache_read","cache_write"] {
                item[field] = OperationMetering.decimal(cost[field]).map(OperationMetering.string)
            }
            rates[id] = item
        }
        if !rates.isEmpty { result[provider] = rates }
    }
    guard !result.isEmpty else { throw Failure("公开价格目录没有可识别的价格",code:"pricing_feed_empty") }
    return result
}

extension Store {
    func savePublicRates(_ assets: [String:Object]) throws -> Int {
        try transaction {
            for (provider, prices) in assets {
                try put("model-price-feed",provider,["prices":prices,"syncedAt":now()])
            }
        }
        return assets.values.reduce(0) { $0 + $1.count }
    }

    func publicRate(for resource: Object, model: String) throws -> Object? {
        guard let provider = resource["provider"] as? String,
              let account = retailProviders[provider],
              resource["origin"] as? String == account.1 else { return nil }
        return (try get("model-price-feed",provider)?["prices"] as? Object)?[model] as? Object
    }
}
