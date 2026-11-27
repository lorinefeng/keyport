import Foundation

let demoURI = "keyport://api/studio-demo"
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
    } else {
        op(resource["operation"] as? String ?? "read","GET",resource["path"] as? String ?? "/",[:],provider == "fixture" ? "合成测试，免费" : "上游计价，单次授权")
    }
    return ["version":1,"uri":resource["uri"] ?? "", "provider":provider, "origin":resource["origin"] ?? "", "docs":resource["docs"] ?? "", "operations":ops]
}
func validateCustom(_ m: Object) throws -> Object {
    let origin = try field(m,"origin"), path = try field(m,"path"), header = try field(m,"header")
    try require(matches(origin, #"https://[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?"#), "仅支持 HTTPS 公网域名，省略端口")
    try require(matches(path, #"/(?:[A-Za-z0-9_-]+/?)*"#), "请输入固定 GET 路径")
    let prefix = (m["bearer"] as? Bool == true) ? "Bearer " : ""
    try require(header.lowercased() == "authorization" || matches(header.lowercased(), #"x-[a-z0-9-]*(?:key|token)"#), "请使用 Authorization 或 X-…Key/Token")
    let docs = try field(m,"docs")
    try require(URLComponents(string:docs)?.scheme == "https" && URLComponents(string:docs)?.host != nil, "请填写 HTTPS 文档链接")
    return ["version":1,"provider":"custom","origin":origin,"path":path,"operation":"read","header":header,"prefix":prefix,"docs":docs]
}
func request(_ url: String, header: String? = nil, body: Object? = nil, socket: String? = nil, limit: Int = 1_048_576) throws -> Data {
    var ptr: UnsafeMutablePointer<UInt8>?
    var length = 0, status = 0
    let payload = try body.map { String(decoding:try bytes($0), as:UTF8.self) }
    let rc = kp_request(url, header, payload, socket, limit, &ptr, &length, &status)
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
