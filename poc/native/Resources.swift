import Foundation
import Darwin

let demoURI = "keyport://api/studio-demo"
let modelProvider = "openai-compatible"
let modelOutputLimit = 512
func usesCustomURL(_ provider: String) -> Bool { provider == "custom" || provider == modelProvider }
let states = ["created","queueing","processing","success","failed"]
func field(_ o: Object, _ key: String) throws -> String {
    guard let s = o[key] as? String, !s.isEmpty else { throw Failure("缺少字段 " + key) }
    return s
}
func loadTemplate(_ provider: String) throws -> Object {
    try require(["vidu","deepseek","quickchart"].contains(provider), "预设不存在")
    return try decode(Data(contentsOf: assets.appendingPathComponent(provider + ".json")))
}
func descriptor(_ resource: Object) -> Object {
    let provider = resource["provider"] as? String ?? ""
    var ops = [Object]()
    func op(_ name: String, _ method: String, _ path: String, _ input: Object, _ cost: String) {
        ops.append(["name":name,"method":method,"path":path,"input":input,"cost":cost])
    }
    if provider == "vidu" {
        op("createVideo","POST","/ent/v2/text2video",["prompt":"string, 1…500"],"付费；全阶段一次，最多 1 美元")
        op("getVideo","GET","/ent/v2/tasks/{id}/creations",[:],"查询本资源最近一次提交，完成后返回本机产物")
    } else if provider == "quickchart" {
        op("renderQR","GET","/qr",["text":"公开文本，最长 256 字节"],"公共免费接口；返回本机 PNG")
    } else if provider == modelProvider {
        op("models","GET",modelPath(resource,"models"),[:],"读取模型列表")
        op("chat","POST",modelPath(resource,"chat/completions"),["model":"模型列表中的 ID","prompt":"用户消息，最长 8000 字节"],
           "由已配置服务处理，输出上限 \(modelOutputLimit) Token")
    } else {
        op(resource["operation"] as? String ?? "read","GET",resource["path"] as? String ?? "/",[:],provider == "fixture" ? "合成测试，免费" : "上游计价，单次授权")
    }
    var description: Object = ["version":1,"uri":resource["uri"] ?? "", "provider":provider,
                               "origin":resource["origin"] ?? "", "docs":resource["docs"] ?? "", "operations":ops]
    if usesCustomURL(provider) { description["basePath"] = resource["path"] }
    return description
}
func trimmed(_ value: String) -> String { value.trimmingCharacters(in:.whitespacesAndNewlines) }

func modelPath(_ resource: Object, _ operation: String) -> String {
    let base = (resource["path"] as? String ?? "").trimmingCharacters(in:CharacterSet(charactersIn:"/"))
    return "/" + (base.isEmpty ? "v1" : base) + "/" + operation
}

struct CustomEndpoint {
    let origin: String
    let host: String
    let path: String
    let privatePort: UInt16?

    init(_ url: String, pathSuffix: String = "") throws {
        guard let u = URLComponents(string:trimmed(url)), let scheme = u.scheme?.lowercased(),
              ["https","http"].contains(scheme), let host = u.host?.lowercased(),
              matches(host,#"[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?"#),
              u.user == nil, u.password == nil, u.query == nil, u.fragment == nil else {
            throw Failure("请输入完整的 API URL。凭证请填在 Token 栏，URL 不支持查询参数或片段。")
        }
        let standardPort = scheme == "https" ? 443 : 80
        let port = u.port ?? standardPort
        try require((1...65535).contains(port),"API 端口须为 1 到 65535")
        var address = in_addr()
        let isIP = inet_pton(AF_INET,host,&address) == 1
        let isPrivate = isIP && kp_private_ipv4(UInt32(bigEndian:address.s_addr)) == 1
        try require(!isIP || isPrivate || kp_public_ipv4(UInt32(bigEndian:address.s_addr)) == 1,"此 IP 不属于可用的公网或私网地址")
        try require(isPrivate || scheme == "https","HTTP 需要填写受信任的本机或私网 IPv4 地址")
        try require(isPrivate || port == 443,"公网 HTTPS 请使用 443 端口")
        let base = u.percentEncodedPath
        let extra = trimmed(pathSuffix)
        if !extra.isEmpty { try Self.validatePath(extra) }
        let path = extra.isEmpty ? (base.isEmpty ? "/" : base) :
            (base.hasSuffix("/") ? String(base.dropLast()) : base) + extra
        try Self.validatePath(path)
        self.host = host
        self.origin = scheme + "://" + host + (port == standardPort ? "" : ":" + String(port))
        self.path = path
        self.privatePort = isPrivate ? UInt16(port) : nil
    }

    private static func validatePath(_ path: String) throws {
        try require(matches(path,#"/[A-Za-z0-9._~/-]*"#) &&
                    !path.split(separator:"/").contains(where:{ $0 == "." || $0 == ".." }),"请输入有效的固定 GET 路径")
    }
}

func validateCustom(_ m: Object) throws -> Object {
    let provider = try field(m,"provider")
    let suffix = provider == "custom" ? m["path"] as? String ?? "" : ""
    let endpoint = try CustomEndpoint(field(m,"origin"),pathSuffix:suffix)
    let specifiedHeader = trimmed(m["header"] as? String ?? "")
    let header = specifiedHeader.isEmpty ? "Authorization" : specifiedHeader
    let bearer = m["bearer"] as? Bool ?? (header.lowercased() == "authorization")
    try require(header.lowercased() == "authorization" || matches(header.lowercased(), #"x-[a-z0-9-]*(?:key|token)"#), "请使用 Authorization 或 X-…Key/Token")
    let docs = trimmed(m["docs"] as? String ?? "")
    if !docs.isEmpty {
        let parts = URLComponents(string:docs)
        try require(parts?.scheme?.lowercased() == "https" && parts?.host?.isEmpty == false &&
                    parts?.user == nil && parts?.password == nil && parts?.query == nil && parts?.fragment == nil, "文档链接请填写不含登录信息和参数的 HTTPS 网址")
    }
    return ["version":1,"provider":provider,"origin":endpoint.origin,"path":endpoint.path,"operation":"read",
            "header":header,"prefix":bearer ? "Bearer " : "","docs":docs]
}
func request(_ url: String, header: String? = nil, body: Object? = nil, socket: String? = nil,
             limit: Int = 1_048_576, privateEndpoint: CustomEndpoint? = nil) throws -> Data {
    var ptr: UnsafeMutablePointer<UInt8>?
    var length = 0, status = 0
    let payload = try body.map { String(decoding:try bytes($0), as:UTF8.self) }
    let privatePort = privateEndpoint?.privatePort
    if let endpoint = privateEndpoint, privatePort != nil {
        try require(url == endpoint.origin + endpoint.path && socket == nil,"请求与登记的私网端点不匹配")
    }
    let rc = kp_request(url, header, payload, socket, limit, privatePort == nil ? nil : privateEndpoint?.host,
                        privatePort ?? 0, &ptr, &length, &status)
    defer { free(ptr) }
    try require(rc == 0, "上游传输失败；请检查网络、地址策略和响应体积")
    try require((200..<300).contains(status), "上游 HTTP " + String(status))
    return ptr.map { Data(bytes:$0,count:length) } ?? Data()
}
func verifiedJSON(_ data: Data, secret: String) throws -> Object {
    let value = try decode(data)
    let patterns = [secret,Data(secret.utf8).base64EncodedString()]
    func containsSecret(_ item: Any) -> Bool {
        if let text = item as? String { return patterns.contains { text.contains($0) } }
        if let array = item as? [Any] { return array.contains(where:containsSecret) }
        if let dict = item as? Object { return dict.contains { containsSecret($0.key) || containsSecret($0.value) } }
        return false
    }
    try require(!containsSecret(value), "响应包含凭证，已阻止返回")
    return value
}
func projectResponse(_ value: Any) -> Any {
    if let array = value as? [Any] { return array.map(projectResponse) }
    if let dictionary = value as? Object {
        var clean: Object = [:]
        for (name, item) in dictionary {
            let normalized = name.lowercased().filter { $0.isLetter || $0.isNumber }
            if ["authorization","cookie","setcookie","apikey","password","secret","token","accesstoken","refreshtoken","credential","signature","signedurl"].contains(normalized) { continue }
            clean[name] = projectResponse(item)
        }
        return clean
    }
    if let text = value as? String, var parts = URLComponents(string:text),
       parts.scheme == "https" || parts.scheme == "http", parts.host != nil {
        parts.user = nil; parts.password = nil; parts.query = nil; parts.fragment = nil
        return parts.string ?? "[链接已隐藏]"
    }
    return value
}
func mediaURL(_ raw: String) throws -> String {
    guard let u = URLComponents(string:raw), u.scheme == "https", u.user == nil, u.password == nil,
          u.port == nil || u.port == 443, let host = u.host, matches(host,#"[A-Za-z0-9.-]+"#) else { throw Failure("产物地址不受支持") }
    return raw
}
