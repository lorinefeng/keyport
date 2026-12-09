import Foundation
import CoreFoundation
import Darwin

let demoURI = "keyport://api/studio-demo"
let modelProvider = "openai-compatible"
let modelOutputLimit = 512
/// 用户为单个资源设置的每日总次数的上限。只是数值校验的边界，不设默认值：没有填写就不限次数。
let dailyLimitCeiling = 1_000_000_000
func usesCustomURL(_ provider: String) -> Bool { provider == "custom" || provider == modelProvider }
func requiresStoredCredential(_ resource: Object) -> Bool {
    !["fixture","quickchart"].contains(resource["provider"] as? String ?? "") &&
        resource["authKind"] as? String != "none"
}
let states = ["created","queueing","processing","success","failed"]
func field(_ o: Object, _ key: String) throws -> String {
    guard let s = o[key] as? String, !s.isEmpty else { throw Failure("缺少字段 " + key) }
    return s
}
func loadTemplate(_ provider: String, endpoint: String? = nil) throws -> Object {
    if let preset = ProviderCatalog.provider(provider) { return try preset.resource(endpoint) }
    #if KEYPORT_BOUNDARY_TEST
    if ["vidu","quickchart"].contains(provider), let fixtures = ProcessInfo.processInfo.environment["KEYPORT_TEST_PRESET_FIXTURES"] {
        return try decode(Data(contentsOf:URL(fileURLWithPath:fixtures).appendingPathComponent(provider + ".json")))
    }
    #endif
    throw Failure("预设不存在",code:"preset_not_found")
}
func descriptor(_ resource: Object) -> Object {
    let provider = resource["provider"] as? String ?? ""
    var ops = [Object]()
    func op(_ name: String, _ method: String, _ path: String, _ input: Object, _ cost: String) {
        ops.append(["name":name,"method":method,"path":path,"input":input,"cost":cost])
    }
    if provider == manifestProvider {
        ops = resource["manifestOperations"] as? [Object] ?? []
    } else if provider == "vidu" {
        op("createVideo","POST","/ent/v2/text2video",["prompt":"string, 1…500"],"付费；全阶段一次，最多 1 美元")
        op("getVideo","GET","/ent/v2/tasks/{id}/creations",[:],"查询本资源最近一次提交，完成后返回本机产物")
    } else if provider == "quickchart" {
        op("renderQR","GET","/qr",["text":"公开文本，最长 256 字节"],"公共免费接口；返回本机 PNG")
    } else if let model = ModelWire.forResource(resource) {
        let base = model.pathBase(resource)
        if provider == modelProvider || resource["discoverModels"] as? Bool == true || resource["hasModels"] as? Bool == true {
            op("models","GET",base + "/models",[:],"读取模型列表")
        }
        let modelLabel = provider == modelProvider ? "模型列表中的 ID" : "模型 ID"
        op("chat","POST",base + model.chatPath,["model":modelLabel,"prompt":"用户消息，最长 8000 字节"],
           "由已配置服务处理，输出上限 \(modelOutputLimit) Token")
        if provider == modelProvider || resource["discoverModels"] as? Bool == true {
            op("chatStream","POST",base + model.chatPath,["model":"模型 ID","prompt":"用户消息，最长 8000 字节"],
               "实时文本，和 chat 共用每日额度")
        }
    } else if let custom = resource["customOperations"] as? [Object] {
        ops = custom
    } else {
        op(resource["operation"] as? String ?? "read","GET",resource["path"] as? String ?? "/",[:],provider == "fixture" ? "合成测试，免费" : "上游计价，单次授权")
    }
    var description: Object = ["version":1,"uri":resource["uri"] ?? "", "provider":provider,
                               "origin":resource["origin"] ?? "", "docs":resource["docs"] ?? "", "operations":ops]
    if usesCustomURL(provider) || provider == manifestProvider || resource["version"] as? Int == 2 {
        description["basePath"] = resource["path"]
    }
    for field in ["providerName","endpoint","icon","protocol","manifestVersion"] { description[field] = resource[field] }
    return description
}

func schema(_ properties: [String:Object], required: [String]? = nil) -> Object {
    ["type":"object","properties":properties,"required":required ?? properties.keys.sorted(),"additionalProperties":false]
}

func operationContract(_ op: Object) -> Object {
    if op["inputSchema"] != nil { return op }
    var contract = op
    let string: Object = ["type":"string","minLength":1]
    let file: Object = ["type":"string","description":"本机文件路径"]
    let sha256: Object = ["type":"string","pattern":"^[a-f0-9]{64}$"]
    var input = [String:Object](), output: Object = ["type":"object"]
    switch op["name"] as? String {
    case "models": output = schema(["models":["type":"array","items":string]])
    case "chat","chatStream":
        input = ["model":["type":"string","minLength":1,"maxLength":256],"prompt":["type":"string","minLength":1,"maxLength":8000]]
        output = schema(["text":string])
    case "renderQR":
        input = ["text":["type":"string","minLength":1,"maxLength":256]]
        output = schema(["file":file,"sha256":sha256,"bytes":["type":"integer"]])
    case "createVideo":
        input = ["prompt":["type":"string","minLength":1,"maxLength":500]]
        output = schema(["state":["const":"submitted"],"task":string])
    case "getVideo":
        output = ["type":"object","required":["state","task"],
                  "properties":["state":["enum":states],"task":string,"file":file,"sha256":sha256] as Object]
    default: break
    }
    contract["inputSchema"] = schema(input)
    contract["outputSchema"] = output
    return contract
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
    let port: UInt16
    let literalIP: String?

    init(_ url: String, pathSuffix: String = "") throws {
        guard let u = URLComponents(string:trimmed(url)), let scheme = u.scheme?.lowercased(),
              ["https","http"].contains(scheme), let hostname = u.host?.lowercased(),
              u.user == nil, u.password == nil, u.query == nil, u.fragment == nil else {
            throw Failure("请输入完整的 API URL。凭证请填在 Token 栏，URL 不支持查询参数或片段。")
        }
        let standardPort = scheme == "https" ? 443 : 80
        let port = u.port ?? standardPort
        try require((1...65535).contains(port),"API 端口须为 1 到 65535")
        let bracketed = hostname.hasPrefix("[") && hostname.hasSuffix("]")
        let host = bracketed ? String(hostname.dropFirst().dropLast()) : hostname
        var ipv4 = in_addr()
        var ipv6 = in6_addr()
        let isIPv6 = bracketed && inet_pton(AF_INET6,host,&ipv6) == 1
        let isIPv4 = !bracketed && inet_pton(AF_INET,host,&ipv4) == 1
        if isIPv4 {
            let address = UInt32(bigEndian:ipv4.s_addr)
            try require(kp_private_ipv4(address) == 1 || kp_public_ipv4(address) == 1,"此 IPv4 地址不可用")
        } else if isIPv6 {
            let allowed = withUnsafeBytes(of:&ipv6) { raw -> Bool in
                guard let bytes = raw.bindMemory(to:UInt8.self).baseAddress else { return false }
                return kp_private_ipv6(bytes) == 1 || kp_public_ipv6(bytes) == 1
            }
            try require(allowed,"此 IPv6 地址不可用")
        } else {
            try require(matches(host,#"[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?"#),"请输入有效的域名或 IP 地址")
        }
        let base = u.percentEncodedPath
        let extra = trimmed(pathSuffix)
        if !extra.isEmpty { try Self.validatePath(extra) }
        let path = extra.isEmpty ? (base.isEmpty ? "/" : base) :
            (base.hasSuffix("/") ? String(base.dropLast()) : base) + extra
        try Self.validatePath(path)
        self.host = host
        let authority = isIPv6 ? "[" + host + "]" : host
        self.origin = scheme + "://" + authority + (port == standardPort ? "" : ":" + String(port))
        self.path = path
        self.port = UInt16(port)
        self.literalIP = isIPv4 || isIPv6 ? host : nil
    }

    private static func validatePath(_ path: String) throws {
        try require(matches(path,#"/[A-Za-z0-9._~:/-]*"#) && !path.contains("//") &&
                    !path.split(separator:"/").contains(where:{ $0 == "." || $0 == ".." }),"请输入有效的固定 API 路径")
    }
}

func validateCustom(_ m: Object) throws -> Object {
    let provider = try field(m,"provider")
    let suffix = provider == "custom" ? m["path"] as? String ?? "" : ""
    let endpoint = try CustomEndpoint(field(m,"origin"),pathSuffix:suffix)
    let location = m["noAuthentication"] as? Bool == true ? "none" : m["authLocation"] as? String ?? "header"
    try require(["header","query","none"].contains(location),"未知鉴权位置")
    let specifiedHeader = trimmed(m["header"] as? String ?? "")
    let header = specifiedHeader.isEmpty ? "Authorization" : specifiedHeader
    let bearer = location == "header" && (m["bearer"] as? Bool ?? (header.lowercased() == "authorization"))
    if location == "query" {
        try require(!specifiedHeader.isEmpty && matches(header,#"[A-Za-z][A-Za-z0-9_-]{0,63}"#),"请输入鉴权查询参数名称")
        _ = try authURL(endpoint.origin + endpoint.path,header,"validation")
    } else {
        try require(header.lowercased() == "authorization" || matches(header.lowercased(), #"x-[a-z0-9-]*(?:key|token)"#), "请使用 Authorization 或 X-…Key/Token")
    }
    let docs = trimmed(m["docs"] as? String ?? "")
    if !docs.isEmpty {
        let parts = URLComponents(string:docs)
        try require(parts?.scheme?.lowercased() == "https" && parts?.host?.isEmpty == false &&
                    parts?.user == nil && parts?.password == nil && parts?.query == nil && parts?.fragment == nil, "文档链接请填写不含登录信息和参数的 HTTPS 网址")
    }
    var result: Object = ["version":1,"provider":provider,"origin":endpoint.origin,"path":endpoint.path,"operation":"read",
                          "header":header,"prefix":bearer ? "Bearer " : "","docs":docs]
    if location != "header" { result["authKind"] = location }
    if let raw = m["operations"] {
        try require(provider == "custom","操作定义仅适用于自定义 API")
        result["customOperations"] = try validatedOperations(raw,endpoint:endpoint,queryCredential:location == "query" ? header : nil)
    } else if provider == "custom", m["discoverModels"] as? Bool == true {
        result["discoverModels"] = true
    }
    return result
}

func validatedOperations(_ raw: Any, endpoint: CustomEndpoint, queryCredential: String?) throws -> [Object] {
    guard let operations = raw as? [Object], (1...12).contains(operations.count) else { throw Failure("请声明 1 至 12 项操作") }
    var names = Set<String>()
    return try operations.map { op in
        let name = try field(op,"name"), method = try field(op,"method"), suffix = op["path"] as? String ?? ""
        try require(matches(name,#"[a-z][A-Za-z0-9]{0,31}"#) && names.insert(name).inserted, "请输入唯一的操作名称")
        try require(!["createVideo","getVideo","renderQR","models","chat","chatStream","inspect"].contains(name),"此操作名称保留给内置服务")
        try require(["GET","POST"].contains(method), "操作方法支持 GET 或 POST")
        try require(Set(op.keys).isSubset(of:["name","method","path","fields"]),"操作定义包含未知字段")
        let target = try CustomEndpoint(endpoint.origin + endpoint.path,pathSuffix:suffix)
        let fields = op["fields"] as? [String:String] ?? [:]
        try require((op["fields"] == nil || op["fields"] is [String:String]) && fields.count <= 12,"操作最多声明 12 个参数")
        var properties = [String:Object]()
        for (key,type) in fields {
            try require(matches(key,#"[A-Za-z][A-Za-z0-9_]{0,31}"#) && key.lowercased() != queryCredential?.lowercased(),
                        "参数名称无效或与鉴权冲突")
            try require(["string","integer","boolean"].contains(type),"支持 string、integer、boolean 参数")
            if type == "string" { properties[key] = ["type":type,"maxLength":2048] }
            else { properties[key] = ["type":type] }
        }
        return ["name":name,"method":method,"path":target.path,"input":fields,"inputSchema":schema(properties),
                "outputSchema":["type":"object"],"cost":"按上游计价"]
    }
}

func validateCustomInput(_ input: Object, fields: [String:String]) throws {
    try require(Set(input.keys) == Set(fields.keys),"参数必须与操作定义一致")
    for (key,type) in fields {
        let value = input[key]
        switch type {
        case "string":
            guard let string = value as? String, string.utf8.count <= 2048 else { throw Failure("字符串参数超出 2048 字节或类型不符") }
        case "integer":
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), value is Int else { throw Failure("操作参数必须是整数") }
        case "boolean":
            guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { throw Failure("操作参数必须是布尔值") }
        default: throw Failure("操作参数类型不受支持")
        }
    }
}
func request(_ url: String, header: String? = nil, body: Object? = nil, socket: String? = nil,
             limit: Int = 1_048_576, endpoint: CustomEndpoint? = nil) throws -> Data {
    var ptr: UnsafeMutablePointer<UInt8>?
    var length = 0, status = 0
    let payload = try body.map { String(decoding:try bytes($0), as:UTF8.self) }
    if let endpoint {
        try require(String(url.split(separator:"?",maxSplits:1).first ?? "") == endpoint.origin + endpoint.path &&
                    socket == nil,"请求与登记的端点不匹配")
    }
    let rc = kp_request(url, header, payload, socket, limit, endpoint?.literalIP,
                        endpoint?.port ?? 0, &ptr, &length, &status)
    defer { free(ptr) }
    guard rc == 0 else { throw Failure("上游传输失败，请检查地址或网络后重试",code:"upstream_transport") }
    guard (200..<300).contains(status) else { throw upstreamHTTPFailure(status) }
    return ptr.map { Data(bytes:$0,count:length) } ?? Data()
}
/// 连接探测：只读状态行并丢弃响应体，返回上游的 HTTP 状态码。连不上或 TLS 失败时抛出传输错误。
func probeStatus(_ url: String, header: String? = nil, endpoint: CustomEndpoint? = nil) throws -> Int {
    if let endpoint {
        try require(url == endpoint.origin + endpoint.path,"请求与登记的端点不匹配")
    }
    var status: Int = 0
    let rc = kp_probe(url, header, endpoint?.literalIP, endpoint?.port ?? 0, &status)
    guard rc == 0, status > 0 else { throw Failure("上游传输失败，请检查地址或网络后重试",code:"upstream_transport") }
    return status
}
func checkedHeader(_ name: String,_ value: String) throws -> String {
    guard !name.utf8.contains(0), !value.utf8.contains(0), let result = kp_format_header(name,value) else {
        throw Failure("请求头不符合端点鉴权规则")
    }
    defer { kp_drop_string(result) }
    return String(cString:result)
}
func authHeader(_ resource: Object,_ secret: String) throws -> String {
    try checkedHeader(field(resource,"header"),(resource["prefix"] as? String ?? "") + secret)
}
func authURL(_ url: String,_ name: String,_ secret: String) throws -> String {
    guard !url.utf8.contains(0), !name.utf8.contains(0), !secret.utf8.contains(0),
          let result = kp_append_auth_query(url,name,secret) else { throw Failure("鉴权查询参数与端点不匹配") }
    defer { kp_drop_string(result) }
    return String(cString:result)
}
func verifiedJSON(_ data: Data, secret: String) throws -> Object {
    let value = try decode(data)
    guard !secret.isEmpty else { return value }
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

struct ImportedOperationList {
    let operations: [Object]
    let skipped: [String]

    init(_ data: Data, address: String) throws {
        try require(data.count <= 1_048_576,"OpenAPI 文件超过 1 MB")
        let spec = try decode(data), target = try CustomEndpoint(address)
        try require(matches(spec["openapi"] as? String ?? "",#"3\.[01]\.[0-9]+"#),"请选择 OpenAPI 3.0 或 3.1 的 JSON 文件")
        guard let paths = spec["paths"] as? [String:Object] else { throw Failure("OpenAPI 文件缺少 paths") }
        if let servers = spec["servers"] as? [Object], !servers.isEmpty {
            try require(servers.contains { server in
                guard let value = server["url"] as? String else { return false }
                if value.hasPrefix("/") { return value == target.path }
                guard let endpoint = try? CustomEndpoint(value) else { return false }
                return endpoint.origin == target.origin && endpoint.path == target.path
            },"OpenAPI 的服务地址与当前端点不一致")
        }
        var candidates = [Object](), excluded = [String]()
        for path in paths.keys.sorted() {
            guard let item = paths[path] else { continue }
            for method in ["get","post","put","patch","delete","head","options","trace"] {
                guard let operation = item[method] as? Object else { continue }
                let label = method.uppercased() + " " + path
                do {
                    try require(candidates.count < 12,"最多导入 12 项")
                    try require(["get","post"].contains(method),"只支持 GET 和 JSON POST")
                    try require(item["$ref"] == nil && operation["$ref"] == nil && item["servers"] == nil && operation["servers"] == nil,
                                "需要当前端点上的固定路径")
                    let parameters = (item["parameters"] as? [Object] ?? []) + (operation["parameters"] as? [Object] ?? [])
                    var fields = [String:String]()
                    if method == "get" {
                        for parameter in parameters {
                            guard parameter["in"] as? String == "query", parameter["required"] as? Bool == true,
                                  let name = parameter["name"] as? String,
                                  let shape = parameter["schema"] as? Object, let type = shape["type"] as? String,
                                  shape["$ref"] == nil, fields[name] == nil else { throw Failure("需要固定类型的必填查询参数") }
                            fields[name] = type
                        }
                    } else {
                        guard parameters.isEmpty, let body = operation["requestBody"] as? Object,
                              let content = body["content"] as? [String:Object],
                              let shape = content["application/json"]?["schema"] as? Object,
                              shape["type"] as? String == "object", shape["$ref"] == nil else { throw Failure("需要平面的 JSON 对象") }
                        let properties = shape["properties"] as? [String:Object] ?? [:]
                        try require(Set(shape["required"] as? [String] ?? []) == Set(properties.keys),"只支持必填字段")
                        for (key,value) in properties {
                            guard value["$ref"] == nil, let type = value["type"] as? String else { throw Failure("需要固定字段类型") }
                            fields[key] = type
                        }
                    }
                    let id = operation["operationId"] as? String ?? ""
                    let name = matches(id,#"[a-z][A-Za-z0-9]{0,31}"#) && !["createVideo","getVideo","renderQR","models","chat","chatStream","inspect"].contains(id) && !candidates.contains { $0["name"] as? String == id }
                        ? id : "apiOperation\(candidates.count + 1)"
                    let candidate: Object = ["name":name,"method":method.uppercased(),"path":path,"fields":fields]
                    _ = try validatedOperations(candidates + [candidate],endpoint:target,queryCredential:nil)
                    candidates.append(candidate)
                } catch let error as Failure {
                    excluded.append(label + " · " + error.message)
                }
            }
        }
        operations = candidates
        skipped = excluded
    }
}
func projectResponse(_ value: Any) -> Any {
    if let array = value as? [Any] { return array.map(projectResponse) }
    if let dictionary = value as? Object {
        var clean: Object = [:]
        for (name, item) in dictionary {
            if name.utf8.contains(0) || kp_sensitive_name(name,0) == 1 { continue }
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
