import Foundation
import CoreFoundation

let manifestProvider = "manifest"
let manifestMethods = ["GET","HEAD","POST","PUT","PATCH","DELETE"]
let manifestEncodings = ["none","json","form","multipart"]
let manifestResponses = ["json","text","empty","file"]
let manifestMediaTypes = ["image/png":"png","image/jpeg":"jpg","image/webp":"webp","image/gif":"gif",
                          "video/mp4":"mp4","video/quicktime":"mov","audio/mpeg":"mp3","audio/mp4":"m4a","audio/wav":"wav",
                          "model/gltf-binary":"glb","application/zip":"zip","application/octet-stream":"bin"]
private let schemaTypes = ["object","array","string","integer","number","boolean","null"]
private let schemaKeywords = ["type","format","properties","required","additionalProperties","items","enum","minLength","maxLength","minItems","maxItems","minimum","maximum"]
private let builtinOperations = ["createVideo","getVideo","renderQR","models","chat","chatStream","inspect"]
private let slotPattern = #"\{[A-Za-z][A-Za-z0-9_-]{0,63}\}"#
private let manifestStringLimit = 512 * 1024
private let defaultStringLimit = 16 * 1024

struct ManifestIssue: Error {
    let path: String
    let code: String
    let message: String
    init(_ path: String, _ message: String, code: String = "invalid_manifest") {
        self.path = path
        self.code = code
        self.message = message
    }
    var diagnostic: Object { ["path":path,"code":code,"message":message] }
}

private func at(_ path: String,_ key: String) -> String {
    path + "/" + key.replacingOccurrences(of:"~",with:"~0").replacingOccurrences(of:"/",with:"~1")
}

private func accepts(_ value: Bool,_ path: String,_ message: String,code: String = "invalid_manifest") throws {
    if !value { throw ManifestIssue(path,message,code:code) }
}

private func noExtra(_ value: Object,_ names: [String],_ path: String) throws {
    if value["$ref"] != nil || value["$dynamicRef"] != nil {
        throw ManifestIssue(at(path,value["$ref"] != nil ? "$ref" : "$dynamicRef"),
                            "此版本需要内联 Schema",code:"unsupported_capability")
    }
    try accepts(Set(value.keys).isSubset(of:names),path,"包含未声明的字段",code:"unsupported_field")
}

private func supported(_ value: String?, _ choices: [String],_ path: String) throws -> String {
    guard let value, choices.contains(value) else {
        throw ManifestIssue(path,"此字段只支持 " + choices.joined(separator:"、"),code:"unsupported_capability")
    }
    return value
}

private func safeLabel(_ value: Any?, max: Int) -> String? {
    guard let value = value as? String, !trimmed(value).isEmpty, value.utf8.count <= max,
          !value.unicodeScalars.contains(where:{ CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .format }) else { return nil }
    return value
}

private func isBoolean(_ value: Any?) -> Bool {
    (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
}

private func isNumber(_ value: Any?) -> Bool {
    !isBoolean(value) && ((value as? NSNumber)?.doubleValue.isFinite ?? false)
}

private func jsonType(_ value: Any,_ type: String) -> Bool {
    switch type {
    case "object": return value is Object
    case "array": return value is [Any]
    case "string": return value is String
    case "boolean": return isBoolean(value)
    case "integer":
        guard isNumber(value), let number = value as? NSNumber else { return false }
        return number.doubleValue.rounded(.towardZero) == number.doubleValue
    case "number": return isNumber(value)
    default: return value is NSNull
    }
}

private func validateSchema(_ value: Object,_ pointer: String,depth: Int = 0, credentialName: String?,
                            stringLimit: Int = defaultStringLimit) throws {
    try accepts(depth <= 10,pointer,"Schema 嵌套最多 10 层")
    try noExtra(value,schemaKeywords,pointer)
    let type = try supported(value["type"] as? String,schemaTypes,at(pointer,"type"))
    let constraints: [String]
    switch type {
    case "object": constraints = ["properties","required","additionalProperties"]
    case "array": constraints = ["items","minItems","maxItems"]
    case "string": constraints = ["minLength","maxLength"]
    case "integer","number": constraints = ["minimum","maximum"]
    default: constraints = []
    }
    try noExtra(value,["type","format","enum"] + constraints,pointer)
    if let format = value["format"] as? String {
        try accepts(type == "string" && format == "binary",at(pointer,"format"),"当前仅支持 string/binary 文件字段",code:"unsupported_capability")
    }
    if let choices = value["enum"] {
        guard !["object","array"].contains(type), let values = choices as? [Any], (1...64).contains(values.count),
              values.allSatisfy({ jsonType($0,type) && (!($0 is String) || safeLabel($0,max:256) != nil) }) else {
            throw ManifestIssue(at(pointer,"enum"),"枚举须含 1 至 64 个与类型相符的标量值")
        }
    }
    for (lower,upper) in [("minLength","maxLength"),("minItems","maxItems"),("minimum","maximum")] {
        for key in [lower,upper] {
            guard let raw = value[key] else { continue }
            let limit = lower == "minLength" ? stringLimit : 16384
            let valid = lower == "minimum" ? isNumber(raw) : !isBoolean(raw) && (raw as? Int).map { (0...limit).contains($0) } == true
            try accepts(valid,at(pointer,key),"范围值无效")
        }
        if let low = value[lower] as? NSNumber, let high = value[upper] as? NSNumber {
            try accepts(low.compare(high) != .orderedDescending,pointer,"范围下限不能大于上限")
        }
        if lower == "minLength", value[upper] == nil, let low = value[lower] as? Int {
            try accepts(low <= defaultStringLimit,at(pointer,upper),"超出默认长度时需声明 maxLength")
        }
    }
    if type == "object" {
        guard let properties = value["properties"] as? [String:Object], properties.count <= 64,
              isBoolean(value["additionalProperties"]), value["additionalProperties"] as? Bool == false else {
            throw ManifestIssue(pointer,"对象须声明 properties 和 additionalProperties: false")
        }
        let required = value["required"] as? [String] ?? []
        try accepts((value["required"] == nil || value["required"] is [String]) &&
                    Set(required).count == required.count && Set(required).isSubset(of:properties.keys),
                    at(pointer,"required"),"必填字段必须在 properties 中声明且不能重复")
        for key in properties.keys.sorted() {
            let field = at(at(pointer,"properties"),key)
            try accepts(matches(key,#"[A-Za-z0-9_][A-Za-z0-9_.-]{0,63}"#) &&
                        key.lowercased() != credentialName && kp_sensitive_name(key,1) == 0 &&
                        !["_method","_httpmethod"].contains(key.lowercased()),
                        at(pointer,"properties"),"参数名称无效或涉及凭证")
            let childLimit = depth == 0 && stringLimit == manifestStringLimit && key != "body" ? defaultStringLimit : stringLimit
            try validateSchema(properties[key]!,field,depth:depth+1,credentialName:credentialName,stringLimit:childLimit)
        }
    }
    if type == "array" {
        guard let items = value["items"] as? Object else { throw ManifestIssue(at(pointer,"items"),"数组须声明元素 Schema") }
        try validateSchema(items,at(pointer,"items"),depth:depth+1,credentialName:credentialName,stringLimit:stringLimit)
    }
}

private func checkInput(_ value: Any,_ schema: Object,_ path: String) throws {
    let type = schema["type"] as? String ?? ""
    func check(_ ok: Bool,_ reason: String,_ pointer: String? = nil) throws {
        try accepts(ok,pointer ?? path,reason,code:"invalid_input")
    }
    if schema["format"] as? String == "binary" {
        guard let file = value as? Object, let path = file["file"] as? String,
              file.keys.allSatisfy({ ["file","contentType"].contains($0) }),
              !path.isEmpty else {
            throw ManifestIssue(path,"文件字段须为 {file: /absolute/path}",code:"invalid_input")
        }
        try check(path.hasPrefix("/"),"文件路径必须是绝对路径")
        return
    }
    try check(jsonType(value,type),"值应为 " + type)
    if let choices = schema["enum"] as? [Any] {
        let encoded = try bytes([value])
        try check(choices.contains { (try? bytes([$0])) == encoded },"值不在枚举中")
    }
    if let object = value as? Object {
        let properties = schema["properties"] as? [String:Object] ?? [:]
        try check(Set(object.keys).isSubset(of:properties.keys),
                  "包含未声明的参数。请核对官方文档后，用 resource revise 或 keyport_resource_revise 补充原定义。")
        for name in schema["required"] as? [String] ?? [] { try check(object[name] != nil,"缺少必填参数",at(path,name)) }
        for name in object.keys.sorted() { try checkInput(object[name]!,properties[name]!,at(path,name)) }
    } else if let array = value as? [Any], let item = schema["items"] as? Object {
        try check((schema["minItems"] as? Int ?? 0)...(schema["maxItems"] as? Int ?? 16384) ~= array.count,"数组长度超出范围")
        for (index, element) in array.enumerated() { try checkInput(element,item,at(path,String(index))) }
    } else if let string = value as? String {
        try check((schema["minLength"] as? Int ?? 0)...(schema["maxLength"] as? Int ?? defaultStringLimit) ~= string.unicodeScalars.count,
                  "字符串长度超出范围")
    } else if isNumber(value), let number = value as? NSNumber {
        if let min = schema["minimum"] as? NSNumber { try check(number.compare(min) != .orderedAscending,"数值小于最小值") }
        if let max = schema["maximum"] as? NSNumber { try check(number.compare(max) != .orderedDescending,"数值大于最大值") }
    }
}

struct ManifestOperation {
    let name: String
    let method: String
    let path: String
    let inputSchema: Object
    let encoding: String
    let response: String
    let mediaType: String?
    let maxResponseBytes: Int?
    let assetLinks: ManifestAssetLinks?
    let embeddedAssets: ManifestEmbeddedAssets?
    let metering: OperationMetering?
    let idempotencyHeader: String?
    let task: ManifestTask?

    var descriptor: Object {
        let output: Object
        switch response {
        case "text": output = ["type":"string"]
        case "empty": output = ["type":"null"]
        case "file": output = schema(["file":["type":"string"],"sha256":["type":"string"],"bytes":["type":"integer"],
                                      "mediaType":["type":"string"],"contentType":["type":"string"]])
        default: output = [:]
        }
        var contract: Object = ["name":name,"method":method,"path":path,"inputSchema":inputSchema,
                "outputSchema":schema(["data":output]),"requestEncoding":encoding,"responseFormat":response,
                "cost":"按服务商计费"]
        contract["mediaType"] = mediaType
        contract["maxResponseBytes"] = maxResponseBytes
        contract["assetLinks"] = assetLinks?.value
        contract["embeddedAssets"] = embeddedAssets?.value
        contract["metering"] = metering?.value
        contract["idempotencyHeader"] = idempotencyHeader
        contract["task"] = task?.value
        return contract
    }

    init(_ value: Object,_ pointer: String, credentialName: String?) throws {
        try noExtra(value,["name","method","path","inputSchema","requestEncoding","responseFormat","mediaType",
                           "maxResponseBytes","assetLinks","embeddedAssets","idempotencyHeader","task","metering"],pointer)
        metering = try value["metering"].map { try OperationMetering($0,at(pointer,"metering")) }
        guard let name = value["name"] as? String, matches(name,#"[a-z][A-Za-z0-9]{0,31}"#), !builtinOperations.contains(name) else {
            throw ManifestIssue(at(pointer,"name"),"操作名称无效或为内置保留名称")
        }
        self.name = name
        method = try supported(value["method"] as? String,manifestMethods,at(pointer,"method"))
        encoding = try supported(value["requestEncoding"] as? String,manifestEncodings,at(pointer,"requestEncoding"))
        response = try supported(value["responseFormat"] as? String,manifestResponses,at(pointer,"responseFormat"))
        if response == "file" {
            mediaType = try supported((value["mediaType"] as? String) ?? "application/octet-stream",
                                      manifestMediaTypes.keys.sorted(),at(pointer,"mediaType"))
        } else {
            try accepts(value["mediaType"] == nil,at(pointer,"mediaType"),"仅文件响应可声明媒体类型")
            mediaType = nil
        }
        if let links = value["assetLinks"] {
            try accepts(response == "json",at(pointer,"assetLinks"),"媒体链接只能从 JSON 响应提取")
            assetLinks = try ManifestAssetLinks(links,at(pointer,"assetLinks"))
        } else { assetLinks = nil }
        if let encoded = value["embeddedAssets"] {
            try accepts(response == "json" && assetLinks == nil,at(pointer,"embeddedAssets"),
                        "内嵌文件使用 JSON 响应，每项操作请选择一种文件来源")
            embeddedAssets = try ManifestEmbeddedAssets(encoded,at(pointer,"embeddedAssets"))
        } else { embeddedAssets = nil }
        if let limit = value["maxResponseBytes"] {
            guard mediaType != nil || assetLinks != nil || embeddedAssets != nil, !isBoolean(limit), let size = limit as? Int,
                  size > 0 else {
                throw ManifestIssue(at(pointer,"maxResponseBytes"),"仅媒体响应支持文件大小上限，请填写正整数")
            }
            maxResponseBytes = size
        } else { maxResponseBytes = nil }
        if let raw = value["idempotencyHeader"] {
            try accepts(["POST","PUT","PATCH","DELETE"].contains(method),at(pointer,"idempotencyHeader"),"只有写操作可声明幂等头")
            idempotencyHeader = try supported(raw as? String,["Idempotency-Key","X-Idempotency-Key"],at(pointer,"idempotencyHeader"))
        } else { idempotencyHeader = nil }
        if method == "HEAD" { try accepts(response == "empty",at(pointer,"responseFormat"),"HEAD 使用 empty 响应") }
        let pathLocation = at(pointer,"path")
        guard let path = value["path"] as? String, path.utf8.count <= 1024, path.hasPrefix("/"), !path.contains("//") else {
            throw ManifestIssue(pathLocation,"需要同一端点下的相对绝对路径，例如 /tasks/{id}")
        }
        let segments = path.split(separator:"/").map(String.init)
        try accepts(segments.allSatisfy { matches($0,slotPattern) || (matches($0,#"[A-Za-z0-9._~-]+"#) && $0 != "." && $0 != "..") },
                    pathLocation,"路径占位符须独占一段，路径不能包含查询、片段或编码")
        let slots = segments.filter { matches($0,slotPattern) }.map { String($0.dropFirst().dropLast()) }
        self.path = path
        let inputLocation = at(pointer,"inputSchema")
        guard let input = value["inputSchema"] as? Object, input["type"] as? String == "object",
              let parts = input["properties"] as? [String:Object] else { throw ManifestIssue(inputLocation,"输入须为对象 Schema") }
        try validateSchema(input,inputLocation,credentialName:credentialName,
                           stringLimit:encoding == "json" || encoding == "multipart" ? manifestStringLimit : defaultStringLimit)
        try accepts(Set(parts.keys).isSubset(of:["path","query","body"]),inputLocation,"输入只允许 path、query 和 body")
        let topRequired = input["required"] as? [String] ?? []
        if let pathSchema = parts["path"] {
            let fields = pathSchema["properties"] as? [String:Object] ?? [:]
            try accepts(!slots.isEmpty && topRequired.contains("path") && Set(slots) == Set(fields.keys) &&
                        Set(pathSchema["required"] as? [String] ?? []) == Set(slots) &&
                        fields.values.allSatisfy { ["string","integer"].contains($0["type"] as? String ?? "") },
                        at(inputLocation,"path"),"路径占位符须全部声明为必填字符串或整数")
        } else { try accepts(slots.isEmpty,at(inputLocation,"path"),"缺少路径参数定义") }
        for part in ["query","body"] {
            guard let definition = parts[part], part == "query" || encoding == "form" || encoding == "multipart" else { continue }
            let fields = definition["properties"] as? [String:Object]
            let valid = encoding == "multipart" && part == "body"
                ? definition["type"] as? String == "object" && fields?.values.allSatisfy(Self.multipartField) == true
                : definition["type"] as? String == "object" && fields?.values.allSatisfy(Self.wireScalar) == true
            try accepts(valid,at(inputLocation,part),encoding == "multipart" ? "multipart 字段须为文本或 string/binary 文件字段" : "查询和表单只支持标量或同类型标量数组")
        }
        try accepts(encoding == "none" ? parts["body"] == nil : parts["body"] != nil && !["GET","HEAD"].contains(method),
                    at(inputLocation,"body"),"请求体必须匹配编码，GET 和 HEAD 不接受请求体")
        inputSchema = input
        if let rawTask = value["task"] {
            task = try ManifestTask(rawTask,at(pointer,"task"),method:method,response:response,input:input)
        } else { task = nil }
    }

    private static func wireScalar(_ schema: Object) -> Bool {
        let scalar = ["string","integer","number","boolean"]
        if schema["type"] as? String == "array", let item = schema["items"] as? Object { return scalar.contains(item["type"] as? String ?? "") }
        return scalar.contains(schema["type"] as? String ?? "")
    }

    private static func multipartField(_ schema: Object) -> Bool {
        if schema["format"] as? String == "binary" { return schema["type"] as? String == "string" }
        return wireScalar(schema)
    }

    func validate(_ input: Object) throws {
        do {
            try checkInput(input,inputSchema,"")
            for (name,value) in input["path"] as? Object ?? [:] {
                try accepts(Self.safeSegment(Self.scalar(value)),at("/path",name),"路径参数须为单段标识符",code:"invalid_input")
            }
        } catch let issue as ManifestIssue {
            throw Failure(issue.path + " " + issue.message,code:issue.code)
        }
    }

    private static func safeSegment(_ value: String) -> Bool {
        guard !value.isEmpty, value != ".", value != "..", value.utf8.count <= 256 else { return false }
        let allowed = CharacterSet(charactersIn:"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return value.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func scalar(_ value: Any) -> String {
        if isBoolean(value) { return value as? Bool == true ? "true" : "false" }
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        return ""
    }

    private static func pairs(_ values: Object, form: Bool) -> String {
        // 只保留 ASCII 非保留字符，避免将数据解释为查询语法。
        let allowed = CharacterSet(charactersIn:"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        func escape(_ value: String) -> String {
            let encoded = value.addingPercentEncoding(withAllowedCharacters:allowed) ?? ""
            return form ? encoded.replacingOccurrences(of:"%20",with:"+") : encoded
        }
        return values.keys.sorted().flatMap { name in
            (values[name] as? [Any] ?? [values[name]!]).map { escape(name) + "=" + escape(scalar($0)) }
        }.joined(separator:"&")
    }

    func request(_ input: Object, endpoint: CustomEndpoint) throws -> (url: String, body: Data?, contentType: String?) {
        let parameters = input["path"] as? Object ?? [:]
        let suffix = path.components(separatedBy:"/").map { part in
            matches(part,slotPattern) ? Self.scalar(parameters[String(part.dropFirst().dropLast())] ?? "") : part
        }.joined(separator:"/")
        let base = endpoint.path == "/" ? "" : endpoint.path
        let query = Self.pairs(input["query"] as? Object ?? [:],form:false)
        let url = endpoint.origin + base + suffix + (query.isEmpty ? "" : "?" + query)
        try require(url.utf8.count <= 8192,"请求地址超出 8 KiB")
        guard let body = input["body"] else { return (url,nil,nil) }
        if encoding == "json" { return (url,try bytes(body,fragments:true),"application/json") }
        if encoding == "multipart" {
            let multipart = try Self.multipart(body as? Object ?? [:])
            return (url,multipart.body,multipart.contentType)
        }
        return (url,Data(Self.pairs(body as? Object ?? [:],form:true).utf8),"application/x-www-form-urlencoded")
    }

    private static func multipart(_ body: Object) throws -> (body: Data,contentType: String) {
        let boundary = "KeyPort-" + UUID().uuidString
        var data = Data()
        func append(_ string: String) { data.append(contentsOf:string.utf8) }
        for key in body.keys.sorted() {
            let raw = body[key]!
            let values = raw as? [Any] ?? [raw]
            for value in values {
                append("--\(boundary)\r\n")
                if let file = value as? Object, let path = file["file"] as? String {
                    let url = URL(fileURLWithPath:path).standardizedFileURL
                    let values = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
                    guard values.isRegularFile == true, values.isSymbolicLink != true,
                          let size = values.fileSize, size <= 50 * 1024 * 1024 else {
                        throw Failure("上传文件不存在，或超过 50 MiB 单文件上限",code:"invalid_input")
                    }
                    let name = url.lastPathComponent.replacingOccurrences(of:"\"",with:"")
                    let type = (file["contentType"] as? String) ?? mimeType(for:url.pathExtension)
                    append("Content-Disposition: form-data; name=\"\(key)\"; filename=\"\(name)\"\r\n")
                    append("Content-Type: \(type)\r\n\r\n")
                    data.append(try Data(contentsOf:url,options:.mappedIfSafe))
                    append("\r\n")
                } else {
                    append("Content-Disposition: form-data; name=\"\(key)\"\r\n\r\n")
                    append(scalar(value))
                    append("\r\n")
                }
            }
        }
        append("--\(boundary)--\r\n")
        guard data.count <= 90 * 1024 * 1024 else {
            throw Failure("multipart 请求超过 90 MiB 总大小上限",code:"request_too_large")
        }
        return (data,"multipart/form-data; boundary=\(boundary)")
    }

    private static func mimeType(for suffix: String) -> String {
        switch suffix.lowercased() {
        case "png": return "image/png"
        case "jpg","jpeg": return "image/jpeg"
        case "webp": return "image/webp"
        case "glb": return "model/gltf-binary"
        case "zip": return "application/zip"
        case "blend": return "application/octet-stream"
        default: return "application/octet-stream"
        }
    }
}

struct ManifestTask {
    enum Kind: String { case submit, status }
    static let states = ["submitted","running","succeeded","failed"]
    let kind: Kind
    let value: Object
    let field: String
    let statusOperation: String?

    init(_ raw: Any,_ pointer: String,method: String,response: String,input: Object) throws {
        guard let value = raw as? Object, let kind = (value["kind"] as? String).flatMap(Kind.init(rawValue:)),
              response == "json" else { throw ManifestIssue(pointer,"异步任务需要声明 kind 和 JSON 响应") }
        self.kind = kind
        self.value = value
        switch kind {
        case .submit:
            try noExtra(value,["kind","idPointer","statusOperation"],pointer)
            try accepts(["POST","PUT","PATCH"].contains(method),pointer,"提交任务只支持 POST、PUT、PATCH")
            field = try Self.pointer(value["idPointer"],at(pointer,"idPointer"))
            guard let name = value["statusOperation"] as? String else {
                throw ManifestIssue(at(pointer,"statusOperation"),"请指定同一资源的只读查询操作")
            }
            statusOperation = name
        case .status:
            try noExtra(value,["kind","idInput","statePointer","states","progressPointer"],pointer)
            try accepts(method == "GET",pointer,"任务查询须使用 GET")
            let id = try Self.pointer(value["idInput"],at(pointer,"idInput"))
            let path = Self.parts(id)
            let sections = input["properties"] as? [String:Object] ?? [:]
            guard path.count == 2, ["path","query"].contains(path[0]), let section = sections[path[0]],
                  let identifier = (section["properties"] as? [String:Object])?[path[1]],identifier["type"] as? String == "string",
                  Set(input["required"] as? [String] ?? []).isSubset(of:[path[0]]),
                  Set(section["required"] as? [String] ?? []).isSubset(of:[path[1]]) else {
                throw ManifestIssue(at(pointer,"idInput"),"单独提供 path 或 query 中的字符串任务编号须能调用查询")
            }
            field = id
            statusOperation = nil
            _ = try Self.pointer(value["statePointer"],at(pointer,"statePointer"))
            if let progress = value["progressPointer"] { _ = try Self.pointer(progress,at(pointer,"progressPointer")) }
            guard let states = value["states"] as? [String:String], (1...32).contains(states.count),
                  Set(states.values).isSubset(of:Self.states), states.values.contains("succeeded"),
                  states.keys.allSatisfy({ safeLabel($0,max:64) != nil }) else {
                throw ManifestIssue(at(pointer,"states"),"需映射上游状态并包含 succeeded")
            }
        }
    }

    private static func pointer(_ raw: Any?,_ path: String) throws -> String {
        guard let value = raw as? String, value.utf8.count <= 256,
              matches(value,#"(?:/(?:[^/~\x00-\x1f]|~[01])+){1,10}"#) else {
            throw ManifestIssue(path,"填写指向单个值的 JSON Pointer")
        }
        return value
    }

    static func parts(_ pointer: String) -> [String] {
        pointer.dropFirst().split(separator:"/",omittingEmptySubsequences:false).map {
            $0.replacingOccurrences(of:"~1",with:"/").replacingOccurrences(of:"~0",with:"~")
        }
    }

    static func member(_ root: Any,_ pointer: String) -> Any? {
        parts(pointer).reduce(root as Any?) { previous, part in
            if let object = previous as? Object { return object[part] }
            if let array = previous as? [Any], let index = Int(part), array.indices.contains(index) { return array[index] }
            return nil
        }
    }

    func statusInput(_ id: String) -> Object {
        let path = Self.parts(field)
        return [path[0]:[path[1]:id]]
    }

    func response(_ root: Any,input: Object) throws -> Object {
        let raw = Self.member(kind == .submit ? root : input,field)
        guard let id = raw as? String, matches(id,#"[A-Za-z0-9._~-]{1,256}"#), id != ".", id != ".." else {
            throw Failure("上游任务编号缺失或不符合已登记格式",code:"task_id_unavailable")
        }
        if kind == .submit { return ["state":"submitted","task":id] }
        let stateValue = Self.member(root,value["statePointer"] as? String ?? "")
        let stateKey = (stateValue as? String) ?? (stateValue as? NSNumber)?.stringValue
        guard let stateKey, let states = value["states"] as? [String:String], let state = states[stateKey] else {
            throw Failure("上游任务状态没有对应的映射",code:"task_state_unrecognized")
        }
        var result: Object = ["state":state,"task":id]
        if let pointer = value["progressPointer"] as? String {
            let progress = Self.member(root,pointer)
            if isNumber(progress), let fraction = progress as? Double, (0...100).contains(fraction) {
                result["progressPercent"] = fraction
            }
        }
        return result
    }
}

struct ManifestEmbeddedAssets {
    let pointer: String
    let mediaType: String
    var value: Object { ["pointer":pointer,"mediaType":mediaType] }

    init(pointer: String,mediaType: String) {
        self.pointer = pointer
        self.mediaType = mediaType
    }

    init(_ raw: Any,_ path: String) throws {
        guard let options = raw as? Object else { throw ManifestIssue(path,"内嵌文件需要对象定义") }
        try noExtra(options,["pointer","mediaType"],path)
        pointer = try manifestAssetPointer(options,path)
        mediaType = try supported(options["mediaType"] as? String,manifestMediaTypes.keys.sorted(),at(path,"mediaType"))
    }

}

private func manifestAssetPointer(_ options: Object,_ path: String) throws -> String {
    guard let pointer = options["pointer"] as? String,
          matches(pointer,#"(?:/(?:[^/~]|~[01])*){1,10}"#), pointer.utf8.count <= 256 else {
        throw ManifestIssue(at(path,"pointer"),"填写媒体字段的 JSON Pointer，可用 * 遍历数组")
    }
    return pointer
}

struct ManifestAssetLinks {
    let pointer: String
    let mediaType: String
    let hosts: [String]
    var value: Object { ["pointer":pointer,"mediaType":mediaType,"hosts":hosts] }

    init(_ raw: Any,_ path: String) throws {
        guard let options = raw as? Object else { throw ManifestIssue(path,"媒体链接需要对象定义") }
        try noExtra(options,["pointer","mediaType","hosts"],path)
        pointer = try manifestAssetPointer(options,path)
        guard let hosts = options["hosts"] as? [String], (1...6).contains(hosts.count),
              Set(hosts).count == hosts.count,
              hosts.allSatisfy({ $0 == "same-origin" ||
                  matches($0,#"[a-z0-9](?:[a-z0-9.-]*[a-z0-9])?\.[a-z][a-z0-9-]+"#) && $0.utf8.count <= 253 }) else {
            throw ManifestIssue(at(path,"hosts"),"填写 1 至 6 个 HTTPS 下载域名，或用 same-origin 指定当前端点")
        }
        self.mediaType = try supported(options["mediaType"] as? String,manifestMediaTypes.keys.sorted(),at(path,"mediaType"))
        self.hosts = hosts
    }

    func links(in root: Any) -> [String] {
        let parts = ManifestTask.parts(pointer)
        var nodes = [root]
        for part in parts {
            nodes = nodes.flatMap { value -> [Any] in
                if let object = value as? Object, let member = object[part] { return [member] }
                if let array = value as? [Any] {
                    if part == "*" { return Array(array.prefix(8)) }
                    if let index = Int(part), array.indices.contains(index) { return [array[index]] }
                }
                return []
            }
            nodes = Array(nodes.prefix(8))
        }
        return Array(nodes.flatMap { $0 as? [String] ?? ($0 as? String).map { [$0] } ?? [] }.prefix(8))
    }
}

struct ResourceManifest {
    static let maximumBytes = 24 * 1024
    let value: Object
    let name: String
    let endpoint: CustomEndpoint
    let docs: String
    let authentication: String
    let header: String?
    let operations: [ManifestOperation]

    init(_ raw: Object) throws {
        try accepts(try bytes(raw).count <= Self.maximumBytes,"","Manifest 超出 24 KiB")
        try noExtra(raw,["version","name","baseURL","docsURL","authentication","operations"],"")
        try accepts(!isBoolean(raw["version"]) && raw["version"] as? Int == 1,"/version","当前仅支持 Manifest 版本 1",code:"unsupported_capability")
        guard let name = safeLabel(raw["name"],max:120) else { throw ManifestIssue("/name","请填写服务名，最多 120 字节") }
        self.name = trimmed(name)
        guard let base = raw["baseURL"] as? String, base.utf8.count <= 1024, let target = try? CustomEndpoint(base) else {
            throw ManifestIssue("/baseURL","需要不含凭证、查询或片段的有效 HTTP(S) 地址")
        }
        endpoint = target
        guard let docs = raw["docsURL"] as? String, docs.utf8.count <= 2048, let u = URLComponents(string:docs),
              u.scheme == "https", u.host?.isEmpty == false, u.user == nil, u.password == nil, u.query == nil,
              u.url != nil else { throw ManifestIssue("/docsURL","需要不含凭证或查询的 HTTPS 文档链接") }
        self.docs = docs
        guard let auth = raw["authentication"] as? Object else { throw ManifestIssue("/authentication","请声明鉴权方式") }
        let kind = try supported(auth["type"] as? String,["none","bearer","apiKeyHeader"],"/authentication/type")
        authentication = kind
        try noExtra(auth,kind == "apiKeyHeader" ? ["type","name"] : ["type"],"/authentication")
        if kind == "apiKeyHeader" {
            guard let name = auth["name"] as? String,
                  matches(name.lowercased(),#"(?:api-key|apikey|x-[a-z0-9-]{0,50}(?:key|token))"#) else {
                throw ManifestIssue("/authentication/name","需要 API Key 或 Token 专用请求头名称")
            }
            header = name.lowercased()
        } else { header = kind == "bearer" ? "Authorization" : nil }
        guard let list = raw["operations"] as? [Object], (1...12).contains(list.count) else {
            throw ManifestIssue("/operations","请声明 1 至 12 项操作")
        }
        let credentialName = header?.lowercased()
        operations = try list.enumerated().map { try ManifestOperation($0.element,"/operations/\($0.offset)",credentialName:credentialName) }
        try accepts(Set(operations.map(\.name)).count == list.count,"/operations","操作名称不能重复")
        for (index,operation) in operations.enumerated() {
            if let lookup = operation.task?.statusOperation {
                try accepts(operations.contains { $0.name == lookup && $0.task?.kind == .status },
                            "/operations/\(index)/task/statusOperation","请引用同一资源中 kind 为 status 的 GET")
            }
        }
        var canonical = raw
        let prefix = target.path == "/" ? "" : target.path.trimmingCharacters(in:CharacterSet(charactersIn:"/"))
        canonical["baseURL"] = target.origin + (prefix.isEmpty ? "" : "/" + prefix)
        canonical["name"] = self.name
        if kind == "apiKeyHeader" { canonical["authentication"] = ["type":kind,"name":header!] }
        canonical["operations"] = list.sorted { ($0["name"] as? String ?? "") < ($1["name"] as? String ?? "") }
        value = canonical
    }

    /// 唯一的只读模型列表操作：无必填输入的 GET，路径末段为 models，JSON 响应。桌面据此提供模型勾选。
    var modelListOperation: ManifestOperation? {
        let candidates = operations.filter { Self.isModelList($0.descriptor) }
        return candidates.count == 1 ? candidates[0] : nil
    }
    static func isModelList(_ operation: Object) -> Bool {
        operation["method"] as? String == "GET" && operation["responseFormat"] as? String == "json" &&
            (operation["path"] as? String)?.split(separator:"/").last == "models" &&
            ((operation["inputSchema"] as? Object)?["required"] as? [String] ?? []).isEmpty
    }
    static func modelListName(_ operations: [Object]) -> String? {
        let names = operations.filter(isModelList).compactMap { $0["name"] as? String }
        return names.count == 1 ? names[0] : nil
    }

    var resourceFields: Object {
        ["provider":manifestProvider,"origin":endpoint.origin,
         "path":endpoint.path == "/" ? "" : endpoint.path.trimmingCharacters(in:CharacterSet(charactersIn:"/")).withLeadingSlash,
         "docs":docs,"manifest":value,"manifestVersion":1,"manifestOperations":operations.sorted { $0.name < $1.name }.map(\.descriptor),
         "authKind":authentication == "none" ? "none" : "header","header":header ?? "",
         "prefix":authentication == "bearer" ? "Bearer " : ""]
    }

    static var capabilities: Object {
        ["manifestVersions":[1],"schemaDialect":"https://json-schema.org/draft/2020-12/schema",
         "schemaTypes":schemaTypes,"schemaKeywords":schemaKeywords,"maximumManifestBytes":maximumBytes,
         "maximumOperations":12,"authentication":["none","bearer","apiKeyHeader"],
                         "methods":manifestMethods,"requestEncodings":manifestEncodings,"responseFormats":manifestResponses,
         "inputLocations":["path","query","body"],"approvalTimeoutSeconds":900,
         "revision":true,"maximumInvokeMessageBytes":invokeMessageLimit,
         "maximumJSONBodyStringLength":manifestStringLimit,"defaultStringLength":defaultStringLimit,
         "mediaTypes":manifestMediaTypes.keys.sorted(),"maximumMediaFileBytes":NSNull(),
         "metering":["units":OperationMetering.units,"kind":"estimate"],
         "embeddedAssets":["encoding":"base64","storage":"disk","maximumFiles":8],
         "signedAssetLinks":true,"idempotencyHeaders":["Idempotency-Key","X-Idempotency-Key"],
         "trackedTasks":["automaticStatus":true,"statusMethod":"GET","states":ManifestTask.states,
                         "progressUnit":"percent","trackingHours":24]]
    }

    static var specification: Object {
        let valueSchema: Object = ["$ref":"#/$defs/inputSchema"]
        let branchFields: [String:[String:Object]] = [
            "object":["properties":["type":"object","additionalProperties":valueSchema],
                      "required":["type":"array","items":["type":"string"],"uniqueItems":true],
                      "additionalProperties":["const":false]],
            "array":["items":valueSchema,"minItems":["type":"integer","minimum":0],"maxItems":["type":"integer","minimum":0]],
            "string":["minLength":["type":"integer","minimum":0],"maxLength":["type":"integer","minimum":0]],
            "number":["minimum":["type":"number"],"maximum":["type":"number"]],
            "integer":["minimum":["type":"number"],"maximum":["type":"number"]]
        ]
        let variants = schemaTypes.map { type -> Object in
            var fields = branchFields[type] ?? [:]
            fields["type"] = ["const":type]
            if !["object","array"].contains(type) { fields["enum"] = ["type":"array","minItems":1,"maxItems":64] }
            let required = type == "object" ? ["type","properties","additionalProperties"] : type == "array" ? ["type","items"] : ["type"]
            return schema(fields,required:required)
        }
        let input = schema(["type":["const":"object"],
                            "properties":schema(["path":valueSchema,"query":valueSchema,"body":valueSchema],required:[]),
                            "required":["type":"array","uniqueItems":true,"items":["enum":["path","query","body"]]],
                            "additionalProperties":["const":false]],required:["type","properties","additionalProperties"])
        let media: Object = ["enum":manifestMediaTypes.keys.sorted()]
        let taskStatus = schema(["kind":["const":"status"],"idInput":["type":"string"],"statePointer":["type":"string"],
                                 "progressPointer":["type":"string"],"states":["type":"object","additionalProperties":["enum":ManifestTask.states]]],
                                required:["kind","idInput","statePointer","states"])
        let taskSubmit = schema(["kind":["const":"submit"],"idPointer":["type":"string"],"statusOperation":["type":"string"]])
        let operation = schema(["name":["type":"string"],"method":["enum":manifestMethods],"path":["type":"string"],
                                "inputSchema":input,"requestEncoding":["enum":manifestEncodings],"responseFormat":["enum":manifestResponses],
                                "mediaType":media, "idempotencyHeader":["enum":["Idempotency-Key","X-Idempotency-Key"]],
                                "maxResponseBytes":["type":"integer","minimum":1],
                                "task":["oneOf":[taskSubmit,taskStatus]],
                                "metering":OperationMetering.schema,
                                "embeddedAssets":schema(["pointer":["type":"string"],"mediaType":media]),
                                "assetLinks":schema(["pointer":["type":"string"],"mediaType":media,
                                                     "hosts":["type":"array","items":["type":"string"],"minItems":1,"maxItems":6]])],
                               required:["name","method","path","inputSchema","requestEncoding","responseFormat"])
        var document = schema(["version":["const":1],"name":["type":"string"],"baseURL":["type":"string"],"docsURL":["type":"string"],
                               "authentication":["oneOf":[schema(["type":["const":"none"]]),schema(["type":["const":"bearer"]]),
                                                          schema(["type":["const":"apiKeyHeader"],"name":["type":"string"]])]],
                               "operations":["type":"array","minItems":1,"maxItems":12,"items":operation]])
        document["$schema"] = "https://json-schema.org/draft/2020-12/schema"
        document["$defs"] = ["inputSchema":["oneOf":variants]]
        let example: Object = ["version":1,"name":"任务 API","baseURL":"https://api.example.com/v1","docsURL":"https://docs.example.com/tasks",
                               "authentication":["type":"bearer"],
                               "operations":[["name":"readTask","method":"GET","path":"/tasks/{id}",
                                              "requestEncoding":"none","responseFormat":"json",
                                              "inputSchema":schema(["path":schema(["id":["type":"string"]])])]]]
        return ["version":1,"schema":document,"example":example,"capabilities":capabilities,
                "rules":["inputSchema 须为对象，properties 只能包含 path、query、body。",
                         "对象必须声明 properties、additionalProperties: false；required 可省略。",
                         "路径相对于 Base URL 前缀，{id} 独占一段并在 path 中必填。路径参数只允许 ASCII URL 非保留字符。",
                         "query 与 form 为标量或标量数组，数组按同名键重复编码；json 保留嵌套结构。",
                         "GET、HEAD 不接受请求体，HEAD 使用 empty。其他方法可用 none、json 或 form。",
                         "凭证录入或复用均在桌面确认，Manifest 只声明鉴权类型。调用结果为 {data: ...}。",
                         "已有资源用 describe 读取 manifest 与 manifestRevision，校验后用 resource revise 原地更新。",
                         "在已授权的 Base URL、鉴权和模型范围内补充参数或操作，沿用原授权与钥匙串凭证。用户主动限定的接口范围持续生效。",
                         "较大的 JSON 请求体字段须明确声明 maxLength。CLI 使用 invoke URI OP --input FILE|- 传入 JSON。",
                         "直接返回 MP3 的语音合成使用 responseFormat=file、mediaType=audio/mpeg。结果 data 含 file、bytes、sha256 和 contentType。",
                         "JSON 内嵌图片使用 embeddedAssets（例如 pointer=/data/*/b64_json、mediaType=image/png）。POST /images/generations 请求 response_format=b64_json 时会自动识别该字段。图片解码落盘，从 assets[].file 读取文件。",
                         "异步任务可声明 task.kind=submit，使用 idPointer 提取任务编号，并引用 task.kind=status 的 GET。",
                         "查询操作使用 idInput 指定 /path/id 或 /query/id 一类字符串输入，states 把上游状态映射为 submitted、running、succeeded 或 failed。",
                         "连接测试由 KeyPort 固定探测 Base URL，不需要也不应为此声明或修改任何操作。",
                         "上游提供模型列表时，请声明为无必填输入的 GET、路径末段为 models、responseFormat=json 的操作，KeyPort 据此提供模型勾选。"]]
    }
}

private extension String {
    var withLeadingSlash: String { "/" + self }
}

/// Operation pricing is a decimal estimate. A desktop override may also map a billed amount.
struct OperationMetering {
    static let units = ["request","image","video_second","character","credit"]
    let value: Object
    let unit: String
    let currency: String
    let unitPrice: Decimal
    let inputPointer: String?
    let outputPointer: String?
    let billedPointer: String?

    static func decimal(_ raw: Any?) -> Decimal? {
        let text: String
        if let value = raw as? String { text = value }
        else if let value = raw as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() { text = value.stringValue }
        else { return nil }
        guard matches(text,#"(?:0|[1-9][0-9]{0,9})(?:\.[0-9]{1,12})?"#) else { return nil }
        return Decimal(string:text,locale:Locale(identifier:"en_US_POSIX"))
    }

    static func string(_ value: Decimal) -> String { NSDecimalNumber(decimal:value).stringValue }

    init(_ raw: Any,_ path: String,desktop: Bool = false) throws {
        guard let options = raw as? Object else { throw ManifestIssue(path,"计量规则须为对象") }
        try noExtra(options,["unit","currency","unitPrice","quantityPointer","responseQuantityPointer"] +
                    (desktop ? ["billedAmountPointer"] : []),path)
        unit = try supported(options["unit"] as? String,Self.units,at(path,"unit"))
        guard let currency = options["currency"] as? String, matches(currency,#"[A-Z]{3}"#),
              options["unitPrice"] is String, let price = Self.decimal(options["unitPrice"]) else {
            throw ManifestIssue(path,"请选择三字母币种，并以十进制字符串输入单价")
        }
        self.currency = currency
        unitPrice = price
        func pointer(_ key: String) throws -> String? {
            guard let raw = options[key] else { return nil }
            guard let value = raw as? String, value.utf8.count <= 256, matches(value,#"(?:/(?:[^/~*]|~[01])*){1,10}"#) else {
                throw ManifestIssue(at(path,key),"请填写固定 JSON Pointer")
            }
            return value
        }
        inputPointer = try pointer("quantityPointer")
        outputPointer = try pointer("responseQuantityPointer")
        billedPointer = try pointer("billedAmountPointer")
        if let inputPointer, !["path","query","body"].contains(ManifestTask.parts(inputPointer).first ?? "") {
            throw ManifestIssue(at(path,"quantityPointer"),"数量字段须位于 path、query 或 body")
        }
        if unit != "request", inputPointer == nil, outputPointer == nil {
            throw ManifestIssue(path,"此计费单位需要数量字段")
        }
        value = options
    }

    func quantity(_ object: Any,_ pointer: String?) -> Decimal? {
        guard let pointer else { return unit == "request" ? 1 : nil }
        let raw = ManifestTask.member(object,pointer)
        if unit == "character", let text = raw as? String { return Decimal(text.unicodeScalars.count) }
        return Self.decimal(raw)
    }

    static var schema: Object {
        ["type":"object","additionalProperties":false,"required":["unit","currency","unitPrice"],
         "properties":["unit":["enum":units],"currency":["type":"string","pattern":"^[A-Z]{3}$"],
            "unitPrice":["type":"string"],"quantityPointer":["type":"string"],"responseQuantityPointer":["type":"string"]]]
    }
}
