import Foundation
import Security

final class Engine {
    typealias Transport = (String, String?, Object?, String?, Int, CustomEndpoint?) throws -> Data
    let transport: Transport
    let db: Store, vault: Vault, root: URL
    let runtime: URL
    let fixtureSecret = UUID().uuidString + UUID().uuidString
    let fixtureSocket: String
    var fixture: Process?
    var control: Pipe?
    let queue = DispatchQueue(label: "org.keyport.decision")
    let fixtureResource: Object = ["uri":demoURI,"provider":"fixture","origin":"本机独立 HTTP 测试服务","path":"/studio","operation":"inspect","docs":"随应用提供的合成工作室目录"]
    init(root: URL = home, service: String = label, transport: @escaping Transport = request) throws {
        self.transport = transport
        self.root = root
        db = try Store(root)
        vault = Vault(service: service)
        let paths = [macDir.appendingPathComponent("keyport-node").path,"/opt/homebrew/bin/node","/usr/local/bin/node"]
        guard let path = paths.first(where: { FileManager.default.isExecutableFile(atPath:$0) }) else { throw Failure("PoC 需要本机 Node 22.20 或更高版本") }
        runtime = URL(fileURLWithPath:path).resolvingSymlinksInPath()
        fixtureSocket = root.appendingPathComponent("fixture.sock").path
    }
    func fetch(_ url: String, header: String? = nil, body: Object? = nil, socket: String? = nil,
               limit: Int = 1_048_576, endpoint: CustomEndpoint? = nil) throws -> Data {
        try transport(url,header,body,socket,limit,endpoint)
    }
    func startFixture() throws {
        if fixture?.isRunning == true { return }
        try? FileManager.default.removeItem(atPath:fixtureSocket)
        let p = Process(), pipe = Pipe()
        p.executableURL = runtime
        p.arguments = [assets.appendingPathComponent("fixture-server.mjs").path,fixtureSocket]
        p.standardInput = pipe; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        p.environment = [:]
        try p.run()
        fixture = p; control = pipe
        try pipe.fileHandleForWriting.write(contentsOf: Data((fixtureSecret + "\n").utf8))
        for _ in 0..<100 where !FileManager.default.fileExists(atPath:fixtureSocket) { Thread.sleep(forTimeInterval:0.01) }
    }
    func resource(_ uri: String) throws -> Object {
        if uri == demoURI { return fixtureResource }
        guard let r = try db.get("resource",uri), r["retired"] as? Bool != true else { throw Failure("资源不存在或已停用") }
        return r
    }
    func info(_ r: Object) throws -> Object {
        var d = descriptor(r)
        let uri = try field(r,"uri")
        let enabled = try db.get("access",uri) != nil
        d["access"] = uri == demoURI || enabled ? "localAgents" : "approval"
        return d
    }
    func setLocalAccess(_ r: Object, enabled: Bool) throws {
        let uri = try field(r,"uri")
        let previous = try db.get("access",uri)?["seal"] as? String
        if enabled {
            // 每次授予使用独立引用。只读到 URI 或修改 SQLite 无法新建有效授权。
            let seal = "access-" + UUID().uuidString
            let policy: Object = ["resourceHash":digest(try bytes(r)),"operations":descriptor(r)["operations"] ?? [],"scope":"localAgents"]
            try vault.add(seal,try bytes(policy))
            do { try db.put("access",uri,["seal":seal]) }
            catch { vault.remove(seal); throw error }
        } else { try db.remove("access",uri) }
        if let previous { vault.remove(previous) }
    }
    func preauthorized(_ r: Object, _ op: String) throws -> Bool {
        guard let entry = try db.get("access",field(r,"uri")) else { return false }
        let policy = try decode(vault.read(field(entry,"seal")))
        try require(try field(policy,"resourceHash") == digest(bytes(r)) && (policy["operations"] as? [Object] ?? []).contains { $0["name"] as? String == op }, "此操作超出资源授权")
        return true
    }
    func availableSlug(for endpoint: CustomEndpoint) throws -> String {
        let host = endpoint.host.replacingOccurrences(of:".",with:"-")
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
    func add(_ m: Object) throws -> Object {
        let provider = try field(m,"provider"), replace = m["action"] as? String == "replace"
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
        if r["version"] as? Int == 1 && provider == "vidu", m["region"] as? String == "cn" {
            r["origin"] = "https://api.vidu.cn"
            r["docs"] = "https://platform.vidu.cn/docs/api-reference/video-models/vidu-q1/text-to-video"
        }
        if let prior {
            try require(prior["provider"] as? String == provider && prior["origin"] as? String == r["origin"] as? String,
                        "更换服务或区域请使用新的资源标识")
        }
        let id = UUID().uuidString
        r["uri"] = uri
        if provider != "quickchart" {
            let secret = try normalizedSecret(m,resource:r)
            if provider == "vidu" {
                // 使用同一个选定主机做非计费验证，失败时不创建资源、不动预算。
                do { _ = try fetch(field(r,"origin") + "/ent/v2/tasks?pager.pagesz=1",header:authHeader(r,secret)) }
                catch let error as Failure where error.message == "上游 HTTP 401" {
                    throw Failure("Vidu 拒绝此凭证（401）。请核对密钥签发站点与密钥内容；此次未保存或生成。")
                }
            }
            r["credentialRef"] = id
            try vault.add(id, try bytes(["secret":secret,"binding":digest(try bytes(r))]))
        }
        do {
            try db.transaction {
                try db.put("resource",uri,r,insertOnly:!replace)
                try setLocalAccess(r,enabled:m["localAccess"] as? Bool == true)
            }
        } catch { if provider != "quickchart" { vault.remove(id) }; throw error }
        if let old = prior?["credentialRef"] as? String { vault.remove(old) }
        return try info(r)
    }
    func normalizedSecret(_ input: Object, resource: Object) throws -> String {
        var secret = try field(input,"secret")
        let custom = usesCustomURL(try field(resource,"provider"))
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
    func testConnection(_ input: Object) throws -> Object {
        let provider = try field(input,"provider")
        let resource = try usesCustomURL(provider) ? validateCustom(input) : loadTemplate(provider,endpoint:input["endpoint"] as? String)
        let secret = try normalizedSecret(input,resource:resource)
        if let model = ModelWire.forResource(resource) {
            try require(provider == modelProvider || resource["hasModels"] as? Bool == true,"此服务未配置只读模型列表")
            let response = try upstreamJSON(resource,path:model.pathBase(resource) + "/models",secret:secret)
            let ids = try model.models(response)
            return ["message":"连接成功，查询到 \(ids.count) 个模型"]
        }
        try require(provider == "custom" || resource["protocol"] as? String == "json-read","此服务未配置只读测试")
        _ = try upstreamJSON(resource,path:field(resource,"path"),secret:secret)
        return ["message":"连接成功"]
    }
    func upstreamJSON(_ resource: Object, path: String, secret: String, body: Object? = nil) throws -> Object {
        let base = try field(resource,"origin") + path
        let endpoint = try usesCustomURL(field(resource,"provider")) ? CustomEndpoint(base) : nil
        var url = base
        var headers = [String]()
        switch resource["authKind"] as? String ?? "header" {
        case "query": url = try authURL(base,field(resource,"header"),secret)
        case "header": headers.append(try authHeader(resource,secret))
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
        let ops = descriptor(r)["operations"] as? [Object] ?? []
        try require(ops.contains { $0["name"] as? String == op }, "资源不支持该操作")
        if op == "createVideo" {
            let prompt = try field(input,"prompt")
            try require(input.count == 1 && prompt.count <= 500, "只接受最长 500 字的 prompt")
        } else if op == "renderQR" {
            let text = try field(input,"text")
            try require(input.count == 1 && text.utf8.count <= 256,"只接受 1 至 256 字节公开文本")
        } else if op == "chat" {
            let model = try field(input,"model"), prompt = try field(input,"prompt")
            try require(input.count == 2 && model.utf8.count <= 256 && prompt.utf8.count <= 8000, "请提供模型 ID 和不超过 8000 字节的消息")
        } else { try require(input.isEmpty, "此操作无需参数") }
    }
    func execute(_ r: Object, _ op: String, _ input: Object, paid: Bool) throws -> Object {
        try validate(r,op,input)
        let uri = try field(r,"uri")
        if uri == demoURI {
            try startFixture()
            let data = try fetch("http://fixture.invalid/studio",header:checkedHeader("Authorization","Bearer " + fixtureSecret),socket:fixtureSocket)
            return try verifiedJSON(data,secret:fixtureSecret)
        }
        if op == "renderQR" {
            var u = URLComponents(string:"https://quickchart.io/qr")!
            u.queryItems = [URLQueryItem(name:"size",value:"320"),URLQueryItem(name:"format",value:"png"),URLQueryItem(name:"text",value:try field(input,"text"))]
            let png = try fetch(u.url!.absoluteString,limit:1_048_576)
            try require(png.starts(with:[137,80,78,71,13,10,26,10]),"上游未返回 PNG")
            let hash = digest(png), path = root.appendingPathComponent("qr-" + hash.prefix(16) + ".png")
            try png.write(to:path,options:.atomic)
            return ["file":path.path,"sha256":hash,"bytes":png.count]
        }
        let record = try decode(vault.read(field(r,"credentialRef")))
        try require(record["binding"] as? String == digest(try bytes(r)), "凭证与端点绑定不匹配")
        let secret = try field(record,"secret")
        let origin = try field(r,"origin")
        if op == "createVideo" {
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
        if op == "getVideo" {
            let header = try authHeader(r,secret)
            let id = try existingTask(uri, origin:origin, header:header, secret:secret)
            try require(matches(id,#"[A-Za-z0-9_-]{1,128}"#),"任务号无效")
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
                let video = try fetch(mediaURL(raw),limit:64*1024*1024)
                try require(video.count > 16 && String(decoding:video[4..<8],as:UTF8.self) == "ftyp" && video.range(of:Data(secret.utf8)) == nil, "产物未通过文件检查")
                for (key,value) in try saveVideo(video,in:root) { output[key] = value }
            }
            return output
        }
        if let model = ModelWire.forResource(r) {
            if op == "models" {
                return ["models":try model.models(upstreamJSON(r,path:model.pathBase(r) + "/models",secret:secret))]
            }
            let request = try model.chatRequest(r,input)
            return ["text":try model.chatText(upstreamJSON(r,path:request.path,secret:secret,body:request.body))]
        }
        let obj = try upstreamJSON(r,path:field(r,"path"),secret:secret)
        if op == "models" { return ["models":(obj["data"] as? [Object] ?? []).compactMap { $0["id"] as? String }] }
        return projectResponse(obj) as? Object ?? [:]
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
    func audited(_ r: Object, _ op: String, _ input: Object, paid: Bool) throws -> Object {
        let id = UUID().uuidString
        var entry: Object = ["at":now(),"uri":r["uri"] ?? "","operation":op,"status":"已开始"]
        try db.put("audit",id,entry)
        do {
            let result = try execute(r,op,input,paid:paid)
            entry["status"] = "成功"
            if let sha = result["sha256"] { entry["sha256"] = sha }
            if let credits = result["credits"] { entry["credits"] = credits }
            try db.put("audit",id,entry)
            return result
        } catch {
            entry["status"] = "失败或结果未知"
            entry["reason"] = failure(error)["error"]
            try db.put("audit",id,entry)
            throw error
        }
    }
    func handle(_ m: Object, admin: Bool) throws -> Object {
        let action = try field(m,"action"), uri = m["uri"] as? String ?? ""
        switch action {
        case "list":
            let list = try db.all("resource").filter { $0["retired"] as? Bool != true }
            return ["resources":try ([fixtureResource] + list).map(info)]
        case "describe": return try info(resource(uri))
        case "invoke","propose":
            let r = try resource(uri), op = try field(m,"operation"), input = m["input"] as? Object ?? [:]
            try validate(r,op,input)
            if action == "invoke", uri == demoURI { return try audited(r,op,input,paid:false) }
            if try preauthorized(r,op) {
                if action == "propose" { return ["state":"preauthorized","instruction":"程序可直接通过 CLI 或 MCP invoke 调用，无需提交版本"] }
                return try audited(r,op,input,paid:true)
            }
            try require(op != "createVideo" || action == "propose", "付费提交需要固定程序提案")
            try require(try db.all("pending").count < 32, "待批准请求已满")
            let id = UUID().uuidString
            var proposal: Object = ["id":id,"uri":uri,"operation":op,"input":input,"created":now(),"kind":action]
            if action == "propose" {
                let source = try field(m,"source")
                try require(source.utf8.count <= 16_384, "程序超出 16 KiB")
                proposal["source"] = source; proposal["sha256"] = digest(Data(source.utf8))
                proposal["runtime"] = try runtimeHash()
            }
            try db.put("pending",id,proposal)
            return ["state":"awaiting_approval","ticket":id]
        case "result":
            let id = try field(m,"ticket")
            return try db.get("result",id) ?? ["state":"pending_or_unknown"]
        default: try require(admin, "此操作只允许桌面端执行")
        }
        switch action {
        case "add","replace": return try add(m)
        case "testConnection": return try testConnection(m)
        case "access":
            let r = try resource(uri)
            try require(uri != demoURI,"演示资源固定")
            try setLocalAccess(r,enabled:m["enabled"] as? Bool == true)
            return try info(r)
        case "overview":
            let grants = try db.all("grant").map { grant -> Object in
                var display = grant
                if grant["operation"] as? String == "createVideo",
                   let id = grant["id"] as? String, let result = try db.get("result",id) {
                    display["outcome"] = result
                }
                return display
            }
            return ["catalog":try handle(["action":"list"],admin:false),"pending":try db.all("pending"),"grants":grants,"audit":Array(try db.all("audit").prefix(40))]
        case "recover":
            let id = try field(m,"id")
            guard let grant = try db.get("grant",id) else { throw Failure("原授权不存在") }
            let r = try resource(field(grant,"uri"))
            try require(r["provider"] as? String == "vidu" && ["https://api.vidu.com","https://api.vidu.cn"].contains(r["origin"] as? String ?? ""),"仅核对 Vidu 原任务")
            try vault.withUserPresence { try reconcileFailedSubmission(grant,userInitiated:true) }
            let result = try db.get("result",id) ?? [:]
            if let reason = result["reason"] as? String { throw Failure(reason) }
            return result
        case "approve": return try approve(m)
        case "reject":
            let id = try field(m,"id")
            try db.remove("pending",id); try db.put("result",id,["state":"denied"]); return ["state":"denied"]
        case "run": return try runGrant(field(m,"id"))
        case "revoke":
            let id = try field(m,"id")
            vault.remove("grant-" + id)
            try db.remove("grant",id); return ["state":"revoked"]
        case "retire":
            var r = try resource(uri)
            try require(uri != demoURI,"演示资源固定")
            r["retired"] = true; try db.put("resource",uri,r)
            if let ref = r["credentialRef"] as? String { vault.remove(ref) }; try setLocalAccess(r,enabled:false); return ["state":"retired"]
        default: throw Failure("未知操作")
        }
    }
}
