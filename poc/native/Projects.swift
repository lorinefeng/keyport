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
        try all(projectKind).filter { $0["deletedAt"] == nil }.sorted {
            let first = $0["createdAt"] as? Int ?? 0, second = $1["createdAt"] as? Int ?? 0
            if first != second { return first < second }
            return ($0["id"] as? String ?? "") < ($1["id"] as? String ?? "")
        }
    }

    func project(_ raw: String) throws -> Object {
        guard let id = UUID(uuidString:raw), let project = try get(projectKind,id.uuidString),
              project["deletedAt"] == nil else {
            throw projectFailure("项目不存在","project_not_found")
        }
        return project
    }

    func projectsAtDirectory(_ path: String) throws -> [Object] {
        let candidates = try projects()
        var location = URL(fileURLWithPath:try workspace(path).path,isDirectory:true)
        while true {
            if let current = try? workspace(location.path) {
                let matches = candidates.filter { $0["identity"] as? String == current.identity }
                if !matches.isEmpty { return matches }
            }
            if location.path == "/" { return [] }
            location = location.deletingLastPathComponent()
        }
    }

    func projectForCall(_ message: Object) throws -> Object? {
        if let id = message["projectID"] as? String {
            return id == "unassigned" ? nil : try project(id)
        }
        guard let directory = message["directory"] as? String,
              let candidates = try? projectsAtDirectory(directory), candidates.count == 1 else { return nil }
        return candidates.first
    }

    func publicProject(_ project: Object) -> Object {
        project.filter { ["id","name","resources","createdAt"].contains($0.key) }
    }

    func projectPanel() throws -> Object { ["projects":try projects().map(publicProject)] }

    func createProject(name raw: String, directory: String, identity: String? = nil) throws -> Object {
        let location = try workspace(directory)
        guard identity == nil || location.identity == identity else {
            throw projectFailure("工作目录已变，请重新创建项目")
        }
        let name = trimmed(raw)
        guard !name.isEmpty, name.count <= 64, !name.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else {
            throw projectFailure("请输入 1 至 64 个字符的项目名称")
        }
        let projects = try projects()
        if let existing = projects.first(where: {
            $0["identity"] as? String == location.identity &&
                ($0["name"] as? String)?.compare(name,options:[.caseInsensitive,.widthInsensitive]) == .orderedSame
        }) { return existing }
        guard projects.count < 200 else { throw projectFailure("已达到本机项目数量上限") }
        let id = UUID().uuidString
        let project: Object = ["id":id,"name":name,"identity":location.identity,"directory":location.path,
                               "resources":[String](),"createdAt":now()]
        try put(projectKind,id,project,insertOnly:true)
        return project
    }

    @discardableResult
    func linkProjectResource(_ project: Object,_ uri: String) throws -> Bool {
        var resources = project["resources"] as? [String] ?? []
        guard !resources.contains(uri) else { return false }
        resources.append(uri)
        var next = project
        next["resources"] = resources
        try put(projectKind,field(next,"id"),next)
        return true
    }

    func setProjectDeleted(_ raw: String,deleted: Bool) throws -> Object {
        guard let id = UUID(uuidString:raw), var project = try get(projectKind,id.uuidString) else {
            throw projectFailure("项目不存在","project_not_found")
        }
        if !deleted && project["deletedAt"] != nil {
            guard try projects().count < 200 else { throw projectFailure("已达到本机项目数量上限") }
        }
        project["deletedAt"] = deleted ? now() : nil
        try put(projectKind,id.uuidString,project)
        return ["projectID":id.uuidString,"state":deleted ? "deleted" : "ready"]
    }

    func assignProjectReceipt(_ message: Object) throws -> Object {
        let project = try project(field(message,"projectID"))
        let projectID = try field(project,"id")
        guard let receiptID = UUID(uuidString:try field(message,"receiptID")),
              var receipt = try get(callReceiptKind,receiptID.uuidString) else {
            throw projectFailure("调用回执不存在","receipt_not_found")
        }
        let id = receiptID.uuidString
        guard receipt["state"] as? String == "succeeded", receipt["asset"] is Object ||
              !(receipt["assets"] as? [Object] ?? []).isEmpty else {
            throw projectFailure("仅可归入已完成且有产物的调用","project_receipt_unavailable")
        }
        let current = receipt["projectID"] as? String
        guard current == nil || current == projectID else {
            throw projectFailure("该调用已归入其他项目","project_receipt_assigned")
        }
        if current == nil {
            try transaction {
                receipt["projectID"] = projectID
                try put(callReceiptKind,id,receipt)
                try linkProjectResource(project,field(receipt,"uri"))
                for kind in ["audit","billing-history"] {
                    if var row = try get(kind,id) {
                        row["projectID"] = projectID
                        try put(kind,id,row)
                    }
                }
            }
        }
        return ["receiptID":id,"projectID":projectID,"state":"ready"]
    }
}

extension Engine {
    func projectCommand(_ action: String,_ message: Object) throws -> Object {
        switch action {
        case "projectList":
            return try db.projectPanel()
        case "projectResolve":
            let candidates = try db.projectsAtDirectory(field(message,"directory")).map(db.publicProject)
            if candidates.count == 1 { return ["state":"ready","project":candidates[0]] }
            if candidates.count > 1 { return ["state":"ambiguous","projects":candidates] }
            return ["state":"unassigned","canRequestProject":true]
        case "projectDescribe":
            return ["project":try db.publicProject(db.project(field(message,"projectID")))]
        case "projectCreate":
            let project = try db.createProject(name:field(message,"name"),directory:field(message,"directory"))
            return ["state":"ready","projectID":try field(project,"id")]
        case "projectBind":
            let project = try db.project(field(message,"projectID")), uri = try field(message,"uri")
            _ = try resource(uri)
            try db.linkProjectResource(project,uri)
            return ["state":"ready","projectID":try field(project,"id"),"uri":uri]
        case "projectAssign":
            return try db.assignProjectReceipt(message)
        case "projectStatus":
            guard let id = UUID(uuidString:try field(message,"id")) else {
                throw projectFailure("项目不存在","project_not_found")
            }
            if let row = try db.get(projectRequestKind,id.uuidString) {
                return row.filter { ["id","state","projectID","uri","kind","name"].contains($0.key) }
            }
            return ["state":"ready","projectID":try field(db.project(id.uuidString),"id")]
        default:
            throw projectFailure("项目命令不可用")
        }
    }

    func migratePendingProjects() throws {
        for var row in try db.all(projectRequestKind).reversed() where row["state"] as? String == "pending" {
            let id = try field(row,"id")
            if (row["createdAt"] as? Int ?? 0) + 86400 > now() {
                do {
                    try db.transaction {
                        if row["kind"] as? String == "create" {
                            let project = try db.createProject(name:field(row,"name"),directory:field(row,"directory"),
                                                               identity:field(row,"identity"))
                            row["projectID"] = project["id"]
                        } else {
                            let project = try db.project(field(row,"projectID")), uri = try field(row,"uri")
                            _ = try resource(uri)
                            try db.linkProjectResource(project,uri)
                        }
                        row["state"] = "ready"
                        try db.put(projectRequestKind,id,row)
                    }
                    continue
                } catch let error as Failure where error.code.hasPrefix("project_") || error.code == "resource_not_found" {
                    // A deleted project, retired resource or moved working directory is no longer valid.
                }
            }
            row["state"] = "expired"
            try db.put(projectRequestKind,id,row)
        }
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
