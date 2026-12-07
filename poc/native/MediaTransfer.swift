import CryptoKit
import Darwin
import Foundation

func responseLimitFailure(_ metadata: kp_response_metadata,limit: Int,media: Bool) -> Failure {
    let size = if metadata.declared_bytes >= Int64(metadata.observed_bytes) {
        "上游声明 \(metadata.declared_bytes) 字节"
    } else {
        "已收到至少 \(metadata.observed_bytes) 字节"
    }
    return Failure("响应超过 \(limit) 字节的上限。\(size)。",code:media ? "asset_too_large" : "upstream_response_too_large")
}

final class MediaWriter {
    let file: FileHandle
    let progress: ((Object) -> Void)?
    var hash = SHA256()
    var received = 0
    var prefix = Data()
    var error: Failure?
    private var pending = Data()
    private let forbidden: [Data]
    private let overlap: Int
    private var nextProgress = DispatchTime.now()

    init(file: FileHandle,secret: String,progress: ((Object) -> Void)?) {
        self.file = file
        self.progress = progress
        let raw = Data(secret.utf8)
        let base64 = raw.base64EncodedString()
        let base64URL = base64.replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_")
            .replacingOccurrences(of:"=",with:"")
        forbidden = secret.isEmpty ? [] : [raw,Data(base64.utf8),Data(base64URL.utf8)]
        overlap = max(0,(forbidden.map(\.count).max() ?? 1) - 1)
    }

    func receive(_ data: Data) -> Bool {
        if !forbidden.isEmpty {
            pending.append(data)
            if forbidden.contains(where:{ pending.range(of:$0) != nil }) {
                error = Failure("媒体响应包含凭证，已阻止保存",code:"credential_echo")
                return false
            }
            pending = Data(pending.suffix(overlap))
        }
        do { try file.write(contentsOf:data) }
        catch {
            self.error = Failure("无法保存媒体文件，请检查磁盘空间",code:"asset_write_failed")
            return false
        }
        hash.update(data:data)
        received += data.count
        if prefix.count < 32 { prefix.append(data.prefix(32 - prefix.count)) }
        if DispatchTime.now() >= nextProgress {
            nextProgress = .now() + .milliseconds(750)
            progress?(["bytesReceived":received])
        }
        return true
    }

    func matchesMedia(_ media: String) -> Bool {
        let ascii = String(decoding:prefix,as:UTF8.self)
        switch media {
        case "image/png": return prefix.starts(with:[137,80,78,71,13,10,26,10])
        case "image/jpeg": return prefix.starts(with:[0xff,0xd8,0xff])
        case "image/webp": return prefix.starts(with:Data("RIFF".utf8)) && prefix.dropFirst(8).starts(with:Data("WEBP".utf8))
        case "image/gif": return ascii.hasPrefix("GIF87a") || ascii.hasPrefix("GIF89a")
        case "video/mp4","video/quicktime","audio/mp4":
            return prefix.dropFirst(4).starts(with:Data("ftyp".utf8))
        case "audio/mpeg":
            return ascii.hasPrefix("ID3") || (prefix.count > 1 && prefix[0] == 0xff && prefix[1] & 0xe0 == 0xe0)
        case "audio/wav": return ascii.hasPrefix("RIFF") && prefix.dropFirst(8).starts(with:Data("WAVE".utf8))
        default: return false
        }
    }
}

private let mediaReceiver: kp_stream_receiver = { context, pointer, length in
    guard let context, let pointer else { return 0 }
    let writer = Unmanaged<MediaWriter>.fromOpaque(context).takeUnretainedValue()
    return writer.receive(Data(bytes:pointer,count:length)) ? 1 : 0
}

func suggestedAssetName(_ disposition: String,mediaType: String,suffix: String,secret: String) -> String? {
    let headerControls = CharacterSet.controlCharacters.subtracting(CharacterSet(charactersIn:"\t"))
    let decoded = disposition.removingPercentEncoding ?? disposition
    guard !disposition.isEmpty, disposition.utf8.count < 1024,
          decoded.rangeOfCharacter(from:headerControls) == nil else { return nil }
    // 由 Foundation 解码引用字符串和 filename*。比较回退名可以识别缺失或无法解析的名称。
    let placeholder = URL(string:"https://asset.invalid/keyport-unnamed-media")!
    let headers = ["Content-Type":mediaType]
    let response = HTTPURLResponse(url:placeholder,statusCode:200,httpVersion:"HTTP/1.1",
                                   headerFields:headers.merging(["Content-Disposition":disposition]) { _,name in name })
    let fallback = HTTPURLResponse(url:placeholder,statusCode:200,httpVersion:"HTTP/1.1",headerFields:headers)
    guard let suggested = response?.suggestedFilename, suggested != fallback?.suggestedFilename,
          let component = suggested.split(whereSeparator:{ $0 == "/" || $0 == "\\" }).last else { return nil }
    let unsafe = CharacterSet.controlCharacters.union(.illegalCharacters).union(CharacterSet(charactersIn:":"))
    let name = String(component).precomposedStringWithCanonicalMapping
    guard !name.isEmpty, name.rangeOfCharacter(from:unsafe) == nil,
          (try? inspectManifestResponse(name,secret:secret)) != nil else { return nil }
    let stem = (name as NSString).deletingPathExtension
        .trimmingCharacters(in:.whitespacesAndNewlines.union(CharacterSet(charactersIn:".")))
    guard !stem.isEmpty, stem.utf8.count <= 180 else { return nil }
    return stem + "." + suffix
}

func recoverMediaSpool(_ root: URL) throws {
    let directory = root.appendingPathComponent("assets",isDirectory:true)
    guard FileManager.default.fileExists(atPath:directory.path) else { return }
    for item in try FileManager.default.contentsOfDirectory(at:directory,includingPropertiesForKeys:nil) {
        let name = manifestMediaTypes.values.contains(item.pathExtension) ?
            item.deletingPathExtension().lastPathComponent : item.lastPathComponent
        if name.hasPrefix("."), name.hasSuffix(".part"), UUID(uuidString:String(name.dropFirst().dropLast(5))) != nil {
            try FileManager.default.removeItem(at:item)
        }
    }
}

func retrieveMedia(url: String,method: String,body: Data?,contentType: String?,endpoint: CustomEndpoint?,
                   header: String?,secret: String,mediaType: String,root: URL,
                   limit: Int?,progress: ((Object) -> Void)?,validate: ((URL) throws -> Object)? = nil) throws -> Object {
    let staged = try StagedMedia(mediaType:mediaType,secret:secret,root:root,progress:progress)
    let writer = staged.writer
    let data = body.map(Array.init)
    var status = 0
    var metadata = kp_response_metadata()
    let headers = [header,"Accept: " + mediaType + ", application/octet-stream"].compactMap { $0 }.joined(separator:"\n")
    func transfer(_ pointer: UnsafePointer<UInt8>?) -> Int32 {
        kp_media_request(url,headers,method,pointer,data?.count ?? 0,contentType.map { "Content-Type: " + $0 },
                         endpoint?.literalIP,endpoint?.port ?? 0,limit ?? Int.max,mediaType,0,
                         Unmanaged.passUnretained(writer).toOpaque(),mediaReceiver,&status,&metadata)
    }
    let result = data.map { ($0.isEmpty ? [0] : $0).withUnsafeBufferPointer { transfer($0.baseAddress) } } ?? transfer(nil)
    if let error = writer.error { throw error }
    if status > 0 && !(200..<300).contains(status) { throw upstreamHTTPFailure(status) }
    if let limit, metadata.limit_exceeded == 1 { throw responseLimitFailure(metadata,limit:limit,media:true) }
    if metadata.media_mismatch == 1 {
        let reported = metadata.media_type.map { "上游返回 " + String(cString:$0) + "。" } ?? ""
        throw Failure("媒体类型不匹配。配置要求 \(mediaType)。" + reported,code:"asset_type_mismatch")
    }
    guard result == 0 else { throw Failure("媒体传输失败",code:"asset_transport") }
    let disposition = withUnsafeBytes(of:&metadata.content_disposition) { storage in
        String(decoding:storage.prefix { $0 != 0 },as:UTF8.self)
    }
    return try staged.publish(disposition:disposition,validate:validate)
}

final class StagedMedia {
    let writer: MediaWriter
    private let mediaType: String
    private let suffix: String
    private let secret: String
    private let staging: URL
    private let final: URL

    init(mediaType: String,secret: String,root: URL,progress: ((Object) -> Void)?) throws {
        guard let suffix = manifestMediaTypes[mediaType] else { throw Failure("媒体格式不受支持",code:"upstream_format") }
        self.mediaType = mediaType
        self.suffix = suffix
        self.secret = secret
        let directory = root.appendingPathComponent("assets",isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let identifier = UUID().uuidString.lowercased()
        staging = directory.appendingPathComponent("." + identifier + ".part." + suffix)
        final = directory.appendingPathComponent(identifier + "." + suffix)
        let descriptor = open(staging.path,O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW,0o600)
        guard descriptor >= 0 else { throw Failure("无法创建媒体文件",code:"asset_write_failed") }
        let file = FileHandle(fileDescriptor:descriptor,closeOnDealloc:true)
        writer = MediaWriter(file:file,secret:secret,progress:progress)
    }
    deinit {
        try? writer.file.close()
        try? FileManager.default.removeItem(at:staging)
    }

    func publish(disposition: String = "",validate: ((URL) throws -> Object)? = nil) throws -> Object {
        guard writer.matchesMedia(mediaType) else {
            throw Failure("文件内容与声明的 \(mediaType) 格式不符",code:"asset_type_mismatch")
        }
        try writer.file.synchronize()
        try writer.file.close()
        var asset = try validate?(staging) ?? [:]
        try FileManager.default.moveItem(at:staging,to:final)
        asset["file"] = final.path
        asset["sha256"] = writer.hash.finalize().map { String(format:"%02x",$0) }.joined()
        asset["bytes"] = writer.received
        asset["mediaType"] = mediaType
        asset["contentType"] = mediaType
        asset["name"] = suggestedAssetName(disposition,mediaType:mediaType,suffix:suffix,secret:secret)
        return asset
    }
}
