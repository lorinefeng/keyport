import Foundation
import CoreFoundation
import Security

final class Engine {
    typealias Transport = (String, String?, Object?, String?, Int, CustomEndpoint?) throws -> Data
    typealias VideoDownload = (String,String,URL,((Object) -> Void)?) throws -> Object
    struct Execution {
        // 只有在准备阶段已取齐凭证、且执行不再访问 SQLite 和钥匙串时，才离开决策队列。
        let background: Bool
        let perform: () throws -> Object
    }
    struct AuditedCall {
        let execution: Execution
        let record: (Result<Object,Error>) throws -> Object
        func run() throws -> Object { try record(Result { try execution.perform() }) }
    }
    enum Invocation {
        case answer(Object)
        case call(AuditedCall)
        func run() throws -> Object {
            switch self {
            case .answer(let answer): return answer
            case .call(let call): return try call.run()
            }
        }
    }
    let transport: Transport
    let videoDownload: VideoDownload
    let db: Store, vault: Vault, root: URL
    private let taskMediaCache: TaskMediaCache
    let provisionTime: () -> Int
    let grantCancellation = GrantCancellation()
    let runtime: URL
    let fixtureSecret = UUID().uuidString + UUID().uuidString
    private var fixtureDirectory: URL?
    private var fixture: Process?
    private var control: Pipe?
    let queue = DispatchQueue(label: "org.keyport.decision")
    var nextHistoryMaintenance = 0
    let fixtureResource: Object = ["uri":demoURI,"provider":"fixture","origin":"本机独立 HTTP 测试服务","path":"/studio","operation":"inspect","docs":"随应用提供的合成工作室目录"]
    init(root: URL = home, service: String = label, credentialVault: Vault? = nil, provisionTime: @escaping () -> Int = now,
         videoDownload: @escaping VideoDownload = downloadRecoveredVideo,
         transport: @escaping Transport = request) throws {
        self.transport = transport
        self.videoDownload = videoDownload
        self.provisionTime = provisionTime
        self.root = root
        taskMediaCache = TaskMediaCache(root:root)
        db = try Store(root)
        vault = credentialVault ?? Vault(service:service)
        let paths = [macDir.appendingPathComponent("keyport-node").path,"/opt/homebrew/bin/node","/usr/local/bin/node"]
        guard let path = paths.first(where: { FileManager.default.isExecutableFile(atPath:$0) }) else { throw Failure("PoC 需要本机 Node 22.20 或更高版本") }
        runtime = URL(fileURLWithPath:path).resolvingSymlinksInPath()
        try migratePendingProjects()
        try recoverProvisionStaging()
        try recoverCallReceipts()
        try recoverMediaSpool(root)
    }
    func fetch(_ url: String, header: String? = nil, body: Object? = nil, socket: String? = nil,
               limit: Int = 1_048_576, endpoint: CustomEndpoint? = nil) throws -> Data {
        try transport(url,header,body,socket,limit,endpoint)
    }
    func prepareDoctor() throws -> Execution {
        let fixture = try prepareExecution(fixtureResource,"inspect",[:],paid:false,progress:nil)
        return Execution(background:true) {
            let result = try fixture.perform()
            guard let sample = result["receipt"] as? String, UUID(uuidString:sample) != nil else {
                throw Failure("本机示例暂时无法返回回执",code:"gateway_fixture_unavailable")
            }
            return ["stage":"complete","receipt":sample,"upstream":"localFixture"]
        }
    }
    private func startFixture() throws -> String {
        if fixtureDirectory == nil {
            // Darwin 的 Unix socket 路径不适合放在可能很长的用户目录下。
            var template = Array("/tmp/keyport-fixture.XXXXXXXX".utf8CString)
            guard mkdtemp(&template) != nil else {
                throw Failure("无法创建本机试用目录",code:"gateway_fixture_unavailable")
            }
            fixtureDirectory = URL(fileURLWithPath:String(cString:template),isDirectory:true)
        }
        let socket = fixtureDirectory!.appendingPathComponent("loop.sock").path
        if fixture?.isRunning == true { return socket }
        try? FileManager.default.removeItem(atPath:socket)
        let p = Process(), pipe = Pipe()
        p.executableURL = runtime
        p.arguments = [assets.appendingPathComponent("fixture-server.mjs").path,socket]
        p.standardInput = pipe; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        p.environment = [:]
        do {
            try p.run()
            try pipe.fileHandleForWriting.write(contentsOf: Data((fixtureSecret + "\n").utf8))
            for _ in 0..<100 where !FileManager.default.fileExists(atPath:socket) { Thread.sleep(forTimeInterval:0.01) }
            try require(FileManager.default.fileExists(atPath:socket),"本机示例未启动")
        } catch {
            if p.isRunning { p.terminate() }
            throw Failure("本机示例未启动，请重开 KeyPort 后重试",code:"gateway_fixture_unavailable")
        }
        fixture = p; control = pipe
        return socket
    }
    deinit {
        try? control?.fileHandleForWriting.close()
        if let fixtureDirectory { try? FileManager.default.removeItem(at:fixtureDirectory) }
    }
    func resource(_ uri: String) throws -> Object {
        if uri == demoURI, try !db.demoHidden() { return fixtureResource }
        guard let r = try resourceRecord(uri), r["retired"] as? Bool != true else {
            throw Failure("资源不存在或已停用",code:"resource_not_found")
        }
        return r
    }
    func activeResources() throws -> [Object] {
        let active = try (db.all("resource") + db.all(manifestResourceKind)).filter { $0["retired"] as? Bool != true }
        return try db.demoHidden() ? active : [fixtureResource] + active
    }
    private func resourceRecord(_ uri: String) throws -> Object? {
        try db.get(manifestResourceKind,uri) ?? db.get("resource",uri)
    }
    private func storeResource(_ r: Object, _ uri: String) throws {
        try db.put(r["provider"] as? String == manifestProvider ? manifestResourceKind : "resource",uri,r)
    }
    func info(_ r: Object, includeConfiguration: Bool = false) throws -> Object {
        var d = descriptor(r)
        let uri = try field(r,"uri")
        let policyResult = Result { try accessPolicy(r) }
        let policy = (try? policyResult.get()) ?? nil
        let authorized = policy.map(accessOperations) ?? []
        let enabled = !authorized.isEmpty && (policy?["expiresAt"] as? Int ?? Int.max) > now()
        var storageError: Failure?
        if case .failure(let error) = policyResult { storageError = error as? Failure }
        let lockedPolicy = storageError.map(isUnreadableLegacyAuthorization) ?? false
        if includeConfiguration, r["credentialRef"] is String {
            do { _ = try credential(r) }
            catch { if storageError == nil { storageError = error as? Failure } }
        }
        let unavailable = storageError != nil
        d["access"] = unavailable ? "unavailable" : uri == demoURI || enabled ? "localAgents" : "approval"
        d["contractVersion"] = 1
        if r["discoverModels"] as? Bool == true {
            let proof = try db.get("model-discovery",uri)
            d["discoveryStatus"] = proof?["binding"] as? String == digest(try bytes(r)) ? "confirmed" : "pending"
        }
        if let name = ResourceManifest.modelListName(r["manifestOperations"] as? [Object] ?? []) {
            d["modelListOperation"] = name
        }
        let excluded = try db.get("model-exclusions",uri)?["models"] as? [String] ?? []
        if includeConfiguration || !excluded.isEmpty { d["excludedModels"] = excluded }
        d["operations"] = (d["operations"] as? [Object] ?? []).map { operation -> Object in
            var value = operationContract(operation)
            let name = operation["name"] as? String
            value["authorization"] = unavailable ? "unavailable" : uri == demoURI || (enabled && authorized.contains { $0["name"] as? String == name }) ? "authorized" : "approval"
            if name == "createVideo" { value["resultOperation"] = "getVideo" }
            if name == "chatStream" { value["responseMode"] = "stream" }
            if d["discoveryStatus"] as? String == "pending", ["chat","chatStream"].contains(name ?? "") {
                value["requiresDiscovery"] = "models"
            }
            return value
        }
        let presentation = try db.get("presentation",uri)
        d["displayName"] = presentation?["displayName"]
        if includeConfiguration {
            d["resourceIcon"] = presentation?["resourceIcon"]
            d["endpointConfiguration"] = credentialScope(r)
            d["hasCredential"] = uri != demoURI && r["credentialRef"] is String
            d["credentialRequired"] = requiresStoredCredential(r) && r["credentialRef"] == nil
            d["suggestedAccessSettings"] = try db.get("imported-access",uri)
            d["connectionURL"] = (r["origin"] as? String ?? "") + (r["path"] as? String ?? "")
            d["allowsAddressEdit"] = usesCustomURL(r["provider"] as? String ?? "") || ModelWire.forResource(r) != nil
            d["configurationRevision"] = digest(try bytes(r))
            d["accessNeedsRecovery"] = storageError?.code == "keychain_access_denied"
            if lockedPolicy { d["lockedAuthorizationRevision"] = try accessRevision(uri) }
            if let policy, !authorized.isEmpty {
                var settings: Object = ["operations":authorized.compactMap { $0["name"] as? String }]
                settings["expiresAt"] = policy["expiresAt"]
                settings["dailyLimit"] = policy["dailyLimit"]
                settings["tokenLimit"] = policy["tokenLimit"]
                d["localAccessSettings"] = settings
            }
        }
        return d
    }
    func localAccessPolicy(_ r: Object, options: Object? = nil, paid: Bool = false) throws -> Object {
        let available = (descriptor(r)["operations"] as? [Object] ?? []).filter {
            paid || $0["name"] as? String != "createVideo"
        }
        var policy: Object = ["version":3,"scope":"localAgents","allowedOperations":available]
        if let options {
            guard let names = options["operations"] as? [String], !names.isEmpty,
                  Set(names).count == names.count else { throw Failure("请至少选择一项操作") }
            let operations = available.filter { names.contains($0["name"] as? String ?? "") }
            try require(operations.count == names.count,"请选择可以直接授权的操作")
            policy["allowedOperations"] = operations
            if let limit = options["dailyLimit"] {
                guard let integer = limit as? Int, let number = limit as? NSNumber,
                      CFGetTypeID(number) != CFBooleanGetTypeID(), (1...dailyLimitCeiling).contains(integer) else {
                    throw Failure("每日总次数须为 1 到 \(dailyLimitCeiling.formatted())")
                }
                policy["dailyLimit"] = integer
            }
            if let limit = options["tokenLimit"] {
                guard let integer = tokenCount(limit), integer > 0,
                      names.contains(where:meteredOperations.contains) else {
                    throw Failure("请选择文本操作并填写有效的累计 Token 上限")
                }
                policy["version"] = 4
                policy["tokenLimit"] = integer
            }
            if let expiry = options["expiresAt"] {
                let time = now()
                guard let integer = expiry as? Int, let number = expiry as? NSNumber,
                      CFGetTypeID(number) != CFBooleanGetTypeID(), integer > time, integer <= time + 30 * 86400 else {
                    throw Failure("请选择 30 天内的到期时间")
                }
                policy["expiresAt"] = integer
            }
        }
        return policy
    }
    func changeResource(_ r: Object, policy: Object? = nil, stagedSeal: String? = nil,
                        update: () throws -> Void = {}) throws {
        let uri = try field(r,"uri")
        let seal = policy == nil ? nil : stagedSeal ?? "access-" + UUID().uuidString
        if let seal, var policy {
            policy["resourceHash"] = digest(try bytes(r))
            try vault.add(seal,try bytes(policy))
        }
        var previous: String?
        do {
            try db.transaction {
                previous = try db.get("access",uri)?["seal"] as? String
                try update()
                if let seal { try db.put("access",uri,["seal":seal]) }
                else { try db.remove("access",uri) }
            }
        } catch {
            if let seal { vault.remove(seal) }
            throw error
        }
        if let previous { vault.remove(previous) }
    }
    func accessPolicy(_ r: Object) throws -> Object? {
        guard let entry = try db.get("access",field(r,"uri")) else { return nil }
        let policy = try decode(vault.read(field(entry,"seal")))
        try require(try field(policy,"resourceHash") == digest(bytes(r)), "资源绑定发生变化，请重新授权")
        return policy
    }
    private func isUnreadableLegacyAuthorization(_ error: Failure) -> Bool {
        ["keychain_access_denied","keychain_item_missing"].contains(error.code)
    }
    private func accessRevision(_ uri: String) throws -> String? {
        guard let entry = try db.get("access",uri) else { return nil }
        return digest(try bytes(entry))
    }
    func policyForCredentialReplacement(_ prior: Object,_ input: Object) throws -> Object? {
        let authorization = input["replacementAuthorization"] as? Object
        if let authorization {
            let revision = try field(authorization,"revision")
            try require(try accessRevision(field(prior,"uri")) == revision,"授权已变化，请刷新后再保存")
        }
        do { return try accessPolicy(prior) }
        catch let error as Failure where isUnreadableLegacyAuthorization(error) {
            guard let options = authorization?["options"] as? Object else { throw error }
            try require(!trimmed(input["secret"] as? String ?? "").isEmpty,"请在同一次保存中录入 API Key")
            return try localAccessPolicy(prior,options:options)
        }
    }
    private func accessOperations(_ policy: Object) -> [Object] {
        switch policy["version"] as? Int ?? 1 {
        case 1,2: return policy["operations"] as? [Object] ?? []
        case 3,4:
            // 旧网关只读取 operations，回滚时不会按旧规则放行新版授权。
            return policy["allowedOperations"] as? [Object] ?? []
        default: return []
        }
    }
    func preauthorized(_ r: Object, _ op: String) throws -> Object? {
        guard let policy = try accessPolicy(r), (policy["expiresAt"] as? Int ?? Int.max) > now() else { return nil }
        if op == "createVideo", ![2,3].contains(policy["version"] as? Int ?? 1) { return nil }
        let current = (descriptor(r)["operations"] as? [Object] ?? []).first { $0["name"] as? String == op }
        guard let current, var approved = accessOperations(policy).first(where:{ $0["name"] as? String == op }) else { return nil }
        if op == "chat", r["provider"] as? String == modelProvider,
           var input = approved["input"] as? Object, input["model"] as? String == "模型 ID" {
            // 构建 6 曾缩短字段说明，类型和授权范围与构建 4 相同。
            input["model"] = "模型列表中的 ID"
            approved["input"] = input
        }
        return try bytes(approved) == bytes(current) ? policy : nil
    }
    func reserveLocalCall(_ r: Object, _ op: String, policy: Object) throws {
        // 以 UTC 日为周期。重试、重启、换密钥和重新授权沿用同一个计数。
        // 每个操作不再设默认的每日次数上限；只有用户在授权范围里填写的每日总次数才拦截。
        let resource = try field(r,"uri")
        let day = now() / 86400
        let id = resource + "/" + (["chat","chatStream"].contains(op) ? "chat" : op)
        try db.transaction {
            if let maximum = policy["dailyLimit"] as? Int {
                let rows = try db.all("direct-usage",idPrefix:resource + "/")
                let total = rows.filter { $0["day"] as? Int == day }.reduce(0) { $0 + ($1["used"] as? Int ?? 0) }
                guard total < maximum else { throw Failure("此资源已达到每日 \(maximum) 次调用总上限",code:"quota_exceeded") }
            }
            let previous = try db.get("direct-usage",id)
            let used = previous?["day"] as? Int == day ? (previous?["used"] as? Int ?? 0) : 0
            try db.put("direct-usage",id,["day":day,"used":used + 1])
        }
    }
    func availableSlug(for endpoint: CustomEndpoint) throws -> String {
        let host = endpoint.host.replacingOccurrences(of:#"[^a-z0-9]+"#,with:"-",options:.regularExpression)
            .trimmingCharacters(in:CharacterSet(charactersIn:"-"))
        let rootSlug = String((host.first?.isLetter == true ? host : "api-" + host).prefix(40))
        return try availableSlug(rootSlug)
    }
    func availableSlug(_ rootSlug: String) throws -> String {
        var slug = rootSlug
        var index = 2
        while try "keyport://api/" + slug == demoURI || db.get("resource","keyport://api/" + slug) != nil {
            slug = rootSlug + "-" + String(index)
            index += 1
        }
        return slug
    }
    func credentialScope(_ r: Object) -> Object {
        ["provider":r["provider"] ?? "", "origin":r["origin"] ?? "",
         "authKind":r["authKind"] ?? "header", "name":(r["header"] as? String ?? "").lowercased(),
         "prefix":r["prefix"] ?? ""]
    }
    func credential(_ r: Object) throws -> (reference: String, binding: String, secret: String) {
        let id = try field(r,"credentialRef")
        let link = try decode(vault.read(id))
        let binding = digest(try bytes(r))
        try require(link["binding"] as? String == binding,"凭证与端点绑定不匹配")
        if let master = link["shared"] as? String {
            let original = try decode(vault.read(master))
            let originalBinding = try field(original,"binding")
            try require(link["sourceBinding"] as? String == originalBinding,"共享凭证绑定不匹配")
            return (master,originalBinding,try field(original,"secret"))
        }
        return (id,binding,try field(link,"secret"))
    }
    func importCredential(_ m: Object, _ r: Object) throws -> (secret: String, shared: (String,String)?) {
        guard let source = m["shareCredentialFrom"] as? String, !source.isEmpty else {
            return (try normalizedSecret(m,resource:r),nil)
        }
        try require(m["action"] as? String == "add" && (m["secret"] as? String ?? "").isEmpty,"请选择一种凭证来源")
        let from = try resource(source)
        try require(try bytes(credentialScope(from)) == bytes(credentialScope(r)),"仅能在同一服务端点和鉴权方式下共享凭证")
        let usable = try credential(from)
        return (usable.secret,(usable.reference,usable.binding))
    }
    func collectCredential(_ id: String) throws {
        let link = try db.get("credential-link",id)?["shared"] as? String
        try db.remove("credential-link",id)
        let links = try db.all("credential-link")
        if !links.contains(where:{ $0["shared"] as? String == id }) { vault.remove(id) }
        if let link, !links.contains(where:{ $0["shared"] as? String == link }) {
            let active = try (db.all("resource") + db.all(manifestResourceKind)).contains {
                guard $0["credentialRef"] as? String == link else { return false }
                return $0["retired"] as? Bool != true || (try? db.get("retired-undo",$0["uri"] as? String ?? "")) != nil
            }
            if !active { vault.remove(link) }
        }
    }
    func add(_ m: Object) throws -> Object {
        let provider = try field(m,"provider"), edit = m["action"] as? String == "editResource"
        let replace = edit || m["action"] as? String == "replace"
        let custom = try usesCustomURL(provider) && !replace ? validateCustom(m) : nil
        let preset = !replace && custom == nil ? try loadTemplate(provider,endpoint:m["endpoint"] as? String ?? m["region"] as? String) : nil
        var slug = trimmed(m["slug"] as? String ?? "")
        if slug.isEmpty, let custom { slug = try availableSlug(for:CustomEndpoint(field(custom,"origin"))) }
        if slug.isEmpty, preset != nil { slug = try availableSlug(provider) }
        try require(matches(slug,#"[a-z][a-z0-9-]{0,47}"#), "资源标识只接受小写英文、数字和连字符")
        let uri = "keyport://api/" + slug
        let prior = try db.get("resource",uri)
        try require(uri != demoURI && (replace ? prior != nil && prior?["retired"] as? Bool != true : prior == nil), "此标识已使用或资源已停用")
        guard var r = prior ?? custom ?? preset else { throw Failure("服务预设不存在") }
        if edit { r = try connectionDraft(r,m) }
        if r["version"] as? Int == 1 && provider == "vidu", m["region"] as? String == "cn" {
            r["origin"] = "https://api.vidu.cn"
            r["docs"] = "https://platform.vidu.cn/docs/api-reference/video-models/vidu-q1/text-to-video"
        }
        if let prior {
            try require(prior["provider"] as? String == provider && (edit || prior["origin"] as? String == r["origin"] as? String),
                        "更换服务或区域请使用新的资源标识")
        }
        let addressChanged = prior != nil && (prior?["origin"] as? String != r["origin"] as? String ||
                                              prior?["path"] as? String != r["path"] as? String)
        let authenticationChanged = prior != nil && prior?["authKind"] as? String != r["authKind"] as? String
        let name = m["displayName"] != nil || edit ? try validatedDisplayName(m) : nil
        let operationsChanged = edit && m["operations"] != nil
        if edit, !addressChanged, !operationsChanged, trimmed(m["secret"] as? String ?? "").isEmpty {
            try writeDisplayName(name ?? "",uri)
            return try info(r)
        }
        let id = UUID().uuidString
        r["uri"] = uri
        let hadAccess = try prior != nil && db.get("access",uri) != nil
        let policy: Object?
        if let prior {
            if addressChanged || operationsChanged || authenticationChanged {
                policy = m["localAccess"] as? Bool == true ? try localAccessPolicy(r,options:m["options"] as? Object) : nil
            } else if m["localAccess"] as? Bool != false, var saved = try policyForCredentialReplacement(prior,m) {
                let operations = accessOperations(saved).filter { $0["name"] as? String != "createVideo" }
                saved.removeValue(forKey:"operations")
                saved["version"] = saved["tokenLimit"] == nil ? 3 : 4
                saved["allowedOperations"] = operations
                policy = operations.isEmpty ? nil : saved
            } else {
                policy = nil
            }
        } else {
            policy = m["localAccess"] as? Bool == true ? try localAccessPolicy(r,paid:m["quoteConfirmed"] as? Bool == true) : nil
        }
        var shared: (String,String)?
        let storesCredential = requiresStoredCredential(r)
        if storesCredential {
            let reference: (secret: String, shared: (String,String)?)
            if operationsChanged, !addressChanged, let prior, trimmed(m["secret"] as? String ?? "").isEmpty {
                let priorCredential = try credential(prior)
                let existing = try db.get("credential-link",prior["credentialRef"] as? String ?? "")?["shared"] as? String
                reference = (priorCredential.secret,existing == nil ? nil : (priorCredential.reference,priorCredential.binding))
            } else {
                reference = try importCredential(m,r)
            }
            let secret = reference.secret
            shared = reference.shared
            if provider == "vidu", m["deferConnectionTest"] as? Bool != true {
                do { _ = try fetch(field(r,"origin") + "/ent/v2/tasks?pager.pagesz=1",header:authHeader(r,secret)) }
                catch let error as Failure where error.code == "upstream_auth" || error.message == "上游 HTTP 401" {
                    throw Failure("Vidu 拒绝此凭证（401）。请核对密钥签发站点与密钥内容；此次未保存或生成。",code:"upstream_auth")
                }
            }
            r["credentialRef"] = id
            var binding: Object = ["binding":digest(try bytes(r))]
            if let shared { binding["shared"] = shared.0; binding["sourceBinding"] = shared.1 }
            else { binding["secret"] = secret }
            try vault.add(id, try bytes(binding))
        }
        do {
            try changeResource(r,policy:policy) {
                try db.put("resource",uri,r,insertOnly:!replace)
                if let shared { try db.put("credential-link",id,["shared":shared.0],insertOnly:true) }
                if let name { try writeDisplayName(name,uri) }
            }
        } catch { if storesCredential { vault.remove(id) }; throw error }
        if let old = prior?["credentialRef"] as? String { try? collectCredential(old) }
        var result = try info(r)
        if addressChanged || operationsChanged || authenticationChanged {
            result["message"] = policy == nil ? "已保存。调用前可在此设置授权范围。" : "已保存并授权"
            result["configurationChanged"] = true
        } else if edit {
            result["configurationChanged"] = true
        }
        if hadAccess, policy == nil, !addressChanged, m["localAccess"] as? Bool != false {
            result["message"] = "凭证已更新。直接授权需重新设置。"
        }
        return result
    }
    private func connectionDraft(_ original: Object, _ input: Object) throws -> Object {
        if let expected = input["configurationRevision"] as? String {
            try require(expected == digest(bytes(original)), "资源已被更新，请重新打开编辑栏")
        }
        let origin = try field(original,"origin")
        let path = original["path"] as? String ?? ""
        let url = input["origin"] as? String ?? origin + path
        let provider = try field(original,"provider")
        let addsKey = usesCustomURL(provider) && original["authKind"] as? String == "none" &&
            !trimmed(input["secret"] as? String ?? "").isEmpty
        if trimmed(url) == origin + path, input["operations"] == nil, !addsKey { return original }
        let endpoint = try CustomEndpoint(url)
        let changed = endpoint.origin != origin || endpoint.path != path
        guard changed || addsKey || input["operations"] != nil else { return original }
        if changed {
            try require(usesCustomURL(provider) || ModelWire.forResource(original) != nil, "此服务使用固定的 API 地址")
            try require(usesCustomURL(provider) || endpoint.origin.hasPrefix("https://"), "此服务的 API 地址需要 HTTPS")
            try require(original["authKind"] as? String == "none" || !trimmed(input["secret"] as? String ?? "").isEmpty, "请为新地址填入 API Token")
        }
        var draft = original
        draft["origin"] = endpoint.origin
        draft["path"] = endpoint.path
        if addsKey {
            draft.removeValue(forKey:"authKind")
            draft["header"] = "Authorization"
            draft["prefix"] = "Bearer "
        }
        if let operations = input["operations"] {
            try require(provider == "custom","操作定义仅适用于自定义 API")
            draft["customOperations"] = try validatedOperations(operations,endpoint:endpoint,
                queryCredential:original["authKind"] as? String == "query" ? original["header"] as? String : nil)
            draft.removeValue(forKey:"discoverModels")
        } else if changed, let operations = original["customOperations"] as? [Object] {
            let prefix = path == "/" ? "" : path
            draft["customOperations"] = try operations.map { operation -> Object in
                let opPath = try field(operation,"path")
                try require(prefix.isEmpty || opPath == prefix || opPath.hasPrefix(prefix + "/"), "操作路径超出原 API 地址")
                var rebased = operation
                rebased["path"] = try CustomEndpoint(endpoint.origin + endpoint.path,
                                                     pathSuffix:String(opPath.dropFirst(prefix.count))).path
                return rebased
            }
        }
        return draft
    }
    private func validatedDisplayName(_ input: Object) throws -> String {
        let name = trimmed(input["displayName"] as? String ?? "")
        try require(name.utf8.count <= 120 && !name.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains),
                    "请输入不超过 120 字节的显示名称")
        return name
    }
    private func writeDisplayName(_ name: String, _ uri: String) throws {
        try writePresentation(name.isEmpty ? nil : name,field:"displayName",uri:uri)
    }
    private func writePresentation(_ value: String?,field: String,uri: String) throws {
        var presentation = try db.get("presentation",uri) ?? [:]
        presentation[field] = value
        if presentation.isEmpty { try db.remove("presentation",uri) }
        else { try db.put("presentation",uri,presentation) }
    }
    func normalizedSecret(_ input: Object, resource: Object) throws -> String {
        var secret = try field(input,"secret")
        let provider = try field(resource,"provider")
        let custom = usesCustomURL(provider) || provider == manifestProvider
        if custom || resource["version"] as? Int == 2 {
            secret = trimmed(secret)
            if resource["prefix"] as? String == "Bearer ", secret.lowercased().hasPrefix("bearer ") {
                secret = trimmed(String(secret.dropFirst("Bearer ".count)))
            }
        }
        let minimumLength = custom ? 1 : 8
        try require((minimumLength...4096).contains(secret.utf8.count) && secret.utf8.allSatisfy { $0 >= 33 && $0 < 127 }, "凭证长度或格式无效")
        return secret
    }
    func prepareConnectionTest(_ input: Object) throws -> () throws -> Object {
        let saved = try (input["uri"] as? String).map { try self.resource($0) }
        let provider = try saved.map { try field($0,"provider") } ?? field(input,"provider")
        let resource = try saved.map { try connectionDraft($0,input) } ??
            (usesCustomURL(provider) ? validateCustom(input) : loadTemplate(provider,endpoint:input["endpoint"] as? String))
        if provider == "quickchart" {
            let url = try field(resource,"origin") + "/qr?text=KeyPort"
            return { [self] in
                _ = try fetch(url)
                return ["message":"连接成功"]
            }
        }
        let secret: String
        if resource["authKind"] as? String == "none" {
            secret = ""
        } else if let saved, trimmed(input["secret"] as? String ?? "").isEmpty {
            guard !requiresStoredCredential(saved) || saved["credentialRef"] is String else {
                throw Failure("此资源需要先在 KeyPort 编辑页保存 API Key",code:"credential_required")
            }
            secret = try credential(saved).secret
        } else {
            secret = try importCredential(input.merging(["action":"add"]){ _, new in new },resource).secret
        }
        return { [self] in try performConnectionTest(resource,provider:provider,secret:secret) }
    }
    /// 读取上游实际支持的模型列表。Manifest 资源使用声明的只读模型列表操作，不经过 Agent 授权。
    func prepareModelList(_ input: Object) throws -> () throws -> Object {
        let r = try resource(try field(input,"uri"))
        guard let raw = r["manifest"] as? Object else {
            throw Failure("此资源没有可读取的模型列表",code:"unsupported_capability")
        }
        let manifest = try ResourceManifest(raw)
        guard let operation = manifest.modelListOperation else {
            throw Failure("此资源的 Manifest 没有声明只读模型列表操作",code:"unsupported_capability")
        }
        try require(manifest.authentication == "none" || r["credentialRef"] is String,
                    "请先在 KeyPort 编辑页保存 API Key")
        let secret = manifest.authentication == "none" ? "" : try credential(r).secret
        let header = manifest.authentication == "none" ? nil : try authHeader(r,secret)
        return {
            let answer = try executeManifestRequest(operation:operation,input:[:],endpoint:manifest.endpoint,secret:secret,
                                                    header:header,requestID:nil,root:self.root,progress:nil)
            return ["models":manifestModelIDs(answer["data"]),"operation":operation.name]
        }
    }
    func saveModelExclusions(_ input: Object) throws -> Object {
        let uri = try field(input,"uri"), r = try resource(uri)
        try require(uri != demoURI,"演示资源固定")
        guard let names = input["models"] as? [String], names.count <= 2048,
              names.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 256 &&
                  !$0.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) }) else {
            throw Failure("模型名称无效")
        }
        var unique = [String](), seen = Set<String>()
        for name in names where seen.insert(name).inserted { unique.append(name) }
        if unique.isEmpty { try db.remove("model-exclusions",uri) }
        else { try db.put("model-exclusions",uri,["models":unique]) }
        return try info(r,includeConfiguration:true)
    }
    private func performConnectionTest(_ resource: Object, provider: String, secret: String) throws -> Object {
        if provider == manifestProvider {
            // 连接测试固定探测已保存的 Base URL：Manifest 声明了哪些操作、是否改过结构，都不影响这一步。
            let endpoint = try CustomEndpoint(try field(resource,"origin") + (resource["path"] as? String ?? ""))
            let header = resource["authKind"] as? String == "none" ? nil : try authHeader(resource,secret)
            let status = try probeStatus(endpoint.origin + endpoint.path,header:header,endpoint:endpoint)
            if (200..<300).contains(status) { return ["message":"连接成功"] }
            if status == 404 || (300..<400).contains(status) { return ["message":"地址可达（HTTP \(status)）"] }
            if [401,403].contains(status) {
                return ["message":"地址可达，凭证未确认（HTTP \(status)）","verified":false]
            }
            return ["message":"地址可达，上游返回 HTTP \(status)","verified":false]
        }
        if provider == "vidu" {
            _ = try upstreamJSON(resource,path:"/ent/v2/tasks",secret:secret,query:[URLQueryItem(name:"pager.pagesz",value:"1")])
            return ["message":"连接成功"]
        }
        if let model = ModelWire.forResource(resource) {
            if resource["discoverModels"] as? Bool == true {
                do {
                    let ids = try availableModels(resource,model:model,secret:secret)
                    return ["message":"连接成功，查询到 \(ids.count) 个模型","models":ids]
                } catch let error as Failure where ["upstream_http","operation_failed"].contains(error.code)
                    && !["401","403"].contains(where:error.message.contains)
                    && (error.message.hasPrefix("上游 HTTP ") || error.message == "上游未返回此协议的模型列表") {
                    return ["message":"地址可达，尚未确认 API","verified":false]
                }
            }
            try require(provider == modelProvider || resource["hasModels"] as? Bool == true,"此服务未配置只读模型列表")
            let ids = try availableModels(resource,model: model,secret:secret)
            return ["message":"连接成功，查询到 \(ids.count) 个模型","models":ids]
        }
        try require(provider == "custom" || resource["protocol"] as? String == "json-read","此服务未配置只读测试")
        if let declared = resource["customOperations"] as? [Object] {
            guard let read = declared.first(where:{ $0["method"] as? String == "GET" && ($0["input"] as? [String:String])?.isEmpty == true }) else {
                throw Failure("请添加一项无需参数的 GET 操作以测试连接")
            }
            _ = try upstreamJSON(resource,path:field(read,"path"),secret:secret)
        } else { _ = try upstreamJSON(resource,path:field(resource,"path"),secret:secret) }
        return ["message":"连接成功"]
    }
    private func availableModels(_ resource: Object, model: ModelWire, secret: String) throws -> [String] {
        let path = model.pathBase(resource) + "/models"
        var query = [URLQueryItem](), result = [String]()
        var seen = Set<String>(), cursors = Set<String>()
        for _ in 0..<30 {
            let response = try upstreamJSON(resource,path:path,secret:secret,query:query)
            result += try model.models(response).filter { seen.insert($0).inserted }
            let next: URLQueryItem?
            switch model {
            case .gemini:
                next = (response["nextPageToken"] as? String).flatMap { $0.isEmpty ? nil : URLQueryItem(name:"pageToken",value:$0) }
            case .anthropic where response["has_more"] as? Bool == true:
                next = URLQueryItem(name:"after_id",value:try field(response,"last_id"))
            default: next = nil
            }
            guard let next, let cursor = next.value else { return result }
            try require(cursors.insert(cursor).inserted,"上游重复返回同一页模型")
            query = [next]
        }
        throw Failure("上游模型列表超过查询上限")
    }
    func upstreamJSON(_ resource: Object, path: String, secret: String, body: Object? = nil, query: [URLQueryItem] = []) throws -> Object {
        let base = try field(resource,"origin") + path
        let endpoint = try usesCustomURL(field(resource,"provider")) ? CustomEndpoint(base) : nil
        var url = base
        if !query.isEmpty {
            guard var parts = URLComponents(string:base) else { throw Failure("操作端点格式无效") }
            parts.queryItems = query
            guard let absolute = parts.url?.absoluteString, absolute.utf8.count <= 8192 else { throw Failure("查询参数或地址超出限制") }
            url = absolute
        }
        var headers = [String]()
        switch resource["authKind"] as? String ?? "header" {
        case "query": url = try authURL(url,field(resource,"header"),secret)
        case "header": headers.append(try authHeader(resource,secret))
        case "none": break
        default: throw Failure("资源鉴权类型无效")
        }
        let extras = resource["wireHeaders"] as? [String:String] ?? [:]
        for (name,value) in extras.sorted(by:{ $0.key < $1.key }) {
            try require(name.lowercased() != (resource["header"] as? String)?.lowercased(),"端点鉴权头重复")
            headers.append(try checkedHeader(name,value))
        }
        return try verifiedJSON(fetch(url,header:headers.isEmpty ? nil : headers.joined(separator:"\n"),
                                      body:body,endpoint:endpoint),secret:secret)
    }
    func validate(_ r: Object, _ op: String, _ input: Object) throws {
        if let raw = r["manifest"] as? Object {
            let manifest = try ResourceManifest(raw)
            guard let operation = manifest.operations.first(where:{ $0.name == op }) else {
                throw Failure("资源不支持该操作",code:"operation_not_found")
            }
            try operation.validate(input)
            try requireAllowedModel(r,input)
            return
        }
        let ops = descriptor(r)["operations"] as? [Object] ?? []
        guard let definition = ops.first(where:{ $0["name"] as? String == op }) else {
            throw Failure("资源不支持该操作",code:"operation_not_found")
        }
        if let fields = definition["input"] as? [String:String], r["customOperations"] != nil {
            try validateCustomInput(input,fields:fields)
        } else if op == "createVideo" {
            let prompt = try field(input,"prompt")
            try require(input.count == 1 && prompt.count <= 500, "只接受最长 500 字的 prompt")
        } else if op == "renderQR" {
            let text = try field(input,"text")
            try require(input.count == 1 && text.utf8.count <= 256,"只接受 1 至 256 字节公开文本")
        } else if op == "chat" || op == "chatStream" {
            let model = try field(input,"model"), prompt = try field(input,"prompt")
            try require(input.count == 2 && model.utf8.count <= 256 && prompt.utf8.count <= 8000, "请提供模型 ID 和不超过 8000 字节的消息")
        } else { try require(input.isEmpty, "此操作无需参数") }
        try requireAllowedModel(r,input)
    }
    /// 用户在编辑页取消勾选的模型立即停用。名单独立于资源记录保存，改它不影响凭证和授权绑定。
    private func requireAllowedModel(_ r: Object, _ input: Object) throws {
        guard let excluded = try db.get("model-exclusions",field(r,"uri"))?["models"] as? [String], !excluded.isEmpty else { return }
        var requested = [String]()
        func collect(_ value: Any,_ depth: Int) {
            guard depth <= 10 else { return }
            if let object = value as? Object {
                for (key,item) in object {
                    if key.lowercased() == "model", let model = item as? String { requested.append(model) }
                    collect(item,depth + 1)
                }
            } else if let array = value as? [Any] {
                for item in array { collect(item,depth + 1) }
            }
        }
        collect(input,0)
        if let blocked = requested.first(where:excluded.contains) {
            throw Failure("模型 \(blocked) 已被用户在 KeyPort 中停用",code:"model_excluded")
        }
    }
    func execute(_ r: Object, _ op: String, _ input: Object, paid: Bool, progress: ((Object) -> Void)? = nil) throws -> Object {
        try prepareExecution(r,op,input,paid:paid,progress:progress).perform()
    }
    func prepareExecution(_ r: Object, _ op: String, _ input: Object, paid: Bool,
                          progress: ((Object) -> Void)?, meter: ModelCallMeter? = nil,
                          outputLimit: Int = modelOutputLimit, requestID: String? = nil) throws -> Execution {
        try validate(r,op,input)
        let uri = try field(r,"uri")
        if let raw = r["manifest"] as? Object {
            let manifest = try ResourceManifest(raw)
            guard let operation = manifest.operations.first(where:{ $0.name == op }) else {
                throw Failure("资源不支持该操作",code:"operation_not_found")
            }
            let secret = manifest.authentication == "none" ? "" : try credential(r).secret
            let header = manifest.authentication == "none" ? nil : try authHeader(r,secret)
            let resourceBinding = try digest(bytes(r))
            return Execution(background:true) { [root,taskMediaCache] in
                try executeManifestRequest(operation:operation,input:input,endpoint:manifest.endpoint,secret:secret,
                                           header:header,requestID:requestID,root:root,progress:progress,
                                           taskCache:taskMediaCache,resourceBinding:resourceBinding)
            }
        }
        if uri == demoURI {
            let socket = try startFixture()
            let header = try checkedHeader("Authorization","Bearer " + fixtureSecret)
            return Execution(background:true) { [self] in
                let data = try fetch("http://fixture.invalid/studio",header:header,socket:socket)
                return try verifiedJSON(data,secret:fixtureSecret)
            }
        }
        if op == "renderQR" {
            var u = URLComponents(string:"https://quickchart.io/qr")!
            u.queryItems = [URLQueryItem(name:"size",value:"320"),URLQueryItem(name:"format",value:"png"),URLQueryItem(name:"text",value:try field(input,"text"))]
            let url = u.url!.absoluteString
            return Execution(background:true) { [root] in
                try retrieveMedia(url:url,method:"GET",body:nil,contentType:nil,endpoint:nil,header:nil,secret:"",
                                  mediaType:"image/png",root:root,limit:nil,progress:progress)
            }
        }
        let secret = r["authKind"] as? String == "none" ? "" : try credential(r).secret
        let discovers = r["discoverModels"] as? Bool == true
        if discovers, op != "models" {
            let saved = try db.get("model-discovery",uri)
            let valid = saved?["binding"] as? String == digest(try bytes(r))
            guard valid, let models = saved?["models"] as? [String], let selected = input["model"] as? String, models.contains(selected) else {
                throw Failure("请先读取此资源的模型列表，再选择返回的模型调用",code:"model_discovery_required")
            }
        }
        if op == "createVideo" {
            return Execution(background:false) { [self] in
                try submitLegacyVideo(r,input,secret:secret,paid:paid)
            }
        }
        if op == "getVideo" {
            let origin = try field(r,"origin")
            let header = try authHeader(r,secret)
            let id = try existingTask(uri,origin:origin,header:header,secret:secret)
            try require(matches(id,#"[A-Za-z0-9_-]{1,128}"#),"上游任务号无效")
            return Execution(background:true) { [self] in
                try readLegacyVideo(origin:origin,id:id,header:header,secret:secret,progress:progress)
            }
        }
        return Execution(background:true) { [self] in
            if let operations = r["customOperations"] as? [Object],
               let selected = operations.first(where:{ $0["name"] as? String == op }) {
                let post = try field(selected,"method") == "POST"
                let types = selected["input"] as? [String:String] ?? [:]
                let query: [URLQueryItem] = post ? [] : input.keys.sorted().map { key in
                    let value = types[key] == "boolean" ? (input[key] as? Bool == true ? "true" : "false") : input[key].map { String(describing:$0) }
                    return URLQueryItem(name:key,value:value)
                }
                let result = try upstreamJSON(r,path:field(selected,"path"),secret:secret,body:post ? input : nil,query:query)
                return projectResponse(result) as? Object ?? [:]
            }
            if let model = ModelWire.forResource(r) {
                if op == "models" {
                    return ["models":try availableModels(r,model:model,secret:secret)]
                }
                let request = try model.chatRequest(r,input,limit:outputLimit)
                if let requested = input["model"] as? String { meter?.useRequestedModel(requested,secret:secret) }
                meter?.begin()
                defer { meter?.finish() }
                if op == "chatStream" { return try modelStream(r,request,secret:secret,meter:meter,emit:progress ?? { _ in }) }
                let response = try upstreamJSON(r,path:request.path,secret:secret,body:request.body)
                meter?.receive(response,wire:model)
                return ["text":try model.chatText(response)]
            }
            let obj = try upstreamJSON(r,path:field(r,"path"),secret:secret)
            if op == "models" { return ["models":(obj["data"] as? [Object] ?? []).compactMap { $0["id"] as? String }] }
            return projectResponse(obj) as? Object ?? [:]
        }
    }
    private func submitLegacyVideo(_ r: Object,_ input: Object,secret: String,paid: Bool) throws -> Object {
        let uri = try field(r,"uri"), origin = try field(r,"origin")
        let header = try authHeader(r,secret)
        try require(paid, "付费操作仅限已核价的固定程序")
        // Keychain 中的唯一占位在联网之前落地。未知结果和进程崩溃都不能重新提交。
        try vault.add("phase-one-paid-reservation",try bytes(["uri":uri,"usdCents":100,"time":now(),"promptHash":digest(Data((try field(input,"prompt")).utf8))]))
        let body: Object = ["model":"viduq1","duration":5,"resolution":"1080p","audio":false,"off_peak":false,"prompt":try field(input,"prompt")]
        let result = try verifiedJSON(fetch(origin + "/ent/v2/text2video",header:header,body:body),secret:secret)
        let id = try field(result,"task_id")
        try require(matches(id,#"[A-Za-z0-9_-]{1,128}"#), "任务号无效；预算已预留")
        try db.put("task",uri,["id":id],insertOnly:true)
        return ["task":String(digest(Data(id.utf8)).prefix(12)),"state":"submitted"]
    }

    private func readLegacyVideo(origin: String,id: String,header: String,secret: String,
                                 progress: ((Object) -> Void)?) throws -> Object {
        let result = try verifiedJSON(fetch(origin + "/ent/v2/tasks/" + id + "/creations",header:header),secret:secret)
        try require(try field(result,"id") == id, "上游返回了不同的任务号")
        let state = try field(result,"state")
        try require(states.contains(state), "未识别的任务状态")
        var output: Object = ["state":state,"task":String(digest(Data(id.utf8)).prefix(12))]
        if let credits = result["credits"] as? Int { output["credits"] = credits }
        if state == "success" {
            guard let raw = (result["creations"] as? [Object])?.first?["url"] as? String, !raw.isEmpty else {
                throw Failure("原任务显示成功，但上游还未提供视频地址")
            }
            let video = try videoDownload(mediaURL(raw),secret,root,progress)
            output.merge(video) { previous,_ in previous }
        }
        return output
    }
    // 只能在已批准的 getVideo 中调用。恢复路径始终只发 GET。
    func existingTask(_ uri: String, origin: String, header: String, secret: String) throws -> String {
        if let task = try db.get("task",uri) { return try field(task,"id") }
        let reservation = try decode(vault.read("phase-one-paid-reservation"))
        guard reservation["uri"] as? String == uri, let timestamp = reservation["time"] as? Int else {
            throw Failure("此资源没有可核对的提交")
        }
        let iso = ISO8601DateFormatter()
        let from = iso.string(from:Date(timeIntervalSince1970:Double(timestamp-60)))
        let to = iso.string(from:Date(timeIntervalSince1970:Double(timestamp+120)))
        var parts = URLComponents(string:origin + "/ent/v2/tasks")!
        parts.queryItems = [URLQueryItem(name:"created_at.from",value:from),URLQueryItem(name:"created_at.to",value:to),
                            URLQueryItem(name:"pager.pagesz",value:"100")]
        guard let url = parts.url else { throw Failure("无法构造核对请求") }
        let reply = try verifiedJSON(fetch(url.absoluteString,header:header),secret:secret)
        guard let tasks = reply["tasks"] as? [Object], (reply["next_page_token"] as? String ?? "").isEmpty else { throw Failure("上游任务窗口不完整，保持原占位") }
        var known = Set<String>()
        if let hash = reservation["promptHash"] as? String { known.insert(hash) }
        else {
            // 旧占位只含时间和 URI；补用仍可验证的原始创建授权。
            for g in try db.all("grant") where g["uri"] as? String == uri && g["operation"] as? String == "createVideo" {
                guard let id = g["id"] as? String, let seal = try? vault.read("grant-" + id),
                      seal == Data(digest(try bytes(g)).utf8), let prompt = (g["input"] as? Object)?["prompt"] as? String else { continue }
                known.insert(digest(Data(prompt.utf8)))
            }
        }
        try require(known.count==1,"无法唯一确定原提交参数")
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        let candidates = tasks.filter { t in
            guard t["model"] as? String == "viduq1", let prompt = t["prompt"] as? String, known.contains(digest(Data(prompt.utf8))),
                  let raw = t["created_at"] as? String, let date = frac.date(from:raw) ?? iso.date(from:raw) else { return false }
            return (Double(timestamp-60)...Double(timestamp+120)).contains(date.timeIntervalSince1970)
        }
        try require(candidates.count==1,"原提交时段未找到唯一匹配任务，已保留原提交记录")
        let id = try field(candidates[0],"id")
        try require(matches(id,#"[A-Za-z0-9_-]{1,128}"#),"上游任务号无效")
        try db.put("task",uri,["id":id],insertOnly:true)
        return id
    }
    func prepareAudited(_ r: Object, _ op: String, _ input: Object, paid: Bool,
                        progress: ((Object) -> Void)? = nil, callPolicy: Object? = nil,
                        requestID: String? = nil, projectID: String? = nil) throws -> AuditedCall {
        let id = requestID ?? UUID().uuidString
        let at = now()
        let uri = try field(r,"uri")
        var entry: Object = ["at":at,"uri":uri,"provider":r["provider"] ?? "","operation":op,"status":"已开始"]
        entry["projectID"] = projectID
        let plan = try costPlan(r,op,input:input)
        entry["costPlan"] = plan
        entry["charge"] = operationCharge(plan,state:"reserved")
        let meter = meteredOperations.contains(op) && ModelWire.forResource(r) != nil ? ModelCallMeter() : nil
        let started = DispatchTime.now().uptimeNanoseconds
        var reservation: Int?
        let record: (Result<Object,Error>) throws -> Object = { [self] outcome in
            if r["provider"] as? String == manifestProvider {
                entry["latencyMS"] = Double(DispatchTime.now().uptimeNanoseconds - started) / 1_000_000
            }
            if let meter {
                let confirmed: Bool
                if case .success = outcome { confirmed = meter.usage != nil } else { confirmed = false }
                if confirmed || reservation == nil { entry.merge(meter.metadata(resource:r)) { _, new in new } }
                if let model = meter.model, let usage = meter.usage,
                   let rates = try? db.publicRate(for:r,model:model),
                   let estimate = usage.publicEstimate(rates) {
                    entry["estimatedUSD"] = NSDecimalNumber(decimal:estimate)
                    entry["modelPriceSource"] = "models.dev"
                }
                entry["tokenReservation"] = meter.started && !confirmed ? reservation : nil
            }
            do {
                let result = try outcome.get()
                entry["status"] = result["state"] as? String == "submitted" ? "已提交" : "成功"
                if op == "models", r["discoverModels"] as? Bool == true, let models = result["models"] as? [String] {
                    try db.put("model-discovery",field(r,"uri"),["binding":digest(try bytes(r)),"models":models])
                }
                if let state = result["state"] { entry["taskState"] = state }
                let status = result["state"] as? String
                if status != "submitted" {
                    entry["charge"] = result["assetReused"] as? Bool == true
                        ? ["state":"confirmed","amount":"0","currency":"USD","source":"local"]
                        : operationCharge(plan,response:result,state:status == "failed" ? "unknown" : "estimated",
                                          modelEstimate:entry["estimatedUSD"])
                    entry["costPlan"] = nil
                }
                if ["createVideo","getVideo","renderQR"].contains(op), let file = result["file"] { entry["file"] = file }
                if let task = result["task"] { entry["task"] = task }
                if let sha = result["sha256"] { entry["sha256"] = sha }
                if let credits = result["credits"] { entry["credits"] = credits }
                try db.put("audit",id,entry)
                return result
            } catch {
                let code = (error as? Failure)?.code
                entry["status"] = ["token_quota_exceeded","token_usage_unconfirmed"].contains(code ?? "") ? "已拦截" : "失败或结果未知"
                entry["reason"] = failure(error)["error"]
                entry["code"] = failure(error)["code"]
                entry["charge"] = operationCharge(plan,state:"unknown")
                entry["costPlan"] = nil
                try db.put("audit",id,entry)
                throw error
            }
        }
        do {
            var outputLimit = modelOutputLimit
            if meter != nil, let limit = try accessPolicy(r)?["tokenLimit"] as? Int {
                let usage = try db.resourceModelTokens(uri)
                guard usage.used < limit else {
                    throw Failure("此资源累计已用 \(usage.used) Token，达到 \(limit) Token 上限",code:"token_quota_exceeded")
                }
                let remaining = limit - usage.used - usage.reserved
                guard remaining > 0 else {
                    throw Failure("此资源有 \(usage.reserved) Token 的用量待确认，累计额度已用完",code:"token_usage_unconfirmed")
                }
                outputLimit = min(outputLimit,remaining)
                reservation = remaining
            }
            let execution = try prepareExecution(r,op,input,paid:paid,progress:progress,meter:meter,
                                                 outputLimit:outputLimit,requestID:requestID ?? id)
            if let callPolicy, op != "createVideo" { try reserveLocalCall(r,op,policy:callPolicy) }
            entry["tokenReservation"] = reservation
            try db.put("audit",id,entry)
            return AuditedCall(execution:execution,record:record)
        } catch {
            if (error as? Failure)?.code == "quota_exceeded" { throw error }
            _ = try record(.failure(error))
            throw error
        }
    }
    func audited(_ r: Object, _ op: String, _ input: Object, paid: Bool, progress: ((Object) -> Void)? = nil,
                 requestID: String? = nil) throws -> Object {
        try prepareAudited(r,op,input,paid:paid,progress:progress,requestID:requestID).run()
    }
    func invocation(_ m: Object, progress: ((Object) -> Void)? = nil) throws -> Invocation {
        let action = try field(m,"action"), uri = try field(m,"uri")
        let r = try resource(uri), op = try field(m,"operation"), input = m["input"] as? Object ?? [:]
        try validate(r,op,input)
        if requiresStoredCredential(r), r["credentialRef"] == nil {
            throw Failure("此资源需要先在 KeyPort 编辑页保存 API Key",code:"credential_required")
        }
        let receipt = try (m["_receiptID"] as? String).flatMap { try db.get(callReceiptKind,$0) }
        let projectID = receipt?["projectID"] as? String
        if action == "invoke", uri == demoURI {
            return .call(try prepareAudited(r,op,input,paid:false,requestID:m["_receiptID"] as? String,projectID:projectID))
        }
        if let policy = try preauthorized(r,op) {
            if action == "propose" { return .answer(["state":"preauthorized","instruction":"程序可直接通过 CLI 或 MCP invoke 调用，无需提交版本"]) }
            return .call(try prepareAudited(r,op,input,paid:true,progress:progress,callPolicy:policy,
                                            requestID:m["_receiptID"] as? String,projectID:projectID))
        }
        try require(op != "createVideo" || action == "propose", "付费提交需要固定程序提案")
        guard try bytes(m).count <= controlMessageLimit else {
            throw Failure("较大的请求需要先在资源中授权该操作，再重新调用。",code:"large_input_requires_authorization")
        }
        try require(try db.all("pending").count < 32, "待批准请求已满")
        let id = UUID().uuidString
        var proposal: Object = ["id":id,"uri":uri,"operation":op,"input":input,"created":now(),"kind":action,
                                "resourceHash":digest(try bytes(r))]
        if action == "invoke" { proposal["receiptID"] = m["_receiptID"] }
        var proposalProject: Object?
        if action == "propose" {
            let source = try field(m,"source")
            try require(source.utf8.count <= 16_384, "程序超出 16 KiB")
            proposal["source"] = source; proposal["sha256"] = digest(Data(source.utf8))
            proposal["runtime"] = try runtimeHash()
            proposalProject = try db.projectForCall(m)
            proposal["projectID"] = proposalProject?["id"]
        }
        try db.transaction {
            if let proposalProject { try db.linkProjectResource(proposalProject,uri) }
            try db.put("pending",id,proposal)
        }
        return .answer(["state":"awaiting_approval","ticket":id])
    }
    func handle(_ m: Object, admin: Bool, progress: ((Object) -> Void)? = nil) throws -> Object {
        let action = try field(m,"action"), uri = m["uri"] as? String ?? ""
        switch action {
        case "projectList","projectResolve","projectDescribe","projectCreate","projectBind","projectStatus","projectAssign":
            return try projectCommand(action,m)
        case "provisionSpec","provisionCapabilities","provisionValidate","provisionSubmit","provisionRevise","provisionStatus","provisionCancel":
            return try provisioning(action,m)
        case "list":
            return ["resources":try activeResources().map { try info($0) }]
        case "describe":
            let r = try resource(uri)
            var result = try info(r)
            if let manifest = r["manifest"] {
                result["manifest"] = manifest
                result["manifestRevision"] = digest(try bytes(r))
            }
            return result
        case "invoke","propose":
            return try invocation(m,progress:progress).run()
        case "result":
            let id = try field(m,"ticket")
            return try db.get("result",id) ?? ["state":"pending_or_unknown"]
        case "calls": return try db.listReceipts(m)
        case "callStatus": return try db.readReceipt(m)
        case "refreshCall": return try requestTaskRefresh(m)
        case "doctor":
            if m["uri"] == nil || uri == demoURI { return try prepareDoctor().perform() }
            let r = try resource(uri)
            if requiresStoredCredential(r) {
                guard r["credentialRef"] is String else {
                    throw Failure("请先在资源编辑页保存 API Key",code:"credential_required")
                }
                _ = try credential(r)
            }
            _ = try accessPolicy(r)
            return ["stage":"ready","gateway":"connected","credentialAccess":"available","upstream":"notTested"]
        default: try require(admin, "此操作只允许桌面端执行")
        }
        switch action {
        case "projectDelete", "projectRestore": return try db.setProjectDeleted(field(m,"projectID"),deleted:action == "projectDelete")
        case "projectPanel": return try db.projectPanel()
        case "projectBudget": return try setProjectBudget(m)
        case "operationPrice": return try setOperationPrice(m)
        case "projectFinancials": return try db.projectFinancials(m)
        case "exportResourceArchive": return try exportResourceArchive(m)
        case "diagnosticReport": return try diagnostics()
        case "inspectResourceArchive","importResourceArchive":
            return try importResourceArchive(m,commit:action == "importResourceArchive")
        case "provisionQueue": return try nextProvision()
        case "provisionApprove": return try approveProvision(m)
        case "editResource" where m["provider"] as? String == manifestProvider:
            return try editManifestResource(m)
        case "add","replace","editResource": return try add(m)
        case "testConnection": return try prepareConnectionTest(m)()
        case "modelList": return try prepareModelList(m)()
        case "modelExclusions": return try saveModelExclusions(m)
        case "resourceUsage":
            try require(uri == demoURI ? !db.demoHidden() : db.get("resource",uri) != nil,"资源不存在")
            return try db.usage(uri)
        case "usageDashboard": return try db.usageDashboard(m)
        case "generationDashboard": return try db.generationDashboard(m)
        case "archiveGeneration": return try db.archiveGenerationReceipts(field(m,"uri"),projectID:m["projectID"] as? String)
        case "restoreGeneration":
            return try db.restoreGenerationReceipts(field(m,"uri"),batch:m["batch"] as? String,receipt:m["receiptID"] as? String,projectID:m["projectID"] as? String)
        case "trashGenerationAsset": return try trashGenerationAsset(m)
        case "restoreCredentialAccess":
            let r = try resource(uri)
            let hasCredential = r["credentialRef"] is String
            try require(uri != demoURI && (hasCredential || db.get("access",uri) != nil),"该资源无需恢复钥匙串访问")
            if hasCredential { _ = try credential(r) }
            _ = try accessPolicy(r)
            return ["message":"钥匙串访问已可用"]
        case "access":
            let r = try resource(uri)
            try require(uri != demoURI,"演示资源固定")
            if m["enabled"] as? Bool == true, requiresStoredCredential(r), r["credentialRef"] == nil {
                throw Failure("请先保存 API Key，再设置授权",code:"credential_required")
            }
            let options = m["options"] as? Object
            try require(m["options"] == nil || options != nil,"授权选项格式无效")
            let policy = m["enabled"] as? Bool == true ? try localAccessPolicy(r,options:options) : nil
            try changeResource(r,policy:policy) {
                try db.remove("imported-access",uri)
            }
            return try info(r)
        case "rename":
            let r = try resource(uri)
            try require(uri != demoURI,"演示资源固定")
            try writeDisplayName(validatedDisplayName(m),uri)
            return try info(r)
        case "setResourceIcon":
            _ = try resource(uri)
            try require(uri != demoURI,"演示资源固定")
            let id = m["resourceIcon"] as? String
            guard let id, id.isEmpty || ResourceIconChoice.choice(id) != nil else {
                throw Failure("请选择列表中的资源图标",code:"invalid_resource_icon")
            }
            try writePresentation(id.isEmpty ? nil : id,field:"resourceIcon",uri:uri)
            return ["uri":uri,"resourceIcon":id]
        case "overview":
            let grants = try db.all("grant").map { grant -> Object in
                var display = grant
                if grant["operation"] as? String == "createVideo",
                   let id = grant["id"] as? String, let result = try db.get("result",id) {
                    display["outcome"] = result
                }
                return display
            }
            let catalog = try activeResources().map { try info($0,includeConfiguration:true) }
            var response: Object = ["catalog":["resources":catalog],"pending":try db.all("pending"),"grants":grants]
            if m["omitAudit"] as? Bool != true { response["audit"] = try db.recentAudit() }
            return response
        case "recover":
            let id = try field(m,"id")
            guard let grant = try db.get("grant",id) else { throw Failure("原授权不存在") }
            let r = try resource(field(grant,"uri"))
            try require(r["provider"] as? String == "vidu" && ["https://api.vidu.com","https://api.vidu.cn"].contains(r["origin"] as? String ?? ""),"仅核对 Vidu 原任务")
            try reconcileFailedSubmission(grant,userInitiated:true)
            let result = try db.get("result",id) ?? [:]
            if let reason = result["reason"] as? String { throw Failure(reason) }
            return result
        case "approve": return try approve(m)
        case "reject":
            let id = try field(m,"id")
            if let receipt = try db.get("pending",id)?["receiptID"] as? String {
                _ = try? finishReceipt(receipt,.failure(Failure("用户未批准调用",code:"approval_denied")))
            }
            try db.remove("pending",id); try db.put("result",id,["state":"denied"]); return ["state":"denied"]
        case "run": return try runGrant(field(m,"id"))
        case "revoke":
            let id = try field(m,"id")
            vault.remove("grant-" + id)
            try db.transaction {
                try db.remove("grant",id)
                try db.remove("schedule",id)
                try db.remove("reconciliation",id)
            }
            return ["state":"revoked"]
        case "retire":
            var r = try resource(uri)
            if uri == demoURI {
                let deadline = now() + 10
                let undoable = m["undoable"] as? Bool == true
                try db.transaction {
                    try db.put("preferences","studio-demo",["hidden":true])
                    if undoable { try db.put("retired-undo",uri,["uri":uri,"until":deadline]) }
                }
                var result: Object = ["state":"retired","message":"已删除资源"]
                if undoable { result["undoUntil"] = deadline }
                return result
            }
            r["retired"] = true
            if m["undoable"] as? Bool == true {
                let deadline = now() + 10
                try db.transaction {
                    try storeResource(r,uri)
                    try db.put("retired-undo",uri,["uri":uri,"until":deadline],insertOnly:true)
                }
                return ["state":"retired","message":"已删除资源","undoUntil":deadline]
            }
            try changeResource(r) {
                try storeResource(r,uri)
                try db.remove("model-exclusions",uri)
            }
            if let ref = r["credentialRef"] as? String { try? collectCredential(ref) }
            return ["state":"retired","message":"已删除资源"]
        case "restoreRetiredResource":
            guard let undo = try db.get("retired-undo",uri), (undo["until"] as? Int ?? 0) > now() else {
                throw Failure("已超过撤销期限",code:"undo_expired")
            }
            if uri == demoURI {
                try db.transaction {
                    try db.remove("preferences","studio-demo")
                    try db.remove("retired-undo",uri)
                }
                return ["state":"restored","message":"已恢复资源"]
            }
            guard var retired = try resourceRecord(uri), retired["retired"] as? Bool == true else {
                throw Failure("资源已停用",code:"resource_not_found")
            }
            retired.removeValue(forKey:"retired")
            try db.transaction {
                try storeResource(retired,uri)
                try db.remove("retired-undo",uri)
            }
            return ["state":"restored","message":"已恢复资源"]
        default: throw Failure("未知操作")
        }
    }

    func finalizeRetiredResources() throws {
        for pending in try db.all("retired-undo") where (pending["until"] as? Int ?? 0) <= now() {
            let uri = try field(pending,"uri")
            if let retired = try resourceRecord(uri), retired["retired"] as? Bool == true {
                try changeResource(retired)
                if let ref = retired["credentialRef"] as? String { try collectCredential(ref) }
                try db.remove("model-discovery",uri)
                try db.remove("model-exclusions",uri)
            }
            try db.remove("retired-undo",uri)
        }
    }
}
