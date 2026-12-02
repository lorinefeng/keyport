import Foundation

private final class ChatStream {
    let secret: String
    let credentialPatterns: [Data]
    let emit: (Object) -> Void
    let meter: ModelCallMeter?
    var incomplete = Data()
    var event = [String]()
    var tail = Data()
    var text = ""
    var finished = false
    var error: Error?

    init(secret: String, meter: ModelCallMeter?, emit: @escaping (Object) -> Void) {
        self.secret = secret
        var values = [secret, Data(secret.utf8).base64EncodedString()]
        if let encoded = secret.addingPercentEncoding(withAllowedCharacters:.alphanumerics) { values.append(encoded) }
        credentialPatterns = values.filter { !$0.isEmpty }.map { Data($0.utf8) }
        self.emit = emit
        self.meter = meter
    }

    func accept(_ data: Data) throws {
        incomplete.append(data)
        while let newline = incomplete.firstIndex(of:10) {
            let line = incomplete[..<newline]
            try require(line.count <= 16384,"模型事件超过长度限制")
            guard var decoded = String(data:line,encoding:.utf8) else { throw Failure("模型事件编码无效") }
            if decoded.hasSuffix("\r") { decoded.removeLast() }
            incomplete = Data(incomplete[(newline+1)...])
            if decoded.isEmpty {
                if !event.isEmpty { try receiveEvent(event.joined(separator:"\n")); event.removeAll() }
            } else if decoded.hasPrefix("data:") {
                let value = decoded.dropFirst(5)
                event.append(String(value.hasPrefix(" ") ? value.dropFirst() : value))
                try require(event.count <= 8,"模型事件超过长度限制")
            }
        }
        try require(incomplete.count <= 16384,"模型事件超过长度限制")
    }

    private func receiveEvent(_ value: String) throws {
        if value == "[DONE]" { finished = true; return }
        let event = try verifiedJSON(Data(value.utf8),secret:secret)
        if event["error"] != nil { throw Failure("上游模型中断了流式输出",code:"upstream_stream") }
        meter?.receive(event,wire:.chat)
        guard let choice = (event["choices"] as? [Object])?.first else { return }
        let delta = choice["delta"] as? Object
        let part = delta?["content"] as? String ?? ""
        if !part.isEmpty || !(delta?["reasoning_content"] as? String ?? "").isEmpty {
            meter?.sawOutput(visible:!part.isEmpty)
        }
        if !part.isEmpty {
            try require(!finished,"模型流在完成后仍发送内容")
            tail.append(Data(part.utf8))
            try require(!credentialPatterns.contains(where:{ tail.range(of:$0) != nil }),"响应包含凭证，已阻止返回")
            text += part
            let overlap = (credentialPatterns.map(\.count).max() ?? 1) - 1
            var cut = max(0,tail.count - overlap)
            while cut > 0 && cut < tail.count && tail[cut] & 0xc0 == 0x80 { cut -= 1 }
            if cut > 0 {
                emit(["event":"text","text":String(decoding:tail.prefix(cut),as:UTF8.self)])
                tail = Data(tail.dropFirst(cut))
            }
        }
        if choice["finish_reason"] is String { finished = true }
    }

    func result() throws -> Object {
        try require(finished && incomplete.isEmpty && event.isEmpty && !text.isEmpty,"模型流没有完整结束")
        if !tail.isEmpty { emit(["event":"text","text":String(decoding:tail,as:UTF8.self)]) }
        return ["text":text]
    }
}

func modelStream(_ resource: Object, _ request: (path:String,body:Object), secret: String,
                 meter: ModelCallMeter? = nil,
                 emit: @escaping (Object) -> Void) throws -> Object {
    let base = try field(resource,"origin") + request.path
    let endpoint = try CustomEndpoint(base)
    let query = resource["authKind"] as? String == "query"
    let url = try query ? authURL(base,field(resource,"header"),secret) : base
    let header = try query || resource["authKind"] as? String == "none" ? nil : authHeader(resource,secret)
    var body = request.body
    body["stream"] = true
    if meter != nil { body["stream_options"] = ["include_usage":true] }
    let payload = String(decoding:try bytes(body),as:UTF8.self)
    let stream = ChatStream(secret:secret,meter:meter,emit:emit)
    var status = 0
    let receiver: kp_stream_receiver = { context, pointer, size in
        guard let context, let pointer else { return 0 }
        let stream = Unmanaged<ChatStream>.fromOpaque(context).takeUnretainedValue()
        do { try stream.accept(Data(bytes:pointer,count:size)); return 1 }
        catch { stream.error = error; return 0 }
    }
    let outcome = withExtendedLifetime(stream) {
        kp_stream(url,header,payload,1_048_576,endpoint.literalIP,endpoint.port,
                  Unmanaged.passUnretained(stream).toOpaque(),receiver,&status)
    }
    if let error = stream.error { throw error }
    guard outcome == 0 else { throw Failure("上游流式传输失败",code:"upstream_transport") }
    guard (200..<300).contains(status) else { throw upstreamHTTPFailure(status) }
    return try stream.result()
}
