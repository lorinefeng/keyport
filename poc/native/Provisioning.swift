import Foundation

private let pendingLifetime = 900
private let receiptLifetime = 86400
private let draftKind = "provision-draft"
private let requestKind = "provision-request"
private let stagingKind = "provision-staging"
let manifestResourceKind = "manifest-resource"

private struct ManifestRevision {
    let prior: Object
    let policy: Object
    let changed: Bool

    init(engine: Engine,uri: String,revision: String,manifest: ResourceManifest) throws {
        let resource = try engine.resource(uri)
        guard var priorManifest = resource["manifest"] as? Object else {
            throw Failure("此资源没有可修订的 Manifest",code:"manifest_required")
        }
        guard revision == digest(try bytes(resource)) else {
            throw Failure("资源已有变更。请重新 describe 后合并修改。",code:"resource_revision_conflict")
        }
        var candidate = manifest.value
        candidate["operations"] = nil
        priorManifest["operations"] = nil
        guard try bytes(priorManifest) == bytes(candidate) else {
            throw Failure("请在原 Base URL 和鉴权下修订操作，并保留原服务信息。",code:"revision_scope_changed")
        }
        guard var policy = try engine.accessPolicy(resource), (policy["expiresAt"] as? Int ?? Int.max) > now(),
              let approved = policy["allowedOperations"] as? [Object], !approved.isEmpty else {
            throw Failure("此资源没有有效的持续授权。",code:"resource_not_authorized")
        }
        let original = resource["manifestOperations"] as? [Object] ?? []
        let operations = manifest.resourceFields["manifestOperations"] as? [Object] ?? []
        let previousNames = Set(original.compactMap { $0["name"] as? String })
        let approvedNames = Set(approved.compactMap { $0["name"] as? String })
        let incomingNames = Set(operations.compactMap { $0["name"] as? String })
        guard previousNames.isSubset(of:incomingNames) else {
            throw Failure("请保留已有操作名，以便已接入的程序继续使用。",code:"revision_removes_operation")
        }

        if approvedNames != previousNames {
            guard incomingNames == previousNames, operations.allSatisfy({ operation in
                original.contains { old in
                    old["name"] as? String == operation["name"] as? String &&
                    Self.sameRoute(old,operation)
                }
            }) else {
                throw Failure("此资源仅允许用户已选定的接口。",code:"resource_scope_restricted")
            }
        }
        let allowed = approvedNames == previousNames ? operations : operations.filter {
            approvedNames.contains($0["name"] as? String ?? "")
        }
        try Self.checkModelScope(prior:approved,candidate:allowed)
        policy["allowedOperations"] = allowed
        self.prior = resource
        self.policy = policy
        changed = try bytes(resource["manifest"] as? Object ?? [:]) != bytes(manifest.value)
    }

    private static func sameRoute(_ a: Object,_ b: Object) -> Bool {
        a["method"] as? String == b["method"] as? String && a["path"] as? String == b["path"] as? String
    }

    private static func modelFields(_ operation: Object) -> [String:(values: Set<String>?, required: Bool)] {
        let schema = operation["inputSchema"] as? Object ?? [:]
        let sections = schema["properties"] as? [String:Object] ?? [:]
        var result: [String:(Set<String>?,Bool)] = [:]
        for (section, definition) in sections {
            guard let field = (definition["properties"] as? [String:Object])?["model"] else { continue }
            let required = (schema["required"] as? [String] ?? []).contains(section) &&
                (definition["required"] as? [String] ?? []).contains("model")
            result[section] = ((field["enum"] as? [String]).map(Set.init),required)
        }
        return result
    }

    private static func checkModelScope(prior: [Object],candidate: [Object]) throws {
        let modelValues = prior.flatMap { modelFields($0).values }
        let scope = modelValues.allSatisfy { $0.values != nil } ?
            Set(modelValues.flatMap { Array($0.values ?? []) }) : []
        for operation in candidate {
            let fields = modelFields(operation)
            for old in prior where sameRoute(old,operation) || old["name"] as? String == operation["name"] as? String {
                for (section, field) in modelFields(old) {
                    guard let original = field.values else { continue }
                    guard let candidate = fields[section], let allowed = candidate.values, allowed.isSubset(of:original),
                          !field.required || candidate.required else {
                        throw Failure("修订必须保留已配置的模型范围。",code:"revision_model_scope_changed")
                    }
                }
            }
            if !scope.isEmpty {
                for field in fields.values {
                    guard let allowed = field.values, allowed.isSubset(of:scope) else {
                        throw Failure("新定义包含原资源以外的模型。",code:"revision_model_scope_changed")
                    }
                }
            }
        }
    }
}

extension Engine {
    func provisioning(_ action: String,_ input: Object) throws -> Object {
        switch action {
        case "provisionSpec","provisionCapabilities":
            try provisionFields(input,[])
            return action == "provisionSpec" ? ResourceManifest.specification : ResourceManifest.capabilities
        case "provisionValidate","provisionSubmit","provisionRevise":
            let revising = action == "provisionRevise"
            try provisionFields(input,revising ? ["manifest","requestID","uri","revision"] :
                                action == "provisionSubmit" ? ["manifest","requestID"] : ["manifest"])
            do {
                guard let raw = input["manifest"] as? Object else { throw ManifestIssue("","需要 Manifest JSON 对象") }
                let manifest = try ResourceManifest(raw)
                if action == "provisionValidate" { return ["valid":true,"diagnostics":[]] }
                let requestID = try field(input,"requestID")
                guard let request = UUID(uuidString:requestID) else {
                    throw ManifestIssue("/requestID","请求 ID 须为 UUID")
                }
                return try submitManifest(manifest,request:request.uuidString,revisionInput:revising ? input : nil)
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

    private func submitManifest(_ manifest: ResourceManifest,request: String,revisionInput: Object?) throws -> Object {
        try pruneProvisioning()
        let hash = digest(try bytes(manifest.value))
        let target = try revisionInput.map { try field($0,"uri") }
        let baseRevision = try revisionInput.map { try field($0,"revision") }
        let submission = try target.map { digest(try bytes([$0,baseRevision ?? "",hash])) } ?? hash
        if let previous = try db.get(requestKind,request) {
            try require(previous["hash"] as? String == submission,"此请求 ID 已用于其他 Manifest")
            return provisionReceipt(try provisionDraft(previous))
        }
        guard try db.all(requestKind).count < 512 else {
            throw Failure("资源申请请求过多，请稍后重试",code:"provision_queue_full")
        }
        let time = provisionTime()
        let draft: Object = ["ticket":UUID().uuidString,"hash":hash,"state":"awaiting_approval","createdAt":time,
                             "expiresAt":time+pendingLifetime,"manifest":manifest.value]
        let ticket = try field(draft,"ticket")
        let record: (String) throws -> Void = { id in
            try self.db.put(requestKind,request,["ticket":id,"hash":submission,"createdAt":time],insertOnly:true)
        }
        if let target, let baseRevision {
            let revision = try ManifestRevision(engine:self,uri:target,revision:baseRevision,manifest:manifest)
            guard try db.all(draftKind).count < 256 else {
                throw Failure("资源申请记录已满，请稍后重试",code:"provision_queue_full")
            }
            let receipt = finishedDraft(draft,"ready",uri:target)
            let commit = {
                try self.db.put(draftKind,ticket,receipt,insertOnly:true)
                try record(ticket)
            }
            if revision.changed { try applyManifestRevision(manifest,revision:revision,commit:commit) }
            else { try db.transaction(commit) }
            return provisionReceipt(receipt)
        }
        // 只复用当前待批定义，避免把另一份实际账户配置默认为当前请求的授权。
        let drafts = try db.all(draftKind)
        let pending = drafts.filter { $0["state"] as? String == "awaiting_approval" }
        if let duplicate = pending.first(where:{ $0["hash"] as? String == hash }) {
            try record(field(duplicate,"ticket"))
            return provisionReceipt(duplicate)
        }
        guard pending.count < 8, drafts.count < 256 else {
            throw Failure("资源申请队列已满，请先处理待批准的申请",code:"provision_queue_full")
        }
        try db.transaction {
            try db.put(draftKind,ticket,draft,insertOnly:true)
            try record(ticket)
        }
        var reply = provisionReceipt(draft)
        reply["_wakeDesktop"] = true
        return reply
    }

    func nextProvision() throws -> Object {
        let drafts = try db.waitingProvisionDrafts(kind:draftKind,at:provisionTime())
        var draft = drafts.first
        if let raw = draft?["manifest"] as? Object {
            let manifest = try ResourceManifest(raw)
            if manifest.authentication != "none" {
                let candidates = try activeResources().compactMap { source -> Object? in
                    guard let uri = source["uri"] as? String, source["credentialRef"] is String,
                          try matchesProvisionCredential(source,manifest.resourceFields),
                          (try? credential(source)) != nil else { return nil }
                    let name = try db.get("presentation",uri)?["displayName"] as? String ?? uri
                    return ["uri":uri,"name":name,"revision":digest(try bytes(source))]
                }
                draft?["credentialSources"] = candidates
            }
        }
        let calls = try db.all("pending").filter { now() - ($0["created"] as? Int ?? 0) < approvalLifetime }
        return ["draft":draft as Any? ?? NSNull(),"approvalIDs":drafts.compactMap { $0["ticket"] as? String } +
                calls.compactMap { $0["id"] as? String }]
    }

    private func matchesProvisionCredential(_ source: Object,_ target: Object) throws -> Bool {
        var available = credentialScope(source)
        var requested = credentialScope(target)
        // 预设与 Manifest 来自不同目录，但凭证只发送到用户确认的同一 origin 与鉴权头。
        available["provider"] = nil
        requested["provider"] = nil
        let slash = CharacterSet(charactersIn:"/")
        available["path"] = (source["path"] as? String ?? "").trimmingCharacters(in:slash)
        requested["path"] = (target["path"] as? String ?? "").trimmingCharacters(in:slash)
        return try bytes(available) == bytes(requested)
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
        let secret: String?
        let shared: (reference: String, binding: String)?
        if let sourceURI = input["credentialSource"] as? String {
            try require(manifest.authentication != "none" && trimmed(input["secret"] as? String ?? "").isEmpty,
                        "请选择一种凭证来源")
            let source = try self.resource(sourceURI)
            guard try matchesProvisionCredential(source,resource) else {
                throw Failure("仅能复用同一服务地址和鉴权方式的凭证",code:"credential_scope_changed")
            }
            guard try digest(bytes(source)) == input["credentialRevision"] as? String else {
                throw Failure("已保存的凭证配置有变化，请重新选择",code:"credential_source_changed")
            }
            let usable = try credential(source)
            secret = usable.secret
            shared = (usable.reference,usable.binding)
        } else {
            secret = manifest.authentication == "none" ? nil : try normalizedSecret(input,resource:resource)
            shared = nil
        }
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
                var binding: Object = ["binding":digest(try bytes(resource))]
                if let shared {
                    binding["shared"] = shared.reference
                    binding["sourceBinding"] = shared.binding
                } else { binding["secret"] = secret }
                try vault.add(reference,try bytes(binding))
            }
            try changeResource(resource,policy:policy,stagedSeal:seal) {
                // 旧版本只能看到退役占位，无法把定义解释为带凭证的默认 GET。
                try db.put("resource",uri,["uri":uri,"retired":true],insertOnly:true)
                try db.put(manifestResourceKind,uri,resource,insertOnly:true)
                if let shared, let reference {
                    try db.put("credential-link",reference,["shared":shared.reference],insertOnly:true)
                }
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
                    input["localAccess"] == nil,"操作变更请让 Agent 修订当前 Manifest")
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
        try require(requiresStoredCredential(prior),"此资源不需要凭证")
        let secret = try normalizedSecret(input,resource:prior)
        _ = try authHeader(prior,secret)
        let policy = try policyForCredentialReplacement(prior,input)
        let updated = try saveManifestUpdate(prior,prior:prior,secret:secret,policy:policy) {
            try db.put("presentation",uri,[ "displayName":name.isEmpty ? manifestDisplayName(prior) : name])
        }
        var reply = try info(updated)
        reply["configurationChanged"] = true
        return reply
    }

    private func applyManifestRevision(_ manifest: ResourceManifest,revision: ManifestRevision,
                                       commit: () throws -> Void) throws {
        let prior = revision.prior
        // 原 Keychain 记录包含旧资源完整性摘要。以同一个密钥封存新版本，事务提交后才回收旧条目。
        let secret = manifest.authentication == "none" ? nil : try credential(prior).secret
        let resource = prior.merging(manifest.resourceFields) { _, new in new }
        _ = try saveManifestUpdate(resource,prior:prior,secret:secret,policy:revision.policy,commit:commit)
    }

    private func saveManifestUpdate(_ resource: Object,prior: Object,secret: String?,policy: Object?,
                                    commit: () throws -> Void) throws -> Object {
        let uri = try field(prior,"uri")
        var updated = resource
        let reference = secret == nil ? nil : UUID().uuidString
        updated["credentialRef"] = reference
        let seal = policy == nil ? nil : "access-" + UUID().uuidString
        let stage = UUID().uuidString
        let staged = [reference,seal].compactMap { $0 }
        try db.put(stagingKind,stage,["ticket":stage,"accounts":staged],insertOnly:true)
        do {
            if let secret, let reference {
                try vault.add(reference,try bytes(["secret":secret,"binding":digest(try bytes(updated))]))
            }
            try changeResource(updated,policy:policy,stagedSeal:seal) {
                try db.put(manifestResourceKind,uri,updated)
                try commit()
                try db.remove(stagingKind,stage)
            }
        } catch {
            staged.forEach(vault.remove)
            try? db.remove(stagingKind,stage)
            throw error
        }
        if let old = prior["credentialRef"] as? String { try? collectCredential(old) }
        return updated
    }

    private func manifestDisplayName(_ resource: Object) -> String {
        (resource["manifest"] as? Object)?["name"] as? String ?? "API 资源"
    }
}
