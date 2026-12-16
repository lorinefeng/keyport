import Foundation

func executeManifestRequest(operation: ManifestOperation, input: Object, endpoint: CustomEndpoint, secret: String,
                            header: String?,requestID: String?,root: URL,progress: ((Object) -> Void)?,
                            taskCache: TaskMediaCache? = nil,resourceBinding: String? = nil) throws -> Object {
    let request = try operation.request(input,endpoint:endpoint)
    var header = header
    if let name = operation.idempotencyHeader, let requestID,
       let id = UUID(uuidString:requestID) {
        let idempotency = name + ": " + id.uuidString
        header = header.map { $0 + "\n" + idempotency } ?? idempotency
    }
    if let media = operation.mediaType {
        let download = {
            try retrieveMedia(url:request.url,method:operation.method,body:request.body,contentType:request.contentType,
                              endpoint:endpoint,header:header,secret:secret,mediaType:media,root:root,
                              limit:operation.maxResponseBytes,progress:progress)
        }
        let result: (asset: Object,reused: Bool)
        let path = operation.path.split(separator:"/")
        if let taskCache, let resourceBinding, operation.method == "GET", request.body == nil,
           path.last == "result", path.dropLast().last?.hasPrefix("{") == true {
            let key = digest(try bytes(["binding":resourceBinding,"operation":operation.descriptor,"url":request.url]))
            result = try taskCache.fetch(key:key,download:download)
        } else {
            result = (try download(),false)
        }
        let asset = result.asset
        var envelope = asset
        envelope["data"] = asset
        envelope["assets"] = [asset]
        if result.reused { envelope["assetReused"] = true }
        return envelope
    }
    if let embedded = embeddedMedia(for:operation,input:input) {
        let extracted = try retrieveEmbeddedJSON(url:request.url,method:operation.method,body:request.body,
            contentType:request.contentType,endpoint:endpoint,header:header,root:root,secret:secret,options:embedded,
            limit:operation.maxResponseBytes,progress:progress)
        try inspectManifestResponse(extracted.value,secret:secret)
        var answer = try operation.task?.response(extracted.value,input:input) ?? [:]
        answer["data"] = projectResponse(extracted.value)
        if operation.task == nil || answer["state"] as? String == "succeeded" {
            var assets = [Object]()
            var errors = extracted.errors
            for staged in extracted.staged {
                do { assets.append(try staged.publish()) }
                catch { errors.append((error as? Failure)?.code ?? "asset_write_failed") }
            }
            if !assets.isEmpty { answer["assets"] = assets }
            if !errors.isEmpty { answer["assetErrors"] = errors }
        }
        return answer
    }
    var pointer: UnsafeMutablePointer<UInt8>?
    var length = 0, status = 0
    var metadata = kp_response_metadata()
    let payload = request.body.map(Array.init)
    let responseLimit = 1_048_576
    func transfer(_ body: UnsafePointer<UInt8>?) -> Int32 {
        kp_http_request(request.url,header,operation.method,body,payload?.count ?? 0,
                        request.contentType.map { "Content-Type: " + $0 },
                        endpoint.literalIP,endpoint.port,responseLimit,&pointer,&length,&status,&metadata)
    }
    // libcurl uses a non-null pointer even for an explicitly empty form.
    let result = payload.map { ($0.isEmpty ? [0] : $0).withUnsafeBufferPointer { transfer($0.baseAddress) } } ?? transfer(nil)
    defer { free(pointer) }
    if status > 0 && !(200..<300).contains(status) { throw upstreamHTTPFailure(status) }
    if operation.response != "empty", (200..<300).contains(status),
       let detected = metadata.media_type.map({ String(cString:$0) }) {
        let mode = manifestMediaTypes[detected] == nil ? "按官方文档声明相应的 mediaType" : "声明 mediaType=\(detected)"
        throw Failure("上游返回二进制内容。请原地修订此操作为 responseFormat=file，并\(mode)。",
                      code:"upstream_binary_requires_file")
    }
    if metadata.limit_exceeded == 1 { throw responseLimitFailure(metadata,limit:responseLimit,media:false) }
    guard result == 0, (200..<300).contains(status) else {
        throw Failure("上游传输失败",code:"upstream_transport")
    }
    let data = pointer.map { Data(bytes:$0,count:length) } ?? Data()
    let output: Any
    var assets = [Object]()
    var assetErrors = [String]()
    var assetDiagnostics = [Object]()
    var taskResult = Object()
    if operation.response == "empty" {
        guard data.isEmpty else { throw Failure("上游返回了未声明的响应体",code:"upstream_format") }
        output = NSNull()
    } else if operation.response == "text", metadata.format == 2, let text = String(data:data,encoding:.utf8) {
        try inspectManifestResponse(text,secret:secret)
        output = redactManifestText(text)
    } else if operation.response == "json", metadata.format == 1,
              let value = try? JSONSerialization.jsonObject(with:data,options:[.fragmentsAllowed]) {
        try inspectManifestResponse(value,secret:secret)
        output = projectResponse(value)
        if let task = operation.task { taskResult = try task.response(value,input:input) }
        let hasResult = operation.task == nil || taskResult["state"] as? String == "succeeded"
        if let links = operation.assetLinks, hasResult {
            let candidates = links.links(in:value)
            if candidates.isEmpty { assetErrors.append("asset_link_missing") }
            for raw in candidates {
                do {
                    let target = try manifestAssetTarget(raw,links:links,endpoint:endpoint)
                    assets.append(try retrieveMedia(url:raw,method:"GET",body:nil,contentType:nil,endpoint:target,header:nil,
                                                    secret:secret,mediaType:links.mediaType,root:root,
                                                    limit:operation.maxResponseBytes,progress:progress))
                } catch let error as Failure {
                    let code = error.code == "upstream_auth" ? "asset_link_forbidden" : error.code
                    assetErrors.append(code)
                    if var details = error.details {
                        details["code"] = code
                        assetDiagnostics.append(details)
                    }
                } catch {
                    assetErrors.append("asset_transport")
                }
            }
        }
    } else {
        throw Failure("响应的媒体类型或正文与 Manifest 声明不一致",code:"upstream_format")
    }
    var answer = taskResult
    answer["data"] = output
    if !assets.isEmpty { answer["assets"] = assets }
    if !assetErrors.isEmpty { answer["assetErrors"] = assetErrors }
    if !assetDiagnostics.isEmpty { answer["assetDiagnostics"] = assetDiagnostics }
    return answer
}

private func embeddedMedia(for operation: ManifestOperation,input: Object) -> ManifestEmbeddedAssets? {
    let configured = operation.embeddedAssets
    let imagePointer = "/data/*/b64_json"
    guard operation.method == "POST", operation.response == "json",
          operation.path.hasSuffix("/images/generations"),
          let body = input["body"] as? Object, body["response_format"] as? String == "b64_json",
          configured == nil || (configured?.pointer == imagePointer && configured?.mediaType.hasPrefix("image/") == true) else {
        return configured
    }
    let format = (body["output_format"] as? String)?.lowercased()
    let mediaType: String
    switch format {
    case "jpeg","jpg": mediaType = "image/jpeg"
    case "webp": mediaType = "image/webp"
    case "png": mediaType = "image/png"
    default: mediaType = configured?.mediaType ?? "image/png"
    }
    return ManifestEmbeddedAssets(pointer:imagePointer,mediaType:mediaType)
}

private func manifestAssetTarget(_ raw: String,links: ManifestAssetLinks,endpoint: CustomEndpoint) throws -> CustomEndpoint? {
    let invalid = Failure("媒体地址不属于已批准的下载端点",code:"asset_host_mismatch")
    guard var url = URLComponents(string:raw), let host = url.host?.lowercased(),
          url.fragment == nil, url.user == nil, url.password == nil else { throw invalid }
    url.query = nil
    let base = endpoint.path.trimmingCharacters(in:CharacterSet(charactersIn:"/"))
    if links.hosts.contains("same-origin"), let clean = url.string, let target = try? CustomEndpoint(clean),
       target.origin == endpoint.origin,
       base.isEmpty || target.path.hasPrefix("/" + base + "/") {
        return target
    }
    guard links.hosts.contains(host), (try? mediaURL(raw)) != nil else { throw invalid }
    return nil
}

/// 从上游模型列表响应提取模型 ID：兼容 {data:[{id}]} 与 {models:[{name}]} 两种结构。
func manifestModelIDs(_ value: Any?) -> [String] {
    guard let object = value as? Object else { return [] }
    let rows = (object["data"] as? [Any]) ?? (object["models"] as? [Any]) ?? []
    var seen = Set<String>(), result = [String]()
    for row in rows.prefix(2048) {
        guard let row = row as? Object, let id = (row["id"] as? String ?? row["name"] as? String),
              !id.isEmpty, id.utf8.count <= 256, seen.insert(id).inserted else { continue }
        result.append(id)
    }
    return result
}

func inspectManifestResponse(_ value: Any, secret: String) throws {
    guard !secret.isEmpty else { return }
    let raw = Data(secret.utf8)
    let base64 = raw.base64EncodedString()
    let base64URL = base64.replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"")
    let patterns = [secret,base64,base64URL]
    func contains(_ value: Any) -> Bool {
        if let text = value as? String {
            return patterns.contains { text.contains($0) || text.removingPercentEncoding?.contains($0) == true }
        }
        if let object = value as? Object { return object.contains { contains($0.key) || contains($0.value) } }
        if let array = value as? [Any] { return array.contains(where:contains) }
        return false
    }
    guard !contains(value) else { throw Failure("响应包含凭证，已阻止返回",code:"credential_echo") }
}

private func redactManifestText(_ text: String) -> String {
    let urls = try! NSRegularExpression(pattern:#"https?://[^\s<>\"']+"#)
    let range = NSRange(text.startIndex..<text.endIndex,in:text)
    var result = text
    for match in urls.matches(in:text,range:range).reversed() {
        guard let range = Range(match.range,in:result) else { continue }
        let url = String(result[range])
        if let projected = projectResponse(url) as? String { result.replaceSubrange(range,with:projected) }
    }
    return result
}
