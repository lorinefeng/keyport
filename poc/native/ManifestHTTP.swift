import Foundation

func executeManifestRequest(operation: ManifestOperation, input: Object, endpoint: CustomEndpoint, secret: String,
                            header: String?) throws -> Object {
    let request = try operation.request(input,endpoint:endpoint)
    var pointer: UnsafeMutablePointer<UInt8>?
    var length = 0, status = 0
    var format: Int32 = 0
    let payload = request.body.map(Array.init)
    func transfer(_ body: UnsafePointer<UInt8>?) -> Int32 {
        kp_http_request(request.url,header,operation.method,body,payload?.count ?? 0,
                        request.contentType.map { "Content-Type: " + $0 },
                        endpoint.literalIP,endpoint.port,1_048_576,&pointer,&length,&status,&format)
    }
    // libcurl uses a non-null pointer even for an explicitly empty form.
    let result = payload.map { ($0.isEmpty ? [0] : $0).withUnsafeBufferPointer { transfer($0.baseAddress) } } ?? transfer(nil)
    defer { free(pointer) }
    guard result == 0 else { throw Failure("上游传输失败或响应超过体积限制",code:"upstream_transport") }
    guard (200..<300).contains(status) else { throw upstreamHTTPFailure(status) }
    let data = pointer.map { Data(bytes:$0,count:length) } ?? Data()
    let output: Any
    if operation.response == "empty" {
        guard data.isEmpty else { throw Failure("上游返回了未声明的响应体",code:"upstream_format") }
        output = NSNull()
    } else if operation.response == "text", format == 2, let text = String(data:data,encoding:.utf8) {
        try inspectManifestResponse(text,secret:secret)
        output = redactManifestText(text)
    } else if operation.response == "json", format == 1,
              let value = try? JSONSerialization.jsonObject(with:data,options:[.fragmentsAllowed]) {
        try inspectManifestResponse(value,secret:secret)
        output = projectResponse(value)
    } else {
        throw Failure("响应的媒体类型或正文与 Manifest 声明不一致",code:"upstream_format")
    }
    return ["data":output]
}

private func inspectManifestResponse(_ value: Any, secret: String) throws {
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
