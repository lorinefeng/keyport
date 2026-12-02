import Foundation

private let pendingLifetime = 900
private let receiptLifetime = 86400
private let draftKind = "provision-draft"
private let requestKind = "provision-request"
private let stagingKind = "provision-staging"
let manifestResourceKind = "manifest-resource"

extension Engine {
    func provisioning(_ action: String,_ input: Object) throws -> Object {
        switch action {
        case "provisionSpec","provisionCapabilities":
            try provisionFields(input,[])
            return action == "provisionSpec" ? ResourceManifest.specification : ResourceManifest.capabilities
        case "provisionValidate","provisionSubmit":
            let submitting = action == "provisionSubmit"
            try provisionFields(input,submitting ? ["manifest","requestID"] : ["manifest"])
            do {
                guard let raw = input["manifest"] as? Object else { throw ManifestIssue("","需要 Manifest JSON 对象") }
                let manifest = try ResourceManifest(raw)
                if !submitting { return ["valid":true,"diagnostics":[]] }
                let requestID = try field(input,"requestID")
                guard let request = UUID(uuidString:requestID) else {
                    throw ManifestIssue("/requestID","请求 ID 须为 UUID")
                }
                return try submitManifest(manifest,request:request.uuidString)
            } catch let error as ManifestIssue {
                return ["valid":false,"diagnostics":[error.diagnostic]]
            }
        case "provisionStatus","provisionCancel":
            try provisionFields(input,["ticket"])
            var draft = try provisionDraft(input)
            if action == "provisionCancel", draft["state"] as? String == "awaiting_approval" {
                draft = try finishProvision(draft,"cancelled")
            }
            return provisionReceipt(draft)
        default: throw Failure("未知的 Resource Builder 操作")
        }
    }

    private func provisionFields(_ input: Object,_ expected: [String]) throws {
        guard Set(input.keys).isSubset(of:expected + ["action"]) else {
            throw Failure("请求包含未知字段。凭证仅在 KeyPort 桌面录入。",code:"invalid_provision_request")
        }
    }

    private func submitManifest(_ manifest: ResourceManifest,request: String) throws -> Object {
        try pruneProvisioning()
        let hash = digest(try bytes(manifest.value))
        if let previous = try db.get(requestKind,request) {
            try require(previous["hash"] as? String == hash,"此请求 ID 已用于其他 Manifest")
            return provisionReceipt(try provisionDraft(previous))
        }
        // 只复用当前待批定义，避免把另一份实际账户配置默认为当前请求的授权。
        let drafts = try db.all(draftKind)
        let pending = drafts.filter { $0["state"] as? String == "awaiting_approval" }
        let isNew: Bool
        let draft: Object
        if let duplicate = pending.first(where:{ $0["hash"] as? String == hash }) {
            isNew = false
            draft = duplicate
        } else {
            guard pending.count < 8, drafts.count < 256 else {
                throw Failure("资源申请队列已满，请先处理待批准的申请",code:"provision_queue_full")
            }
            isNew = true
            let time = provisionTime()
            draft = ["ticket":UUID().uuidString,"hash":hash,"state":"awaiting_approval","createdAt":time,
                     "expiresAt":time+pendingLifetime,"manifest":manifest.value]
        }
        let ticket = try field(draft,"ticket")
        guard try db.all(requestKind).count < 512 else {
            throw Failure("资源申请请求过多，请稍后重试",code:"provision_queue_full")
        }
        try db.transaction {
            if isNew { try db.put(draftKind,ticket,draft,insertOnly:true) }
            try db.put(requestKind,request,["ticket":ticket,"hash":hash,"createdAt":provisionTime()],insertOnly:true)
        }
        var reply = provisionReceipt(draft)
        if isNew { reply["_wakeDesktop"] = true }
        return reply
    }

    func nextProvision() throws -> Object {
        let draft = try db.all(draftKind).reversed().first {
            $0["state"] as? String == "awaiting_approval" && ($0["expiresAt"] as? Int ?? 0) > provisionTime()
        }
        return ["draft":draft as Any? ?? NSNull()]
    }

    private func provisionDraft(_ input: Object) throws -> Object {
        guard let raw = input["ticket"] as? String, let ticket = UUID(uuidString:raw),
              let draft = try db.get(draftKind,ticket.uuidString) else {
            throw Failure("资源申请不存在",code:"provision_not_found")
        }
        if draft["state"] as? String == "awaiting_approval", (draft["expiresAt"] as? Int ?? 0) <= provisionTime() {
            return try finishProvision(draft,"expired")
        }
        return draft
    }

    private func provisionReceipt(_ draft: Object) -> Object {
        var reply: Object = ["state":draft["state"] ?? "expired","ticket":draft["ticket"] ?? ""]
        if draft["state"] as? String == "awaiting_approval" { reply["expiresAt"] = draft["expiresAt"] }
        if draft["state"] as? String == "ready" { reply["uri"] = draft["uri"] }
        return reply
    }

    private func finishedDraft(_ draft: Object,_ state: String,uri: String? = nil) -> Object {
        var completed = provisionReceipt(draft)
        completed["state"] = state
        completed["expiresAt"] = nil
        completed["finishedAt"] = provisionTime()
        completed["uri"] = uri
        return completed
    }

    private func finishProvision(_ draft: Object,_ state: String) throws -> Object {
        let completed = finishedDraft(draft,state)
        try db.put(draftKind,field(draft,"ticket"),completed)
        return completed
    }

    func approveProvision(_ input: Object) throws -> Object {
        let draft = try provisionDraft(input)
        guard draft["state"] as? String == "awaiting_approval", let raw = draft["manifest"] as? Object else {
            return provisionReceipt(draft)
        }
        let manifest = try ResourceManifest(raw)
        let hash = digest(try bytes(manifest.value))
        try require(hash == draft["hash"] as? String && hash == input["revision"] as? String,
                    "资源定义已变化，请重新核对")
        let slug = try availableSlug(for:manifest.endpoint)
        let uri = "keyport://api/" + slug
        var resource = manifest.resourceFields
        resource["uri"] = uri
        let names = input["operations"] as? [String] ?? []
        let policy = try localAccessPolicy(resource,options:["operations":names])
        let secret = manifest.authentication == "none" ? nil : try normalizedSecret(input,resource:resource)
        if let secret { _ = try authHeader(resource,secret) }
        let reference = secret == nil ? nil : UUID().uuidString
        resource["credentialRef"] = reference
        let seal = "access-" + UUID().uuidString
        let ticket = try field(draft,"ticket")
        let staged = [reference,seal].compactMap { $0 }
        try db.put(stagingKind,ticket,["ticket":ticket,"accounts":staged],insertOnly:true)
        let receipt = finishedDraft(draft,"ready",uri:uri)
        do {
            if let secret, let reference {
                try vault.add(reference,try bytes(["secret":secret,"binding":digest(try bytes(resource))]))
            }
            try changeResource(resource,policy:policy,stagedSeal:seal) {
                // 旧版本只能看到退役占位，无法把定义解释为带凭证的默认 GET。
                try db.put("resource",uri,["uri":uri,"retired":true],insertOnly:true)
                try db.put(manifestResourceKind,uri,resource,insertOnly:true)
                try db.put("presentation",uri,["displayName":manifest.name])
                try db.put(draftKind,ticket,receipt)
                try db.remove(stagingKind,ticket)
            }
        } catch {
            staged.forEach(vault.remove)
            try? db.remove(stagingKind,ticket)
            throw error
        }
        return provisionReceipt(receipt)
    }

    func recoverProvisionStaging() throws {
        for entry in try db.all(stagingKind) {
            (entry["accounts"] as? [String] ?? []).forEach(vault.remove)
            try db.remove(stagingKind,field(entry,"ticket"))
        }
    }

    func pruneProvisioning() throws {
        let time = provisionTime()
        for draft in try db.all(draftKind) {
            if draft["state"] as? String == "awaiting_approval", (draft["expiresAt"] as? Int ?? 0) <= time {
                _ = try finishProvision(draft,"expired")
            } else if let finish = draft["finishedAt"] as? Int, finish + receiptLifetime <= time {
                try db.remove(draftKind,field(draft,"ticket"))
            }
        }
        for row in try db.provisionRequests(before:time - receiptLifetime) {
            try db.remove(requestKind,field(row,"id"))
        }
    }

    func editManifestResource(_ input: Object) throws -> Object {
        let uri = try field(input,"uri"), prior = try resource(uri)
        try require(prior["provider"] as? String == manifestProvider,"资源类型已变化")
        try require(input["origin"] == nil && input["operations"] == nil && input["shareCredentialFrom"] == nil &&
                    input["localAccess"] == nil,"端点或操作变更请提交新的 Manifest 并授权")
        if let revision = input["configurationRevision"] as? String {
            try require(revision == digest(try bytes(prior)),"资源已更新，请重新打开编辑")
        }
        let name = trimmed(input["displayName"] as? String ?? "")
        try require(name.utf8.count <= 120 && !name.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains),
                    "请输入不超过 120 字节的显示名称")
        if trimmed(input["secret"] as? String ?? "").isEmpty {
            try db.put("presentation",uri,["displayName":name.isEmpty ? manifestDisplayName(prior) : name])
            return try info(prior)
        }
        try require(prior["credentialRef"] != nil,"此资源不需要凭证")
        let secret = try normalizedSecret(input,resource:prior)
        _ = try authHeader(prior,secret)
        var updated = prior
        let reference = UUID().uuidString
        updated["credentialRef"] = reference
        let policy = try accessPolicy(prior)
        let seal = policy == nil ? nil : "access-" + UUID().uuidString
        let stage = UUID().uuidString
        let staged = [reference,seal].compactMap { $0 }
        try db.put(stagingKind,stage,["ticket":stage,"accounts":staged],insertOnly:true)
        do {
            try vault.add(reference,try bytes(["secret":secret,"binding":digest(try bytes(updated))]))
            try changeResource(updated,policy:policy,stagedSeal:seal) {
                try db.put(manifestResourceKind,uri,updated)
                try db.put("presentation",uri,["displayName":name.isEmpty ? manifestDisplayName(prior) : name])
                try db.remove(stagingKind,stage)
            }
        } catch {
            staged.forEach(vault.remove)
            try? db.remove(stagingKind,stage)
            throw error
        }
        if let old = prior["credentialRef"] as? String { try? collectCredential(old) }
        var reply = try info(updated)
        reply["configurationChanged"] = true
        return reply
    }

    private func manifestDisplayName(_ resource: Object) -> String {
        (resource["manifest"] as? Object)?["name"] as? String ?? "API 资源"
    }
}
