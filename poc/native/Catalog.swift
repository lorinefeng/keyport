import Foundation

struct ProviderCatalog: Decodable {
    let version: Int
    let providers: [ProviderPreset]

    static let bundled: ProviderCatalog? = {
        let url = assets.appendingPathComponent("ProviderRegistry.json")
        return try? JSONDecoder().decode(ProviderCatalog.self,from:Data(contentsOf:url))
    }()

    static func provider(_ id: String) -> ProviderPreset? {
        bundled?.providers.first { $0.id == id }
    }
}

struct ProviderPreset: Decodable, Identifiable {
    let id: String
    let name: String
    let icon: String?
    let aliases: [String]?
    let endpoints: [PresetEndpoint]

    func endpoint(_ id: String?) -> PresetEndpoint? {
        if let id, !id.isEmpty { return endpoints.first { $0.id == id } }
        return endpoints.first
    }

    func resource(_ id: String?) throws -> Object {
        guard let endpoint = endpoint(id) else { throw Failure("服务端点不存在") }
        let address = try CustomEndpoint(endpoint.baseURL)
        let path = endpoint.fixedPath ?? address.path
        var result: Object = [
            "version":2,"provider":self.id,"providerName":name,"endpoint":endpoint.id,
            "origin":address.origin,"path":path,"docs":endpoint.documentation,
            "protocol":endpoint.wireProtocol,"hasModels":endpoint.models ?? false,
            "authKind":endpoint.auth.kind,"header":endpoint.auth.name ?? "",
            "prefix":endpoint.auth.prefix ?? "","wireHeaders":endpoint.headers ?? [:],
        ]
        if let icon { result["icon"] = icon }
        if let tokenField = endpoint.tokenField { result["tokenField"] = tokenField }
        if endpoint.wireProtocol == "json-read" { result["operation"] = "read" }
        return result
    }
}

struct ResourceIconChoice: Identifiable {
    let id: String
    let name: String
    var icon: String? = nil
    var symbol = "link"

    static var brands: [Self] {
        (ProviderCatalog.bundled?.providers ?? []).compactMap { provider in
            guard let icon = provider.icon else { return nil }
            return Self(id:"brand." + provider.id,name:provider.name,icon:icon)
        }
    }

    static let symbols: [Self] = [
        .init(id:"text",name:"文本",symbol:"bubble.left"),
        .init(id:"image",name:"图像",symbol:"photo"),
        .init(id:"video",name:"视频",symbol:"video"),
        .init(id:"speech",name:"语音",symbol:"waveform"),
        .init(id:"music",name:"音乐",symbol:"music.note"),
        .init(id:"three-d",name:"3D",symbol:"cube"),
        .init(id:"search",name:"搜索",symbol:"magnifyingglass"),
        .init(id:"terminal",name:"命令行",symbol:"terminal"),
    ]

    static func choice(_ id: String?) -> Self? {
        symbols.first { $0.id == id } ?? brands.first { $0.id == id }
    }
}

struct PresetEndpoint: Decodable, Identifiable {
    struct Source: Decodable {
        let entry: String
    }
    struct Authentication: Decodable {
        let kind: String
        let name: String?
        let prefix: String?
    }
    let id: String
    let label: String
    let wireProtocol: String
    let baseURL: String
    let documentation: String
    let auth: Authentication
    let headers: [String:String]?
    let models: Bool?
    let fixedPath: String?
    let tokenField: String?
    let provenance: [Source]?
    enum CodingKeys: String, CodingKey {
        case id, label, baseURL, documentation, auth, headers, models, fixedPath, tokenField, provenance
        case wireProtocol = "protocol"
    }
}

enum ModelWire: String {
    case chat = "openai-chat"
    case responses = "openai-responses"
    case anthropic
    case gemini

    static func forResource(_ resource: Object) -> Self? {
        if resource["provider"] as? String == modelProvider || resource["discoverModels"] as? Bool == true { return .chat }
        return (resource["protocol"] as? String).flatMap(Self.init(rawValue:))
    }

    func pathBase(_ resource: Object) -> String {
        if resource["provider"] as? String == modelProvider || resource["discoverModels"] as? Bool == true {
            return String(modelPath(resource,"").dropLast())
        }
        let path = resource["path"] as? String ?? "/"
        return path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    var chatPath: String {
        switch self {
        case .chat: return "/chat/completions"
        case .responses: return "/responses"
        case .anthropic: return "/messages"
        case .gemini: return "/models/{model}:generateContent"
        }
    }

    func models(_ response: Object) throws -> [String] {
        let field = self == .gemini ? "models" : "data"
        guard let rows = response[field] as? [Object] else { throw Failure("上游未返回此协议的模型列表") }
        let id = self == .gemini ? "name" : "id"
        return rows.compactMap { $0[id] as? String }
    }

    func chatRequest(_ resource: Object, _ input: Object, limit: Int = modelOutputLimit) throws -> (path: String, body: Object) {
        let requested = try field(input,"model")
        let prompt = try field(input,"prompt")
        let messages = [["role":"user","content":prompt]]
        let path = pathBase(resource) + chatPath
        switch self {
        case .chat:
            let maxField = resource["tokenField"] as? String ?? "max_tokens"
            return (path,["model":requested,"messages":messages,maxField:limit,"stream":false])
        case .responses:
            return (path,["model":requested,"input":prompt,"max_output_tokens":limit,"stream":false])
        case .anthropic:
            return (path,["model":requested,"messages":messages,"max_tokens":limit,"stream":false])
        case .gemini:
            let model = requested.hasPrefix("models/") ? String(requested.dropFirst("models/".count)) : requested
            try require(matches(model,#"[A-Za-z0-9][A-Za-z0-9_.-]{0,127}"#),"Gemini 模型标识无效")
            return (path.replacingOccurrences(of:"{model}",with:model),
                    ["contents":[["role":"user","parts":[["text":prompt]]]],"generationConfig":["maxOutputTokens":limit]])
        }
    }

    func chatText(_ response: Object) throws -> String {
        let text: String?
        switch self {
        case .chat:
            text = ((response["choices"] as? [Object])?.first?["message"] as? Object)?["content"] as? String
        case .responses:
            text = response["output_text"] as? String ?? (response["output"] as? [Object] ?? [])
                .filter { $0["type"] as? String == "message" }
                .flatMap { $0["content"] as? [Object] ?? [] }
                .filter { $0["type"] as? String == "output_text" }
                .compactMap { $0["text"] as? String }.joined()
        case .anthropic:
            text = (response["content"] as? [Object] ?? [])
                .filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        case .gemini:
            let content = (response["candidates"] as? [Object])?.first?["content"] as? Object
            text = (content?["parts"] as? [Object] ?? []).filter { $0["thought"] as? Bool != true }
                .compactMap { $0["text"] as? String }.joined()
        }
        guard let text, !text.isEmpty else { throw Failure("上游未返回文本回复") }
        return text
    }
}
