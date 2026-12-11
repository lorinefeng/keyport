import Darwin
import Foundation

private func malformedJSON() -> Failure {
    Failure("上游返回的 JSON 无效",code:"upstream_format")
}

private func invalidBase64() -> Failure {
    Failure("上游返回的内嵌文件编码无效",code:"asset_encoding_invalid")
}

private final class ResponseSpool {
    let file: FileHandle
    let progress: ((Object) -> Void)?
    var error: Failure?
    private var received = 0
    private var nextProgress = DispatchTime.now()

    init(_ file: FileHandle,progress: ((Object) -> Void)?) {
        self.file = file
        self.progress = progress
    }

    func receive(_ data: Data) -> Bool {
        do { try file.write(contentsOf:data) }
        catch {
            self.error = Failure("无法缓存上游响应，请检查磁盘空间",code:"asset_write_failed")
            return false
        }
        received += data.count
        if DispatchTime.now() >= nextProgress {
            nextProgress = .now() + .milliseconds(750)
            progress?(["bytesReceived":received])
        }
        return true
    }
}

private let receiveEmbeddedJSON: kp_stream_receiver = { context,pointer,count in
    guard let context, let pointer else { return 0 }
    let spool = Unmanaged<ResponseSpool>.fromOpaque(context).takeUnretainedValue()
    return spool.receive(Data(bytes:pointer,count:count)) ? 1 : 0
}

func retrieveEmbeddedJSON(url: String,method: String,body: Data?,contentType: String?,endpoint: CustomEndpoint,
                          header: String?,root: URL,secret: String,options: ManifestEmbeddedAssets,limit: Int?,
                          progress: ((Object) -> Void)?) throws -> EmbeddedJSON {
    // Raw JSON is only needed during extraction. A nameless spool disappears on close or interruption.
    guard let scratch = tmpfile() else { throw Failure("无法缓存上游响应",code:"asset_write_failed") }
    defer { fclose(scratch) }
    let file = FileHandle(fileDescriptor:fileno(scratch),closeOnDealloc:false)
    let spool = ResponseSpool(file,progress:progress)
    let data = body.map(Array.init)
    var status = 0, metadata = kp_response_metadata()
    func transfer(_ pointer: UnsafePointer<UInt8>?) -> Int32 {
        kp_media_request(url,header,method,pointer,data?.count ?? 0,contentType.map { "Content-Type: " + $0 },
                         endpoint.literalIP,endpoint.port,Int.max,"application/json",nil,
                         Unmanaged.passUnretained(spool).toOpaque(),receiveEmbeddedJSON,&status,&metadata)
    }
    let result = data.map { ($0.isEmpty ? [0] : $0).withUnsafeBufferPointer { transfer($0.baseAddress) } } ?? transfer(nil)
    if let error = spool.error { throw error }
    if status > 0 && !(200..<300).contains(status) { throw upstreamHTTPFailure(status) }
    if metadata.media_mismatch == 1 { throw Failure("上游响应需要使用 JSON",code:"upstream_format") }
    guard result == 0, (200..<300).contains(status) else { throw Failure("上游传输失败",code:"upstream_transport") }
    try file.seek(toOffset:0)
    var reader = EmbeddedJSONReader(file:file,secret:secret,root:root,mediaType:options.mediaType,remaining:limit)
    return try reader.read(pointer:options.pointer)
}

struct EmbeddedJSON {
    let value: Any
    let staged: [StagedMedia]
    let errors: [String]
}

// Extract only the declared JSON Pointer. Keep the rest as bounded JSON for Foundation to validate.
private struct EmbeddedJSONReader {
    let file: FileHandle
    let secret: String
    let root: URL
    let mediaType: String
    var remaining: Int?
    private var buffer = [UInt8]()
    private var offset = 0
    private var metadata = Data()
    private var staged = [StagedMedia]()
    private var errors = Set<String>()
    private var found = 0

    init(file: FileHandle,secret: String,root: URL,mediaType: String,remaining: Int?) {
        self.file = file
        self.secret = secret
        self.root = root
        self.mediaType = mediaType
        self.remaining = remaining
    }

    mutating func read(pointer: String) throws -> EmbeddedJSON {
        try value(ManifestTask.parts(pointer)[...],depth:0)
        try skipWhitespace()
        guard try peek() == nil, let value = try? JSONSerialization.jsonObject(with:metadata,options:[.fragmentsAllowed]) else {
            throw malformedJSON()
        }
        if found == 0 { errors.insert("asset_embedded_missing") }
        return EmbeddedJSON(value:value,staged:staged,errors:errors.sorted())
    }

    private mutating func peek() throws -> UInt8? {
        if offset == buffer.count {
            buffer = try file.read(upToCount:64 * 1024).map(Array.init) ?? []
            offset = 0
        }
        return buffer.isEmpty ? nil : buffer[offset]
    }

    private mutating func next() throws -> UInt8 {
        guard let byte = try peek() else { throw malformedJSON() }
        offset += 1
        return byte
    }

    private mutating func skipWhitespace() throws {
        while let byte = try peek(), [9,10,13,32].contains(byte) { offset += 1 }
    }

    private mutating func append<S: Sequence>(_ bytes: S) throws where S.Element == UInt8 {
        metadata.append(contentsOf:bytes)
        guard metadata.count <= 1_048_576 else {
            throw Failure("移除文件内容后的响应元数据仍超过 1 MiB",code:"upstream_response_too_large")
        }
    }

    private mutating func expect(_ byte: UInt8) throws {
        guard try next() == byte else { throw malformedJSON() }
        try append([byte])
    }

    private mutating func value(_ path: ArraySlice<String>?,depth: Int) throws {
        guard depth <= 64 else { throw malformedJSON() }
        try skipWhitespace()
        guard let byte = try peek() else { throw malformedJSON() }
        if path?.isEmpty == true {
            found += 1
            if byte == 34 {
                try extract()
                try append("null".utf8)
                return
            }
            errors.insert("asset_encoding_invalid")
        }
        if byte == 123 || byte == 91 {
            try container(path,depth:depth,object:byte == 123)
        } else if byte == 34 {
            try metadataString()
        } else {
            let start = metadata.count
            while let byte = try peek(), ![9,10,13,32,44,93,125].contains(byte) {
                offset += 1
                try append([byte])
            }
            guard metadata.count > start else { throw malformedJSON() }
        }
    }

    private mutating func container(_ path: ArraySlice<String>?,depth: Int,object: Bool) throws {
        let end: UInt8 = object ? 125 : 93
        try expect(object ? 123 : 91)
        try skipWhitespace()
        if try peek() == end { try expect(end); return }
        var index = 0
        var keys = Set<String>()
        while true {
            let matches: Bool
            if object {
                let start = metadata.count
                try metadataString()
                guard let key = try? JSONSerialization.jsonObject(with:metadata.subdata(in:start..<metadata.count),
                                                                  options:[.fragmentsAllowed]) as? String,
                      keys.insert(key).inserted else { throw malformedJSON() }
                try skipWhitespace()
                try expect(58)
                matches = path?.first == key
            } else {
                matches = path?.first == "*" || path?.first == String(index)
            }
            try value(matches ? path?.dropFirst() : nil,depth:depth + 1)
            try skipWhitespace()
            if try peek() == end { try expect(end); return }
            try expect(44)
            try skipWhitespace()
            index += 1
        }
    }

    // Runs are delimited by a JSON quote or escape and never span the fixed-size I/O buffer.
    private mutating func stringRun() throws -> (bytes: ArraySlice<UInt8>,escape: [UInt8],end: Bool) {
        guard try peek() != nil else { throw malformedJSON() }
        let start = offset
        while offset < buffer.count {
            let byte = buffer[offset]
            if byte < 32 { throw malformedJSON() }
            if byte == 34 || byte == 92 {
                let run = buffer[start..<offset]
                offset += 1
                if byte == 34 { return (run,[],true) }
                let escaped = try next()
                if escaped == 117 {
                    let hex = try (0..<4).map { _ in try next() }
                    guard hex.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
                        throw malformedJSON()
                    }
                    return (run,[escaped] + hex,false)
                }
                guard [34,47,92,98,102,110,114,116].contains(escaped) else { throw malformedJSON() }
                return (run,[escaped],false)
            }
            offset += 1
        }
        return (buffer[start..<offset],[],false)
    }

    private mutating func metadataString() throws {
        try expect(34)
        while true {
            let run = try stringRun()
            try append(run.bytes)
            if !run.escape.isEmpty { try append([92] + run.escape) }
            if run.end { try append([34]); return }
        }
    }

    private mutating func extract() throws {
        _ = try next()
        var asset: StagedMedia?
        if found <= 8 {
            do { asset = try StagedMedia(mediaType:mediaType,secret:secret,root:root,progress:nil) }
            catch { errors.insert("asset_write_failed") }
        } else { errors.insert("asset_count_limit") }
        var decoder = Base64FileWriter(remaining:remaining)
        while true {
            let run = try stringRun()
            if let open = asset {
                do {
                    try decoder.receive(run.bytes,escape:run.escape,end:run.end,writer:open.writer)
                } catch {
                    errors.insert((error as? Failure)?.code ?? "asset_write_failed")
                    asset = nil
                }
            }
            if run.end { break }
        }
        if let asset {
            staged.append(asset)
            if let limit = remaining { remaining = limit - asset.writer.received }
        }
    }
}

private struct Base64FileWriter {
    let remaining: Int?
    private var pending = Data()
    private var padded = false

    init(remaining: Int?) { self.remaining = remaining }

    mutating func receive(_ run: ArraySlice<UInt8>,escape: [UInt8],end: Bool,writer: MediaWriter) throws {
        if padded && (!run.isEmpty || !escape.isEmpty) { throw invalidBase64() }
        pending.append(contentsOf:run)
        if !escape.isEmpty {
            if escape == [47] { pending.append(47) }
            else if escape.count == 5,
                    let byte = UInt8(String(decoding:escape.dropFirst(),as:UTF8.self),radix:16) { pending.append(byte) }
            else { throw invalidBase64() }
        }
        guard end || pending.count >= 32 * 1024 else { return }
        let count = pending.count / 4 * 4
        if end && count != pending.count { throw invalidBase64() }
        if count > 0 {
            let encoded = pending.prefix(count)
            if encoded.contains(61) {
                let padding = encoded.reversed().prefix(while:{ $0 == 61 }).count
                guard (1...2).contains(padding), !encoded.dropLast(padding).contains(61),
                      count == pending.count else { throw invalidBase64() }
                padded = true
            }
            guard let data = Data(base64Encoded:encoded) else { throw invalidBase64() }
            if let remaining, data.count > remaining - writer.received {
                throw Failure("内嵌文件超过此操作配置的上限",code:"asset_too_large")
            }
            guard writer.receive(data) else { throw writer.error ?? invalidBase64() }
            pending = Data(pending.suffix(pending.count - count))
        }
        if end && writer.received == 0 { throw invalidBase64() }
    }
}
