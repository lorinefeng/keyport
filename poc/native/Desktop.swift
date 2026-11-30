import SwiftUI
import AppKit
import ServiceManagement
import UniformTypeIdentifiers

private let lightBrand = NSImage(contentsOf:assets.appendingPathComponent("BrandLight.png"))
private let darkBrand = NSImage(contentsOf:assets.appendingPathComponent("BrandDark.png"))

private func readOpenAPI(_ url: URL,address: String) throws -> ImportedOperationList {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let file = try FileHandle(forReadingFrom:url)
    defer { try? file.close() }
    return try ImportedOperationList(file.read(upToCount:1_048_577) ?? Data(),address:address)
}

private struct OpenAPIPreview: View {
    let value: ImportedOperationList
    var body: some View {
        VStack(alignment:.leading,spacing:5) {
            Text("可导入 \(value.operations.count) 项操作").font(.callout.weight(.medium))
            ForEach(value.operations.indices,id:\.self) { index in
                let operation = value.operations[index]
                Text((operation["method"] as? String ?? "") + " " + (operation["path"] as? String ?? ""))
                    .font(.system(.caption,design:.monospaced))
            }
            if !value.skipped.isEmpty {
                DisclosureGroup("查看跳过的 \(value.skipped.count) 项") {
                    ForEach(value.skipped.indices,id:\.self) { index in
                        Text(value.skipped[index]).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

private func operationTitle(_ name: String) -> String {
    let titles = ["models":"读取模型列表","chat":"文本对话","chatStream":"流式文本对话",
                  "getVideo":"查询视频任务","renderQR":"生成二维码"]
    return titles[name] ?? name
}

private struct ActionIcon: View {
    let name: String
    let fallback: String
    init(_ name: String,fallback: String) { self.name = name; self.fallback = fallback }
    var body: some View {
        Group {
            if let icon = NSImage(contentsOf:assets.appendingPathComponent("Actions/" + name + ".svg")) {
                Image(nsImage:icon).renderingMode(.template).resizable().scaledToFit()
            } else {
                Image(systemName:fallback)
            }
        }.frame(width:14,height:14).accessibilityHidden(true)
    }
}

final class Model: ObservableObject {
    struct AgentStatus {
        let detected: Bool
        let skill: String
        let mcp: String
        var installed: Bool { ["synced","outdated"].contains(skill) }
        var canRemove: Bool { installed || ["configured","disabled"].contains(mcp) }
        var skillLabel: String {
            switch skill {
            case "synced": return "Skill 已同步"
            case "outdated": return "Skill 有更新"
            case "conflict": return "Skill 存在同名冲突或用户改动"
            default: return "Skill 未同步"
            }
        }
        var mcpLabel: String {
            switch mcp {
            case "configured": return "MCP 已配置"
            case "disabled": return "MCP 已在客户端停用"
            case "conflict": return "MCP 存在用户的同名配置"
            case "unavailable": return "无法读取 MCP 配置"
            default: return "MCP 未配置"
            }
        }
    }
    @Published var catalog = [Object]()
    @Published var pending = [Object]()
    @Published var grants = [Object]()
    @Published var audit = [Object]()
    @Published private(set) var gatewayRegistration: GatewayRegistration?
    @Published private(set) var online = false
    @Published private(set) var configuringGateway = false
    @Published private(set) var restoringKeychain = false
    @Published var note = ""
    @Published var agents = [String:AgentStatus]()
    @Published var agentNotes = [String:String]()
    @Published var syncing = Set<String>()
    private var fetching = false
    var status: String {
        if online { return "网关已连接" }
        if configuringGateway { return "正在设置后台服务" }
        return gatewayRegistration?.summary ?? "正在连接"
    }
    func refresh() {
        guard !fetching, !restoringKeychain else { return }
        fetching = true
        DispatchQueue.global().async {
            let result = Result { try rpc(["action":"overview"],admin:true) }
            let unavailable: GatewayRegistration?
            switch result {
            case .success: unavailable = nil
            case .failure(let error): unavailable = (error as? Failure)?.registration ?? .unknown
            }
            DispatchQueue.main.async {
                self.fetching = false
                guard !self.restoringKeychain else { return }
                self.gatewayRegistration = unavailable
                self.online = unavailable == nil
                guard case .success(let value) = result else { return }
                self.catalog = (value["catalog"] as? Object)?["resources"] as? [Object] ?? []
                self.pending = value["pending"] as? [Object] ?? []
                self.grants = value["grants"] as? [Object] ?? []
                self.audit = value["audit"] as? [Object] ?? []
            }
        }
    }
    func send(_ message: Object, done: @escaping (Bool) -> Void = { _ in }) {
        request(message) { result in
            switch result {
            case .success(let answer):
                self.note = answer["message"] as? String ?? (message["action"] as? String == "recover" ? "已查询原任务" : "已保存")
                done(true)
                self.refresh()
            case .failure(let error):
                self.note = failure(error)["error"] as? String ?? "操作失败"
                done(false)
            }
        }
    }
    func request(_ message: Object, done: @escaping (Result<Object,Error>) -> Void) {
        DispatchQueue.global().async {
            let result = Result { try rpc(message,admin:true) }
            DispatchQueue.main.async { done(result) }
        }
    }
    func restoreCredentialAccess(_ uri: String, done: @escaping (Bool) -> Void = { _ in }) {
        guard !restoringKeychain else { return }
        restoringKeychain = true
        note = "正在恢复钥匙串访问。请查看 macOS 的钥匙串提示。"
        send(["action":"restoreCredentialAccess","uri":uri]) { ok in
            self.restoringKeychain = false
            self.refresh()
            done(ok)
        }
    }
    func register(repair: Bool = false) {
        guard !configuringGateway, !online else { return }
        configuringGateway = true
        DispatchQueue.global().async {
            let result = Result { () -> String? in
                let service = GatewayRegistration.service
                switch GatewayRegistration.current {
                case .notRegistered, .notDiscovered: break
                case .registered where repair:
                    if (try? rpc(["action":"overview"],admin:true)) != nil { return nil }
                    let current = GatewayRegistration(service.status)
                    guard current == .registered else { throw current.connectionFailure }
                    try service.unregister()
                case .registered: return nil
                case let status: throw status.connectionFailure
                }
                try service.register()
                return "已请求启用后台服务"
            }
            DispatchQueue.main.async {
                self.configuringGateway = false
                switch result {
                case .success(let note): self.note = note ?? ""
                case .failure(let error):
                    self.note = (error as? Failure)?.message ?? "后台服务设置失败，请检查系统登录项。"
                }
                self.refresh()
            }
        }
    }
    func integration(_ verb: String,_ agent: String,_ mcp: Bool) {
        guard syncing.insert(agent).inserted else { return }
        if verb != "detect" { agentNotes[agent] = nil }
        DispatchQueue.global().async {
            let p = Process(), output = Pipe()
            p.executableURL = macDir.appendingPathComponent("keyport-node")
            p.arguments = [assets.appendingPathComponent("AgentSupport/sync.mjs").path,verb,agent] + (mcp ? ["--mcp"] : [])
            p.standardOutput = output; p.standardError = output
            do {
                try p.run()
                let value = output.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                DispatchQueue.main.async {
                    self.syncing.remove(agent)
                    guard p.terminationStatus == 0, let data = try? decode(value) else {
                        self.agentNotes[agent] = p.terminationStatus == 0 ? "无法读取同步结果" : "同步失败，请核对客户端配置后重试"
                        return
                    }
                    if verb == "detect" {
                        self.agents[agent] = AgentStatus(detected:data["detected"] as? Bool == true,
                                                         skill:data["skill"] as? String ?? "missing",mcp:data["mcp"] as? String ?? "missing")
                    } else {
                        if verb == "remove" {
                            self.agentNotes[agent] = data["mcp"] as? String == "conflict" ? "已卸载 KeyPort 接入，保留用户的同名 MCP 配置" : "已卸载 KeyPort 接入"
                        } else {
                            switch data["mcp"] as? String {
                            case "conflict": self.agentNotes[agent] = "Skill 已同步，保留现有同名 MCP 配置。请在新会话中使用。"
                            case "unavailable": self.agentNotes[agent] = "Skill 已同步，客户端的 MCP 配置暂时无法读取。"
                            case "disabled": self.agentNotes[agent] = "Skill 已同步。MCP 仍在客户端停用。"
                            default: self.agentNotes[agent] = "已同步 KeyPort 接入。请在新会话中使用。"
                            }
                        }
                        self.integration("detect",agent,false)
                    }
                }
            } catch { DispatchQueue.main.async {
                self.syncing.remove(agent)
                self.agentNotes[agent] = "客户端同步程序启动失败"
            } }
        }
    }
}
private struct DirectAccessEditor: View {
    let model: Model
    let uri: String
    let name: String
    let operations: [String]
    let currentExpiry: Int?
    let finish: () -> Void
    @State private var selected: Set<String>
    @State private var duration: Int
    @State private var limit: String
    @State private var saving = false
    @State private var problem = ""

    init(model: Model, uri: String, resource: Object, finish: @escaping () -> Void) {
        self.model = model
        self.uri = uri
        self.finish = finish
        name = resource["displayName"] as? String ?? String(uri.dropFirst("keyport://api/".count))
        let available = (resource["operations"] as? [Object] ?? [])
            .compactMap { $0["name"] as? String }.filter { $0 != "createVideo" }
        operations = available
        let settings = resource["localAccessSettings"] as? Object
        let expiry = settings?["expiresAt"] as? Int
        let unexpired = expiry.flatMap { $0 > now() ? $0 : nil }
        currentExpiry = unexpired
        _selected = State(initialValue:Set(settings?["operations"] as? [String] ?? available).intersection(available))
        _duration = State(initialValue:unexpired != nil ? -1 : (expiry != nil ? 86400 : 0))
        _limit = State(initialValue:(settings?["dailyLimit"] as? Int).map(String.init) ?? "")
    }

    private var dailyLimit: Int? { Int(trimmed(limit)) }
    private var canSave: Bool {
        !saving && !selected.isEmpty && (trimmed(limit).isEmpty || dailyLimit.map { (1...120).contains($0) } == true)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("直接授权").font(.title2.weight(.semibold))
            Text(name).font(.subheadline).foregroundStyle(.secondary)
            Form {
                Section("允许的操作") {
                    ForEach(operations,id:\.self) { operation in
                        Toggle(operationTitle(operation),isOn:Binding(
                            get:{ selected.contains(operation) },
                            set:{ if $0 { selected.insert(operation) } else { selected.remove(operation) } }))
                    }
                }
                Section {
                    Picker("有效期",selection:$duration) {
                        if let currentExpiry {
                            let date = Date(timeIntervalSince1970:TimeInterval(currentExpiry))
                            Text("保留至 " + date.formatted(date:.abbreviated,time:.shortened)).tag(-1)
                        }
                        Text("直到撤销").tag(0)
                        Text("1 小时").tag(3600)
                        Text("24 小时").tag(86400)
                        Text("7 天").tag(604800)
                        Text("30 天").tag(2592000)
                    }
                    TextField("每日总次数",text:$limit,prompt:Text("默认额度"))
                        .help("每日总次数与各操作的默认上限同时生效。")
                } footer: {
                    Text("权限适用于同一登录用户的本机程序。次数按 UTC 日累计。")
                }
            }.formStyle(.grouped).disabled(saving)
            if !problem.isEmpty { Label(problem,systemImage:"exclamationmark.circle").foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("取消",role:.cancel,action:finish).keyboardShortcut(.cancelAction).disabled(saving)
                Button(saving ? "正在保存…" : "保存授权") { save() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!canSave)
            }
        }.padding(22)
    }

    private func save() {
        var options: Object = ["operations":operations.filter { selected.contains($0) }]
        options["dailyLimit"] = dailyLimit
        if duration == -1 { options["expiresAt"] = currentExpiry }
        else if duration > 0 { options["expiresAt"] = now() + duration }
        saving = true
        problem = ""
        model.send(["action":"access","uri":uri,"enabled":true,"options":options]) { ok in
            saving = false
            if ok { finish() }
            else { problem = model.note; model.note = "" }
        }
    }
}

private struct DiscoveredModels: View {
    let models: [String]
    @State private var filter = ""
    var body: some View {
        let visible = filter.isEmpty ? models : models.filter { $0.localizedCaseInsensitiveContains(filter) }
        VStack(alignment:.leading,spacing:8) {
            if models.count > 8 {
                TextField("搜索模型",text:$filter).textFieldStyle(.roundedBorder)
            }
            if visible.isEmpty {
                Text(models.isEmpty ? "服务未返回模型" : "没有匹配的模型")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            LazyVStack(alignment:.leading,spacing:0) {
                ForEach(Array(visible.enumerated()),id:\.offset) { index, id in
                    if index > 0 { Divider() }
                    Text(id).font(.system(.callout,design:.monospaced)).textSelection(.enabled)
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .padding(.horizontal,10).padding(.vertical,7)
                }
            }
            .background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:6))
        }
    }
}

private struct ResourceInspector: View {
    @ObservedObject var model: Model
    let uri: String
    let resource: Object
    let accent: Color
    let close: (Bool) -> Void
    let share: () -> Void
    @State private var name: String
    @State private var baseURL: String
    @State private var token = ""
    @State private var models: [String]?
    @State private var testing = false
    @State private var saving = false
    @State private var problem = ""
    @State private var connectionEpoch = 0
    @State private var probeID = UUID()
    @State private var editingAccess = false
    @State private var authorizeReplacement = false
    @State private var importingOpenAPI = false
    @State private var importedOpenAPI: ImportedOperationList?
    @FocusState private var credentialFocused: Bool

    init(model: Model,uri: String,resource: Object,accent: Color,
         close: @escaping (Bool) -> Void,share: @escaping () -> Void) {
        self.model = model
        self.uri = uri
        self.resource = resource
        self.accent = accent
        self.close = close
        self.share = share
        _name = State(initialValue:resource["displayName"] as? String ?? "")
        _baseURL = State(initialValue:resource["connectionURL"] as? String ?? "")
    }
    private var saved: Object { model.catalog.first { $0["uri"] as? String == uri } ?? resource }
    private var addressChanged: Bool { trimmed(baseURL) != (resource["connectionURL"] as? String ?? "") }
    private var hasCredential: Bool { resource["hasCredential"] as? Bool == true }
    private var acceptsOptionalKey: Bool { usesCustomURL(resource["provider"] as? String ?? "") }
    private var replacesAuthority: Bool { addressChanged || (!hasCredential && !trimmed(token).isEmpty) }
    private var editableAddress: Bool { resource["allowsAddressEdit"] as? Bool == true }
    private var supportsModels: Bool {
        (resource["operations"] as? [Object])?.contains { $0["name"] as? String == "models" } == true
    }
    private var hasChanges: Bool {
        addressChanged || !trimmed(token).isEmpty || trimmed(name) != (resource["displayName"] as? String ?? "") ||
            importedOpenAPI?.operations.isEmpty == false
    }
    private var validConnection: Bool {
        (!editableAddress || !trimmed(baseURL).isEmpty) && (!addressChanged || !hasCredential || !trimmed(token).isEmpty)
    }
    private var slug: String { String(uri.dropFirst("keyport://api/".count)) }
    var body: some View {
        if editingAccess {
            DirectAccessEditor(model:model,uri:uri,resource:saved) { editingAccess = false }.tint(accent)
        } else {
            editorBody
        }
    }
    private var editorBody: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(alignment:.top) {
                VStack(alignment:.leading,spacing:4) {
                    Text("编辑资源").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Text(uri).font(.system(.caption,design:.monospaced)).foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer()
                Button { close(false) } label: { ActionIcon("x",fallback:"xmark") }
                    .help("取消编辑").accessibilityLabel("关闭编辑栏").disabled(saving)
            }.padding(22)
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:22) {
                    VStack(alignment:.leading,spacing:11) {
                        Text("连接").font(.headline)
                        entry("显示名称") { TextField("显示名称",text:$name,prompt:Text(slug)).labelsHidden() }
                        entry("Base URL") {
                            TextField("Base URL",text:$baseURL).labelsHidden().disabled(!editableAddress)
                        }
                        if hasCredential || acceptsOptionalKey {
                            entry("API Token") {
                                SecureField(addressChanged && hasCredential ? "填入新地址的 Token" :
                                                hasCredential ? "留空保留已保存的 Token" : "填入 API Key（可选）",text:$token)
                                    .accessibilityLabel("API Token")
                                    .focused($credentialFocused)
                            }
                        }
                        if replacesAuthority || importedOpenAPI?.operations.isEmpty == false {
                            if (importedOpenAPI?.operations ?? (saved["operations"] as? [Object] ?? [])).isEmpty == false {
                                Toggle("保存并授权此 Mac 当前账户",isOn:$authorizeReplacement)
                                Text((importedOpenAPI?.operations ?? (saved["operations"] as? [Object] ?? [])).compactMap { ($0["name"] as? String).map(operationTitle) }.joined(separator:"、"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.textFieldStyle(.roundedBorder).disabled(saving)
                    if resource["provider"] as? String == "custom" {
                        Button("导入 OpenAPI") { importingOpenAPI = true }.disabled(!validConnection)
                        if let importedOpenAPI { OpenAPIPreview(value:importedOpenAPI) }
                    }
                    if supportsModels {
                        Divider()
                        VStack(alignment:.leading,spacing:9) {
                            HStack {
                                Text("模型列表").font(.headline)
                                if let models { Text("\(models.count) 个").font(.caption).foregroundStyle(.secondary) }
                                Spacer()
                                if testing { ProgressView().controlSize(.small).accessibilityLabel("正在获取模型") }
                                Button("获取模型列表",action:fetchModels)
                                    .disabled(testing || saving || !validConnection || !model.online)
                            }
                            if let models { DiscoveredModels(models:models) }
                        }
                    }
                    Divider()
                    maintenance
                }.padding(22)
            }
            Divider()
            VStack(alignment:.leading,spacing:8) {
                if !problem.isEmpty {
                    Label(problem,systemImage:"exclamationmark.circle")
                        .font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Spacer()
                    Button("取消") { close(false) }.keyboardShortcut(.cancelAction).disabled(saving)
                    Button(saving ? "正在保存…" : "保存",action:save)
                        .buttonStyle(.borderedProminent).tint(accent)
                        .disabled(saving || testing || !validConnection || !hasChanges || !model.online)
                }
            }.padding(.horizontal,22).padding(.vertical,14)
        }
        .fileImporter(isPresented:$importingOpenAPI,allowedContentTypes:[.json]) { choice in
            do { importedOpenAPI = try readOpenAPI(choice.get(),address:baseURL); connectionChanged() }
            catch { problem = failure(error)["error"] as? String ?? "无法读取 OpenAPI" }
        }
        .onChange(of:baseURL) { _ in importedOpenAPI = nil; connectionChanged() }
        .onChange(of:token) { _ in connectionChanged() }
        .task(id:connectionEpoch) {
            guard supportsModels,validConnection,model.online else { return }
            if connectionEpoch != 0 { try? await Task.sleep(nanoseconds:750_000_000) }
            if !Task.isCancelled { fetchModels() }
        }
    }
    private var maintenance: some View {
        let authorized = saved["access"] as? String == "localAgents"
        let needsRecovery = saved["accessNeedsRecovery"] as? Bool == true
        return VStack(alignment:.leading,spacing:10) {
            Text("授权").font(.headline)
            HStack {
                Label(needsRecovery ? "待恢复钥匙串" : authorized ? "本机 Agent 已授权" : "按请求批准",
                      systemImage:needsRecovery ? "key" : "lock.shield")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer()
                if authorized || needsRecovery {
                    Button("撤销授权") {
                        model.send(["action":"access","uri":uri,"enabled":false])
                    }
                }
                Button("设置授权范围") { editingAccess = true }.disabled(needsRecovery || hasChanges)
            }
            HStack {
                if needsRecovery {
                    Button("恢复钥匙串访问") {
                        model.restoreCredentialAccess(uri) { ok in
                            if ok {
                                problem = ""
                                if supportsModels && validConnection { fetchModels() }
                            } else {
                                problem = model.note
                            }
                        }
                    }.disabled(model.restoringKeychain)
                }
                if hasCredential && resource["provider"] as? String != "vidu" {
                    Button("复用凭证",action:share).disabled(hasChanges)
                }
                if let docs = resource["docs"] as? String, let url = URL(string:docs), url.scheme == "https" {
                    Link("接口文档",destination:url)
                }
            }
            if model.restoringKeychain { Text(model.note).font(.caption).foregroundStyle(.secondary) }
        }.disabled(saving)
    }
    private func entry<V: View>(_ label: String,@ViewBuilder content: () -> V) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(label).font(.callout).foregroundStyle(.secondary)
            content()
        }
    }
    private func connectionChanged() {
        probeID = UUID()
        testing = false
        models = nil
        problem = ""
        connectionEpoch += 1
    }
    private func connectionMessage(_ action: String) -> Object {
        var message: Object = ["action":action,"uri":uri,"secret":token]
        if editableAddress { message["origin"] = baseURL }
        if let importedOpenAPI, !importedOpenAPI.operations.isEmpty { message["operations"] = importedOpenAPI.operations }
        message["configurationRevision"] = resource["configurationRevision"]
        return message
    }
    private func fetchModels() {
        guard !testing, !saving, validConnection else { return }
        let id = UUID()
        probeID = id
        testing = true
        problem = ""
        model.request(connectionMessage("testConnection")) { result in
            guard probeID == id else { return }
            testing = false
            switch result {
            case .success(let answer): models = answer["models"] as? [String]
            case .failure(let error):
                problem = failure(error)["error"] as? String ?? "无法读取模型列表"
                if (error as? Failure)?.code == "upstream_auth" { credentialFocused = true }
            }
        }
    }
    private func save() {
        var message = connectionMessage("editResource")
        message["provider"] = resource["provider"]
        message["slug"] = slug
        message["displayName"] = name
        if replacesAuthority || importedOpenAPI?.operations.isEmpty == false { message["localAccess"] = authorizeReplacement }
        saving = true
        problem = ""
        model.send(message) { ok in
            saving = false
            if ok { close(true) }
            else { problem = model.note }
        }
    }
}

@MainActor struct Content: View {
    @ObservedObject var model: Model
    @ObservedObject private var settings = DesktopSettings.shared
    @ObservedObject private var updates = KeyPortUpdates.shared
    @AppStorage("keyportPage") private var tab = "资源"
    @AppStorage("keyportSelectedResource") private var selectedResource = ""
    @State var provider = "custom"
    @State var slug = ""
    @State private var displayName = ""
    @State var secret = ""
    @State var sharesCredentialFrom = ""
    @State var origin = ""
    @State var path = ""
    @State var customOperations = ""
    @State private var openAPIPreview: ImportedOperationList?
    @State private var importingOpenAPI = false
    @State var docs = ""
    @State var header = "Authorization"
    @State var authMode = "bearer"
    @State var advanced = false
    @State var saving = false
    @State var testing = false
    @State var localAccess = false
    @State var region = "global"
    @State var endpointID = ""
    @State var quote = false
    @State private var importQuote = false
    @State var includeMCP = true
    let timer = Timer.publish(every:3,on:.main,in:.common).autoconnect()
    @Environment(\.colorScheme) private var appearance
    @State private var query = ""
    @State private var catalogQuery = ""
    @State private var creatingResource = false
    @State private var choosingProvider = true
    @State private var testEpoch = UUID()
    @State private var rowTest = [String:String]()
    @State private var resourceEditorVisible = false
    @State private var undoRemoval: (uri:String, until:Date)?
    @State private var scrollToResource = ""
    @State private var resourceAccess = "全部"
    @State private var copiedURI = ""
    @State private var retiringURI = ""
    @State private var retireVisible = false
    @State private var resourceEditor: CatalogEntry?
    @State private var actionMenuURI = ""
    @State private var usageURI = ""
    @State private var usageTitle = ""
    @State private var resourceUsage: Result<Object,Error>?
    @State private var testFeedback: (text: String, success: Bool)?
    @State private var testModels: [String]?
    @FocusState private var connectionFocus: ConnectionField?
    private enum ConnectionField { case address, key }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let libraryPages = [("资源","square.stack")]
    private let managementPages = [("Agent 接入","terminal"), ("授权","lock.shield"), ("调用记录","list.bullet.rectangle"), ("设置","gearshape")]
    var accent: Color { appearance == .dark ? Color(red:0.35,green:0.75,blue:0.65) : Color(red:0.06,green:0.38,blue:0.31) }
    var lineColor: Color { .primary.opacity(appearance == .dark ? 0.12 : 0.09) }
    var panelColor: Color { Color(nsColor:.controlBackgroundColor) }

    var body: some View {
        HStack(spacing:0) {
            sidebar
            Rectangle().fill(lineColor).frame(width:1)
            VStack(spacing:0) {
                pageHeader
                Rectangle().fill(lineColor).frame(height:1)
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment:.leading,spacing:16) {
                            if !model.note.isEmpty { feedback(model.note,success:nil) }
                            switch tab {
                            case "资源": resources
                            case "授权": approvals
                            case "调用记录": history
                            case "设置":
                                ReleaseSettingsView(preferences:settings,updates:updates,accent:accent)
                            default: integrations
                            }
                        }.frame(maxWidth:820,alignment:.leading)
                         .padding(.horizontal,28).padding(.vertical,22)
                         .frame(maxWidth:.infinity,alignment:.leading)
                    }
                    .onChange(of:model.catalog.compactMap { $0["uri"] as? String }) { uris in
                        guard !scrollToResource.isEmpty, uris.contains(scrollToResource) else { return }
                        scroll.scrollTo(scrollToResource,anchor:.center)
                        scrollToResource = ""
                    }
                }
            }
            .background(Color(nsColor:.windowBackgroundColor))
            .disabled(panelOpen)
            .overlay {
                GeometryReader { geometry in
                    if let item = resourceEditor {
                        ResourceInspector(model:model,uri:item.uri,resource:item.value,accent:accent) { saved in
                            setResourceEditor(nil)
                            if saved { resourceEditor = nil }
                        } share: {
                            setResourceEditor(nil)
                            shareCredential(item.value,uri:item.uri)
                        }
                        .id(item.uri)
                        .frame(width:min(geometry.size.width,500))
                        .frame(maxHeight:.infinity)
                        .background(Color(nsColor:.windowBackgroundColor))
                        .overlay(alignment:.leading) { Rectangle().fill(lineColor).frame(width:1) }
                        .shadow(color:.black.opacity(0.18),radius:22,x:-8)
                        .frame(maxWidth:.infinity,alignment:.trailing)
                        .offset(x:resourceEditorVisible || reduceMotion ? 0 : min(geometry.size.width,500))
                        .opacity(resourceEditorVisible ? 1 : 0)
                        .allowsHitTesting(resourceEditorVisible)
                        .accessibilityHidden(!resourceEditorVisible)
                        .accessibilityElement(children:.contain)
                        .accessibilityLabel("编辑资源")
                    }
                    if creatingResource {
                        createPanel
                            .frame(width:min(geometry.size.width,560))
                            .background(Color(nsColor:.windowBackgroundColor))
                            .overlay(alignment:.leading) { Rectangle().fill(lineColor).frame(width:1) }
                            .shadow(color:.black.opacity(0.18),radius:22,x:-8)
                            .frame(maxWidth:.infinity,alignment:.trailing)
                            .transition(reduceMotion ? .opacity : .move(edge:.trailing).combined(with:.opacity))
                    }
                }
            }
            .clipped()
        }
        .frame(minWidth:800,minHeight:530)
        .onReceive(timer) { _ in model.refresh() }
        .onAppear {
            if !["资源","Agent 接入","授权","调用记录","设置"].contains(tab) { tab = "资源" }
            model.refresh()
            for agent in ["codex","claude"] { model.integration("detect",agent,false) }
        }
        .confirmationDialog("删除资源",isPresented:$retireVisible,titleVisibility:.visible) {
            Button("删除",role:.destructive,action:removeResource)
            Button("取消",role:.cancel) {}
        } message: {
            Text("删除后，引用此资源的 Agent 将无法继续调用。")
        }
        .onOpenURL { url in
            guard url.scheme == "keyport", url.host == "api",
                  let slug = url.path.split(separator:"/").first, "keyport://api/" + slug == url.absoluteString,
                  matches(String(slug),#"[a-z][a-z0-9-]{0,47}"#) else { return }
            tab = "资源"
            selectedResource = url.absoluteString
            query = url.absoluteString
            resourceAccess = "全部"
            model.refresh()
        }
        .onExitCommand {
            if creatingResource && !saving { showCreate(false) }
            else if resourceEditorVisible { setResourceEditor(nil) }
        }
        .onChange(of:updateCanInstall) { updates.setEditingFinished($0) }
    }
    private var panelOpen: Bool { resourceEditorVisible || creatingResource }

    var sidebar: some View {
        VStack(alignment:.leading,spacing:18) {
            Group {
                if let brand = appearance == .dark ? darkBrand : lightBrand {
                    Image(nsImage:brand).resizable().scaledToFit().frame(width:146,height:48,alignment:.leading)
                        .accessibilityLabel("KeyPort")
                } else {
                    Text("KeyPort").font(.system(size:18,weight:.semibold))
                }
            }.padding(.leading,6)
                .padding(.top,28)
            navigation(libraryPages).disabled(panelOpen)
            Spacer()
            Rectangle().fill(lineColor).frame(height:1)
            navigation(managementPages).disabled(panelOpen)
            VStack(alignment:.leading,spacing:8) {
                Rectangle().fill(lineColor).frame(height:1)
                HStack(alignment:.center,spacing:8) {
                    VStack(alignment:.leading,spacing:5) {
                        HStack(spacing:7) {
                            Circle().fill(model.online ? accent : .secondary).frame(width:6,height:6).accessibilityHidden(true)
                            Text(model.status).font(.caption).foregroundStyle(.secondary)
                        }
                        Text("KeyPort v" + ReleaseInfo.version).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer(minLength:0)
                    if let version = updates.availableVersion {
                        Button(action:updates.install) {
                            Image(systemName:"arrow.down.to.line").font(.system(size:12,weight:.semibold))
                                .frame(width:26,height:26)
                                .background(accent,in:Circle()).foregroundStyle(appearance == .dark ? .black : .white)
                        }.buttonStyle(.plain).disabled(updates.checking || updates.installing)
                            .help("下载并安装 " + version).accessibilityLabel("下载并安装更新")
                    }
                }
                if !model.online && !model.configuringGateway { gatewayActions }
                if updates.installing {
                    Text(updates.message).font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.horizontal,6)
        }.padding(15).frame(width:192).background(panelColor)
    }
    private var updateCanInstall: Bool { !panelOpen && !saving && !testing }

    @ViewBuilder private var gatewayActions: some View {
        switch model.gatewayRegistration {
        case .notRegistered, .notDiscovered:
            Button("启用后台服务") { model.register() }.controlSize(.small)
        case .requiresApproval:
            Button("打开登录项设置") { SMAppService.openSystemSettingsLoginItems() }.controlSize(.small)
        case .registered:
            HStack(spacing:6) {
                Button("重新连接") { model.refresh() }
                Button("修复") { model.register(repair:true) }.accessibilityLabel("重新注册后台服务")
            }.controlSize(.small)
        case .notFound, .unknown:
            Button("重新检查") { model.refresh() }.controlSize(.small)
        case nil: EmptyView()
        }
    }

    func navigation(_ items: [(String,String)]) -> some View {
        VStack(alignment:.leading,spacing:3) {
            ForEach(items,id:\.0) { name, symbol in
                Button { navigate(name) } label: {
                    Label(name,systemImage:symbol)
                        .font(.system(size:13,weight:tab == name ? .semibold : .regular))
                        .foregroundStyle(tab == name ? accent : Color.primary)
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .padding(.horizontal,10).padding(.vertical,9)
                        .background(tab == name ? accent.opacity(0.11) : .clear,in:RoundedRectangle(cornerRadius:7))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }

    var pageHeader: some View {
        HStack(alignment:.center,spacing:14) {
            Text(tab == "资源" ? "API 资源" : (!usageURI.isEmpty && tab == "调用记录" ? "调用用量" : tab))
                .font(.system(size:25,weight:.semibold))
                .accessibilityAddTraits(.isHeader)
            Spacer()
            if tab == "资源" {
                Button { showCreate(true) } label: {
                    HStack(spacing:6) { ActionIcon("plus",fallback:"plus"); Text("新建资源") }
                }.buttonStyle(.borderedProminent).tint(accent).accessibilityLabel("新建 API 资源")
            }
        }.padding(.horizontal,28).padding(.vertical,18)
    }

    var resources: some View {
        let filter = trimmed(query)
        let visible = model.catalog.filter { item in
            let access = item["access"] as? String == "localAgents"
            let matchesAccess = resourceAccess == "全部" || (resourceAccess == "已授权" ? access : !access)
            let matchedOperation = (item["operations"] as? [Object] ?? []).contains {
                ($0["name"] as? String ?? "").localizedCaseInsensitiveContains(filter)
            }
            return matchesAccess && (filter.isEmpty || matchedOperation || ["uri","origin","provider","providerName","displayName"].contains {
                (item[$0] as? String ?? "").localizedCaseInsensitiveContains(filter)
            })
        }
        return VStack(alignment:.leading,spacing:12) {
            if let undoRemoval, undoRemoval.until > Date() {
                HStack {
                    Label("已删除资源",systemImage:"checkmark.circle")
                    Spacer()
                    Button("撤销") {
                        model.send(["action":"restoreRetiredResource","uri":undoRemoval.uri]) { ok in
                            if ok { self.undoRemoval = nil; selectedResource = undoRemoval.uri }
                        }
                    }.buttonStyle(ResourceActionStyle(accent:accent))
                }.font(.callout)
            }
            HStack {
                Picker("授权筛选",selection:$resourceAccess) {
                    ForEach(["全部","已授权","待批准"],id:\.self) { Text($0).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                searchField("搜索资源、地址或操作",text:$query).frame(maxWidth:235)
            }
            if visible.isEmpty {
                emptyState(filter.isEmpty ? "暂无资源" : "没有匹配的资源",
                           filter.isEmpty ? "添加一个服务后，即可复制它的资源链接。" : "试试资源标识或服务域名。")
            } else {
                VStack(spacing:0) {
                    ForEach(visible.compactMap { item in (item["uri"] as? String).map { CatalogEntry(uri:$0,value:item) } }) { row in
                        if row.id != visible.first?["uri"] as? String { Rectangle().fill(lineColor).frame(height:1) }
                        resourceRow(row.id,row.value).id(row.id)
                    }
                }.background(panelColor,in:RoundedRectangle(cornerRadius:12))
                 .overlay(RoundedRectangle(cornerRadius:12).strokeBorder(lineColor))
            }
        }
    }

    func searchField(_ title: String,text: Binding<String>) -> some View {
        HStack(spacing:8) {
            ActionIcon("search",fallback:"magnifyingglass").foregroundStyle(.secondary)
            TextField(title,text:text).textFieldStyle(.plain)
            if !text.wrappedValue.isEmpty {
                Button { text.wrappedValue = "" } label: { ActionIcon("x",fallback:"xmark") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("清空搜索")
            }
        }.padding(.horizontal,10).padding(.vertical,8)
         .background(panelColor,in:RoundedRectangle(cornerRadius:7))
         .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(lineColor))
    }

    var providerLibrary: some View {
        let filter = trimmed(catalogQuery)
        let entries = ProviderCatalog.bundled?.providers ?? []
        let pastedEndpoint = try? CustomEndpoint(filter)
        let visible = entries.filter { preset in
            let aliases = (preset.aliases ?? []) + preset.endpoints.flatMap { ($0.provenance ?? []).map(\.entry) }
            return filter.isEmpty || ([preset.name,preset.id] + preset.endpoints.map(\.baseURL) + aliases)
                .contains { $0.localizedCaseInsensitiveContains(filter) } ||
                preset.endpoints.contains { target in
                    guard let pastedEndpoint, let endpoint = try? CustomEndpoint(target.baseURL) else { return false }
                    return endpoint.origin == pastedEndpoint.origin
                }
        }
        return VStack(alignment:.leading,spacing:15) {
            searchField("搜索品牌或 API 域名",text:$catalogQuery)
            providerChoice("自定义 API",icon:nil,id:"custom")
            if visible.isEmpty { Text("暂无匹配服务商").foregroundStyle(.secondary).font(.callout) }
            LazyVGrid(columns:[GridItem(.adaptive(minimum:160),spacing:8)],spacing:8) {
                ForEach(visible) { preset in
                    providerChoice(preset.name,icon:preset.icon,id:preset.id)
                }
            }
        }
    }

    private func providerChoice(_ name: String,icon: String?,id: String) -> some View {
        Button {
            selectProvider(id)
            if let pasted = try? CustomEndpoint(catalogQuery) {
                if id == "custom" {
                    origin = trimmed(catalogQuery)
                } else if let matches = ProviderCatalog.provider(id)?.endpoints.filter({ target in
                    guard let endpoint = try? CustomEndpoint(target.baseURL) else { return false }
                    return endpoint.origin == pasted.origin && (endpoint.path == "/" || pasted.path == endpoint.path || pasted.path.hasPrefix(endpoint.path + "/"))
                }), matches.count == 1 {
                    endpointID = matches[0].id
                }
            }
            choosingProvider = false
        } label: {
            HStack(spacing:9) {
                providerIcon(icon,fallback:"link")
                Text(name).font(.callout.weight(.medium)).lineLimit(2).minimumScaleFactor(0.90)
                Spacer(minLength:0)
                Image(systemName:"chevron.right").font(.caption2)
                    .foregroundStyle(.secondary).accessibilityHidden(true)
            }.padding(.vertical,3).frame(maxWidth:.infinity,alignment:.leading)
        }.buttonStyle(ResourceActionStyle(accent:accent))
    }

    private var createPanel: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:10) {
                if !choosingProvider {
                    Button {
                        choosingProvider = true
                        clearTest()
                    } label: { Image(systemName:"chevron.left") }
                        .buttonStyle(ResourceActionStyle(accent:accent,outline:false))
                        .accessibilityLabel("选择服务商")
                }
                Text("新建资源").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { showCreate(false) } label: { ActionIcon("x",fallback:"xmark") }
                    .buttonStyle(ResourceActionStyle(accent:accent,outline:false))
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("关闭新建资源").disabled(saving)
            }.padding(.horizontal,22).padding(.vertical,17)
            Divider()
            ScrollView {
                Group {
                    if choosingProvider { providerLibrary }
                    else { form }
                }.padding(22).frame(maxWidth:.infinity,alignment:.leading)
            }
            if !choosingProvider {
                Divider()
                HStack(spacing:9) {
                    Button("取消") { showCreate(false) }.disabled(saving)
                    Spacer(minLength:4)
                    if offersTest {
                        Button(testing ? "测试中…" : "测试连接",action:testResource)
                            .disabled(!canSave || testing)
                    }
                    Button(saving ? "正在保存…" : (localAccess ? "保存并授权" : "保存资源"),action:saveResource)
                        .buttonStyle(.borderedProminent).tint(accent).disabled(!canSave)
                }.padding(.horizontal,22).padding(.vertical,14)
            }
        }
    }

    private func showCreate(_ show: Bool) {
        guard !saving else { return }
        if show { tab = "资源"; setResourceEditor(nil) }
        else { clearTest() }
        withAnimation(reduceMotion ? nil : .easeInOut(duration:0.22)) { creatingResource = show }
    }

    func providerIcon(_ icon: String?,fallback: String) -> some View {
        Group {
            if let icon, matches(icon,#"[a-z][a-z0-9-]*\.svg"#),
               let image = NSImage(contentsOf:assets.appendingPathComponent("ProviderIcons").appendingPathComponent(String(icon.dropLast(4)) + ".png")) {
                Image(nsImage:image).resizable().scaledToFit().frame(width:22,height:22)
            } else {
                Image(systemName:fallback).font(.system(size:15,weight:.medium)).foregroundStyle(accent)
            }
        }.frame(width:34,height:34).background(.white,in:RoundedRectangle(cornerRadius:8))
         .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(lineColor)).accessibilityHidden(true)
    }

    struct CatalogEntry: Identifiable {
        let uri: String
        let value: Object
        var id: String { uri }
    }

    func resourceRow(_ uri: String, _ resource: Object) -> some View {
        let provider = resource["provider"] as? String ?? ""
        let access = resource["access"] as? String == "localAgents"
        let needsRecovery = resource["accessNeedsRecovery"] as? Bool == true
        let address = (resource["origin"] as? String ?? "") + (resource["basePath"] as? String ?? "")
        let name = resource["displayName"] as? String ?? String(uri.dropFirst("keyport://api/".count))
        return HStack(alignment:.center,spacing:12) {
            providerIcon((resource["icon"] as? String) ?? ProviderCatalog.provider(provider)?.icon,
                         fallback:provider == modelProvider ? "bubble.left" : (provider == "vidu" ? "video" : "link"))
            VStack(alignment:.leading,spacing:4) {
                Text(name).font(.headline).lineLimit(1)
                Text(uri).font(.system(size:11,design:.monospaced)).foregroundStyle(.secondary).lineLimit(1).textSelection(.enabled)
                Text(address).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if let result = rowTest[uri] {
                    Text(result).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength:8)
            Label(uri == demoURI ? "演示资源" : (needsRecovery ? "待恢复钥匙串" : (access ? "已授权" : "按请求批准")),
                  systemImage:needsRecovery ? "key" : (access ? "checkmark.shield" : "lock"))
                .font(.caption).foregroundStyle(access ? accent : .secondary).lineLimit(1)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(uri,forType:.string)
                copiedURI = uri
            } label: {
                ViewThatFits(in:.horizontal) {
                    HStack(spacing:5) {
                        copyIcon(uri)
                        Text(copiedURI == uri ? "已复制" : "复制引用").font(.caption.weight(.medium))
                    }
                    copyIcon(uri)
                }
            }.buttonStyle(ResourceActionStyle(accent:accent,selected:copiedURI == uri))
                .help(copiedURI == uri ? "已复制" : "复制资源引用").accessibilityLabel("复制资源引用")
            if uri != demoURI {
                Button { setResourceEditor(CatalogEntry(uri:uri,value:resource)) } label: {
                    ActionIcon("pencil",fallback:"pencil")
                }.buttonStyle(ResourceActionStyle(accent:accent,outline:false)).help("编辑资源").accessibilityLabel("编辑 " + name)
                Button { actionMenuURI = uri } label: {
                    ActionIcon("ellipsis",fallback:"ellipsis.circle")
                }.buttonStyle(ResourceActionStyle(accent:accent,outline:false)).help("更多操作").accessibilityLabel("资源选项 " + name)
                    .popover(isPresented:Binding(get:{ actionMenuURI == uri },set:{ if !$0 { actionMenuURI = "" } }),
                             arrowEdge:.bottom) {
                        resourceActions(uri,name:name)
                    }
            }
        }.padding(.horizontal,14).padding(.vertical,13)
            .background(selectedResource == uri ? accent.opacity(0.08) : .clear)
    }

    private func copyIcon(_ uri: String) -> some View {
        ActionIcon(copiedURI == uri ? "check" : "copy",fallback:copiedURI == uri ? "checkmark" : "doc.on.doc")
    }

    func setResourceEditor(_ item: CatalogEntry?) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration:0.22)) {
            if let item {
                selectedResource = item.uri
                if resourceEditor?.uri == item.uri {
                    resourceEditorVisible.toggle()
                } else {
                    resourceEditor = item
                    resourceEditorVisible = true
                }
            } else { resourceEditorVisible = false }
        }
    }
    private func removeResource() {
        let uri = retiringURI
        model.request(["action":"retire","uri":uri,"undoable":true]) { result in
            switch result {
            case .success(let answer):
                if let deadline = answer["undoUntil"] as? Int {
                    undoRemoval = (uri,Date(timeIntervalSince1970:Double(deadline)))
                }
                if resourceEditor?.uri == uri { resourceEditor = nil }
                model.refresh()
            case .failure(let error):
                model.note = failure(error)["error"] as? String ?? "删除失败"
            }
        }
    }
    func resourceActions(_ uri: String,name: String) -> some View {
        VStack(alignment:.leading,spacing:1) {
            quickAction("测试连接",symbol:"bolt.horizontal.circle") {
                rowTest[uri] = "正在测试连接…"
                model.request(["action":"testConnection","uri":uri]) { result in
                    switch result {
                    case .success(let answer): rowTest[uri] = answer["message"] as? String ?? "连接成功"
                    case .failure(let error): rowTest[uri] = failure(error)["error"] as? String ?? "连接失败"
                    }
                }
            }
            quickAction("查询用量",symbol:"chart.bar") { showUsage(uri,name:name) }
            Divider().padding(.vertical,3)
            quickAction("删除",symbol:"trash",color:.red) { retiringURI = uri; retireVisible = true }
        }.padding(6).frame(width:164)
    }
    func quickAction(_ label: String, symbol: String, color: Color = .primary, action: @escaping () -> Void) -> some View {
        Button {
            actionMenuURI = ""
            action()
        } label: {
            Label(label,systemImage:symbol)
                .foregroundStyle(color)
                .frame(maxWidth:.infinity,alignment:.leading)
                .padding(.horizontal,8).padding(.vertical,6)
                .contentShape(Rectangle())
        }.buttonStyle(ResourceActionStyle(accent:accent,outline:false))
    }
    func showUsage(_ uri: String,name: String) {
        navigate("调用记录")
        usageURI = uri
        usageTitle = name
        resourceUsage = nil
        model.request(["action":"resourceUsage","uri":uri]) { result in
            if usageURI == uri { resourceUsage = result }
        }
    }
    func shareCredential(_ resource: Object, uri: String) {
        showCreate(true)
        choosingProvider = false
        selectProvider(resource["provider"] as? String ?? "custom")
        secret = ""
        slug = ""
        sharesCredentialFrom = uri
        localAccess = false
        endpointID = resource["endpoint"] as? String ?? ""
        origin = (resource["origin"] as? String ?? "") + (resource["basePath"] as? String ?? "")
        path = ""
        docs = resource["docs"] as? String ?? ""
        customOperations = ""
        let configuration = resource["endpointConfiguration"] as? Object ?? [:]
        header = configuration["name"] as? String ?? "Authorization"
        authMode = configuration["authKind"] as? String == "query" ? "query" :
            (configuration["prefix"] as? String == "Bearer " ? "bearer" : "header")
    }

    var form: some View {
        VStack(alignment:.leading,spacing:15) {
            panel {
                VStack(alignment:.leading,spacing:16) {
                    if let preset = ProviderCatalog.provider(provider) {
                        HStack(spacing:9) {
                            providerIcon(preset.icon,fallback:"link")
                            Text(preset.name).font(.headline)
                        }
                    }
                    if usesCustomURL(provider) {
                        customFields.disabled(saving || testing)
                    } else {
                        if let preset = ProviderCatalog.provider(provider) {
                            if preset.endpoints.count > 1 {
                                formField("服务区域") {
                                    HStack(spacing:8) {
                                        ForEach(preset.endpoints) { target in
                                            Button(target.label) { endpointID = target.id; secret = "" }
                                                .buttonStyle(ResourceActionStyle(accent:accent,selected:endpointID == target.id))
                                                .accessibilityAddTraits(endpointID == target.id ? .isSelected : [])
                                        }
                                    }.accessibilityElement(children:.contain).disabled(saving)
                                }
                            }
                            if let endpoint = selectedEndpoint {
                                HStack(spacing:9) {
                                    Text(endpoint.baseURL).font(.system(size:12,design:.monospaced))
                                        .foregroundStyle(.secondary).textSelection(.enabled).lineLimit(1)
                                    Spacer(minLength:0)
                                    if let url = URL(string:endpoint.documentation) {
                                        Link(destination:url) { ActionIcon("book-open",fallback:"book") }
                                            .help("打开 API 文档").accessibilityLabel("打开 API 文档")
                                    }
                                }
                            }
                        }
                        if selectedEndpoint?.auth.kind != "none" && provider != "quickchart" {
                            credentialField
                        }
                        if provider != "quickchart" {
                            DisclosureGroup("高级设置",isExpanded:$advanced) {
                                TextField("资源标识",text:$slug).padding(.top,8)
                            }.font(.subheadline)
                        }
                    }
                }
            }
            panel {
                VStack(alignment:.leading,spacing:5) {
                    Toggle("允许此 Mac 当前账户的 Agent 直接调用",isOn:$localAccess)
                        .font(.system(size:13,weight:.semibold))
                    Text(importScope).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    if provider == "vidu" && localAccess {
                        Toggle("已核价，允许提交一次不超过 1 美元的视频",isOn:$importQuote)
                    }
                }
            }
            if let testFeedback { feedback(testFeedback.text,success:testFeedback.success) }
            if let testModels {
                VStack(alignment:.leading,spacing:8) {
                    Text("模型列表 · \(testModels.count) 个").font(.headline)
                    DiscoveredModels(models:testModels)
                }
            }
        }.frame(maxWidth:540,alignment:.leading)
        .fileImporter(isPresented:$importingOpenAPI,allowedContentTypes:[.json]) { choice in
            do {
                openAPIPreview = try readOpenAPI(choice.get(),address:origin)
                customOperations = ""
                clearTest()
            } catch { testFeedback = (failure(error)["error"] as? String ?? "无法读取 OpenAPI",false) }
        }
        .onChange(of:origin) { _ in openAPIPreview = nil; clearTest() }
        .onChange(of:secret) { _ in clearTest() }
        .onChange(of:endpointID) { _ in clearTest() }
        .onChange(of:authMode) { _ in clearTest() }
        .onChange(of:header) { _ in clearTest() }
        .onChange(of:path) { _ in openAPIPreview = nil; clearTest() }
        .onChange(of:customOperations) { _ in clearTest() }
    }
    func clearTest() {
        testEpoch = UUID()
        testing = false
        testFeedback = nil
        testModels = nil
    }

    func saveResource() {
        guard let message = formMessage("add") else { return }
        saving = true
        clearTest()
        model.request(message) { result in
            saving = false
            switch result {
            case .success(let answer):
                secret = ""
                sharesCredentialFrom = ""
                customOperations = ""
                openAPIPreview = nil
                origin = ""
                localAccess = false
                importQuote = false
                displayName = ""
                let uri = answer["uri"] as? String ?? ""
                selectedResource = uri
                scrollToResource = uri
                query = ""
                resourceAccess = "全部"
                choosingProvider = true
                showCreate(false)
                model.refresh()
            case .failure(let error):
                testFeedback = (failure(error)["error"] as? String ?? "保存失败",false)
            }
        }
    }

    func testResource() {
        guard let message = formMessage("testConnection") else { return }
        let id = UUID()
        testEpoch = id
        testing = true
        testFeedback = nil
        model.request(message) { result in
            guard testEpoch == id else { return }
            testing = false
            switch result {
            case .success(let answer):
                testFeedback = (answer["message"] as? String ?? "连接成功",answer["verified"] as? Bool != false)
                testModels = answer["models"] as? [String]
            case .failure(let error):
                testFeedback = (failure(error)["error"] as? String ?? "连接失败",false)
                testModels = nil
                if (error as? Failure)?.code == "upstream_auth" { connectionFocus = .key }
                if (error as? Failure)?.code == "upstream_transport" && usesCustomURL(provider) { connectionFocus = .address }
            }
        }
    }

    func formField<V: View>(_ title: String,@ViewBuilder field: () -> V) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(title).font(.system(size:12,weight:.semibold)).accessibilityHidden(true)
            field().controlSize(.large).accessibilityLabel(title)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    func panel<V: View>(@ViewBuilder content: () -> V) -> some View {
        content().frame(maxWidth:.infinity,alignment:.leading).padding(15)
            .background(panelColor,in:RoundedRectangle(cornerRadius:11))
            .overlay(RoundedRectangle(cornerRadius:11).strokeBorder(lineColor))
    }

    func emptyState(_ heading: String,_ detail: String) -> some View {
        panel {
            VStack(alignment:.leading,spacing:5) {
                Text(heading).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    func feedback(_ message: String,success: Bool?) -> some View {
        let style: Color = success.map { $0 ? accent : Color(nsColor:.systemOrange) } ?? .secondary
        return Label(message,systemImage:success.map { $0 ? "checkmark.circle.fill" : "exclamationmark.circle" } ?? "info.circle")
            .font(.subheadline).foregroundStyle(style).textSelection(.enabled)
            .padding(10).frame(maxWidth:.infinity,alignment:.leading)
            .background(style.opacity(0.09),in:RoundedRectangle(cornerRadius:8))
    }

    var approvals: some View {
        VStack(alignment:.leading,spacing:12) {
            if model.pending.isEmpty && model.grants.isEmpty { emptyState("暂无待批请求","按请求授权的调用会出现在这里。") }
            ForEach(model.pending.indices,id:\.self) { index in
                let request = model.pending[index], id = request["id"] as? String ?? ""
                panel {
                    VStack(alignment:.leading,spacing:9) {
                        Text("等待批准").font(.caption).foregroundStyle(.secondary)
                        grantInfo(request)
                        if request["operation"] as? String == "createVideo" {
                            Toggle("本次生成预计不超过 1 美元",isOn:$quote)
                            Text("Vidu Q1 · 5 秒 · 1080p · 唯一一次提交").font(.caption).foregroundStyle(.secondary)
                        }
                        HStack {
                            Button("批准此请求") { model.send(["action":"approve","id":id,"quoteConfirmed":quote]); quote = false }
                                .buttonStyle(.borderedProminent).tint(accent)
                            Button("拒绝") { model.send(["action":"reject","id":id]) }
                        }
                    }
                }
            }
            ForEach(model.grants.indices,id:\.self) { index in
                let grant = model.grants[index], id = grant["id"] as? String ?? ""
                panel {
                    VStack(alignment:.leading,spacing:9) {
                        Text("固定版本授权").font(.caption).foregroundStyle(.secondary)
                        grantInfo(grant)
                        if let outcome = grant["outcome"] as? Object { videoOutcome(outcome) }
                        HStack {
                            if grant["operation"] as? String == "createVideo" {
                                Button("仅查询原任务") { model.send(["action":"recover","id":id]) }
                            } else {
                                Button("执行此版本") { model.send(["action":"run","id":id]) }
                            }
                            Button("撤销授权") { model.send(["action":"revoke","id":id]) }
                        }
                    }
                }
            }
        }
    }

    var history: some View {
        let usage = try? resourceUsage?.get()
        let records = usageURI.isEmpty ? model.audit : usage?["audit"] as? [Object] ?? []
        return VStack(alignment:.leading,spacing:8) {
            if !usageURI.isEmpty {
                HStack {
                    Text(usageTitle).font(.headline)
                    Spacer()
                    Button("全部调用记录") { navigate("调用记录") }
                }
                if case .failure(let error)? = resourceUsage { feedback(failure(error)["error"] as? String ?? "无法读取用量",success:false) }
                if resourceUsage == nil { ProgressView().controlSize(.small) }
                if let summaries = usage?["summary"] as? [Object], !summaries.isEmpty {
                    panel {
                        VStack(alignment:.leading,spacing:6) {
                            ForEach(summaries.indices,id:\.self) { index in
                                let total = summaries[index]
                                HStack {
                                    Text(operationTitle(total["operation"] as? String ?? ""))
                                    Text(total["status"] as? String ?? "").foregroundStyle(.secondary)
                                    Spacer()
                                    Text("\(total["count"] as? Int ?? 0) 次").monospacedDigit()
                                }.font(.callout)
                            }
                        }
                    }
                }
            }
            if records.isEmpty && (usageURI.isEmpty || usage != nil) {
                emptyState("暂无调用记录","资源被实际调用后，结果会显示在这里。")
            }
            ForEach(records.indices,id:\.self) { index in
                let entry = records[index]
                panel {
                    VStack(alignment:.leading,spacing:5) {
                        HStack {
                            Text(operationTitle(entry["operation"] as? String ?? "调用")).font(.headline)
                            Spacer()
                            Text(callStatus(entry)).font(.caption).foregroundStyle(.secondary)
                            if let time = entry["at"] as? Double {
                                Text(Date(timeIntervalSince1970:time),format:.dateTime.month().day().hour().minute())
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Text(entry["uri"] as? String ?? "").font(.system(size:11,design:.monospaced)).foregroundStyle(.secondary)
                        if let reason = entry["reason"] as? String { Text(reason).font(.caption) }
                        HStack(spacing:10) {
                            if let credits = entry["credits"] as? Int { Text("\(credits) 积分").font(.caption) }
                            if let task = entry["task"] as? String { Text("任务 " + task).font(.caption.monospaced()) }
                            Spacer()
                            if let file = entry["file"] as? String {
                                Button("打开产物") { NSWorkspace.shared.open(URL(fileURLWithPath:file)) }
                            }
                            if let id = originalGrant(for:entry) {
                                Button("查询原任务") {
                                    model.send(["action":"recover","id":id]) { ok in
                                        if ok, !usageURI.isEmpty { showUsage(usageURI,name:usageTitle) }
                                    }
                                }
                            }
                            Button("复制诊断") { copyDiagnostics(entry) }
                        }
                    }
                }
            }
        }
    }

    private func callStatus(_ entry: Object) -> String {
        switch entry["taskState"] as? String {
        case "submitted": return "已提交"
        case "created","queueing","processing": return "处理中"
        case "success": return "已完成"
        case "failed": return "失败"
        default: return entry["status"] as? String ?? ""
        }
    }

    private func originalGrant(for entry: Object) -> String? {
        guard ["createVideo","getVideo"].contains(entry["operation"] as? String ?? ""),
              entry["taskState"] as? String != "success" else { return nil }
        let uri = entry["uri"] as? String
        return model.grants.first { $0["operation"] as? String == "createVideo" && $0["uri"] as? String == uri }?["id"] as? String
    }

    private func copyDiagnostics(_ entry: Object) {
        let exported = entry.filter { ["operation","status","taskState","code","at","task"].contains($0.key) }
        guard let content = try? bytes(exported) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(String(decoding:content,as:UTF8.self),forType:.string)
    }

    var integrations: some View {
        VStack(alignment:.leading,spacing:12) {
            if model.agents.values.contains(where:{ $0.detected }) {
                Toggle("同时同步 MCP 配置",isOn:$includeMCP).font(.subheadline)
            }
            if model.agents.count == 2 && !model.agents.values.contains(where:{ $0.detected || $0.canRemove }) {
                emptyState("未检测到 Codex 或 Claude Code","安装客户端后重新检测。")
                Button("重新检测") { for agent in ["codex","claude"] { model.integration("detect",agent,false) } }
            }
            ForEach([("codex","Codex"),("claude","Claude Code")],id:\.0) { agent, name in
                let status = model.agents[agent]
                let busy = model.syncing.contains(agent)
                if status?.detected == true || status?.canRemove == true || busy || model.agentNotes[agent] != nil {
                panel {
                    HStack {
                        VStack(alignment:.leading,spacing:4) {
                            Text(name).font(.headline)
                            if busy {
                                Text("正在检查或同步…").font(.caption).foregroundStyle(.secondary)
                            } else if let status {
                                if !status.detected { Text("未检测到客户端").font(.caption).foregroundStyle(.secondary) }
                                Text(status.skillLabel).font(.caption).foregroundStyle(.secondary)
                                Text(status.mcpLabel).font(.caption).foregroundStyle(.secondary)
                            }
                            if let note = model.agentNotes[agent] {
                                Text(note).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if status?.skill == "conflict" || status?.mcp == "conflict" || status?.mcp == "disabled" {
                            Button("查看配置") { revealAgentConfig(agent) }.disabled(busy)
                        } else if status?.skill != "synced" || (includeMCP && status?.mcp != "configured") {
                            Button(status?.skill == "outdated" ? "更新" : status?.installed == true ? "修复配置" : "同步") {
                            let mcpAvailable = !["conflict","unavailable"].contains(status?.mcp ?? "")
                            model.integration("install",agent,includeMCP && mcpAvailable)
                            }.disabled(busy || status?.detected != true)
                        }
                        if status?.canRemove == true {
                            Button("卸载") { model.integration("remove",agent,true) }.disabled(busy)
                        }
                    }
                }
                }
            }
        }.frame(maxWidth:600,alignment:.leading)
            .onAppear { for agent in ["codex","claude"] { model.integration("detect",agent,false) } }
    }
    private func revealAgentConfig(_ agent: String) {
        let environment = ProcessInfo.processInfo.environment
        let location = FileManager.default.homeDirectoryForCurrentUser
        let folder = agent == "codex" ? environment["CODEX_HOME"] ?? location.appendingPathComponent(".codex").path :
            environment["CLAUDE_CONFIG_DIR"] ?? location.appendingPathComponent(".claude").path
        let config = URL(fileURLWithPath:folder).appendingPathComponent(agent == "codex" ? "config.toml" : ".claude.json")
        let target = FileManager.default.fileExists(atPath:config.path) ? config : config.deletingLastPathComponent()
        NSWorkspace.shared.activateFileViewerSelecting([target])
    }
    func selectProvider(_ selection: String) {
        guard selection != provider else { return }
        if !usesCustomURL(provider) || !usesCustomURL(selection) { secret = "" }
        sharesCredentialFrom = ""
        provider = selection
        slug = ""
        displayName = ""
        importQuote = false
        openAPIPreview = nil
        endpointID = ProviderCatalog.provider(selection)?.endpoints.first?.id ?? ""
        clearTest()
        model.note = ""
    }
    var selectedEndpoint: PresetEndpoint? { ProviderCatalog.provider(provider)?.endpoint(endpointID) }
    var offersTest: Bool {
        usesCustomURL(provider) || provider == "vidu" || selectedEndpoint?.models == true || selectedEndpoint?.wireProtocol == "json-read"
    }
    var canSave: Bool {
        guard model.online && !saving else { return false }
        if usesCustomURL(provider) { return (try? CustomEndpoint(origin,pathSuffix:path)) != nil }
        return provider == "quickchart" || selectedEndpoint?.auth.kind == "none" || !trimmed(secret).isEmpty || !sharesCredentialFrom.isEmpty
    }
    func formMessage(_ action: String) -> Object? {
        var message: Object = ["action":action,
         "region":region,"endpoint":endpointID,"provider":provider,"slug":slug,
         "secret":secret,"origin":origin,"path":path,"header":authMode == "bearer" ? "Authorization" : header,
         "docs":docs,"bearer":authMode == "bearer","authLocation":authMode == "query" ? "query" : "header"]
        message["localAccess"] = localAccess
        message["deferConnectionTest"] = true
        message["quoteConfirmed"] = provider == "vidu" && localAccess && importQuote
        message["displayName"] = trimmed(displayName).isEmpty ?
            ProviderCatalog.provider(provider)?.name ?? (try? CustomEndpoint(origin).host) ?? "" : displayName
        if usesCustomURL(provider) {
            message["noAuthentication"] = trimmed(secret).isEmpty && sharesCredentialFrom.isEmpty
        }
        if !sharesCredentialFrom.isEmpty { message["shareCredentialFrom"] = sharesCredentialFrom }
        if provider == "custom" && !trimmed(customOperations).isEmpty {
            guard let operations = (try? JSONSerialization.jsonObject(with:Data(customOperations.utf8))) as? [Object] else {
                testFeedback = ("请粘贴有效的操作定义 JSON 数组。",false)
                return nil
            }
            message["operations"] = operations
        } else if let openAPIPreview, !openAPIPreview.operations.isEmpty {
            message["operations"] = openAPIPreview.operations
        } else if provider == "custom" {
            message["discoverModels"] = true
        }
        return message
    }
    var customFields: some View {
        VStack(alignment:.leading,spacing:12) {
            formField("API URL") {
                TextField("API URL",text:$origin,prompt:Text("https://api.example.com/v1"))
                    .textFieldStyle(.roundedBorder).accessibilityIdentifier("custom-url").focused($connectionFocus,equals:.address)
            }
            credentialField
            DisclosureGroup("高级设置",isExpanded:$advanced) {
                VStack(alignment:.leading,spacing:10) {
                    TextField("显示名称（可选）",text:$displayName,prompt:Text((try? CustomEndpoint(origin).host) ?? "按域名生成"))
                    TextField("资源标识（留空自动生成）",text:$slug)
                    if provider == "custom" {
                        TextField("附加路径（可选）",text:$path)
                        Button("导入 OpenAPI") { importingOpenAPI = true }
                            .disabled((try? CustomEndpoint(origin)) == nil || !path.isEmpty)
                        if let openAPIPreview { OpenAPIPreview(value:openAPIPreview) }
                        formField("操作定义（可选 JSON）") {
                            TextEditor(text:$customOperations).font(.system(.caption,design:.monospaced))
                                .frame(minHeight:52).accessibilityLabel("操作定义 JSON")
                        }
                    }
                    TextField("API 文档链接（可选）",text:$docs)
                    HStack(spacing:8) {
                        ForEach([("bearer","Bearer Token"),("header","自定义请求头"),("query","查询参数")],id:\.0) { mode, label in
                            Button(label) { authMode = mode }
                                .buttonStyle(ResourceActionStyle(accent:accent,selected:authMode == mode))
                                .accessibilityAddTraits(authMode == mode ? .isSelected : [])
                        }
                    }
                    if authMode != "bearer" {
                        TextField(authMode == "query" ? "参数名称" : "请求头名称",text:$header,
                                  prompt:Text(authMode == "query" ? "api_key" : "X-Api-Key"))
                    }
                }.padding(.top,8)
            }.font(.subheadline)
        }
    }
    var credentialField: some View {
        Group {
            if sharesCredentialFrom.isEmpty {
                formField(usesCustomURL(provider) ? "API Key（可选）" : "API Key") {
                    SecureField("粘贴 API Key",text:$secret).textFieldStyle(.roundedBorder)
                        .focused($connectionFocus,equals:.key)
                }
            } else {
                formField("凭证来源") {
                    HStack {
                        Text(sharesCredentialFrom).font(.system(.caption,design:.monospaced)).textSelection(.enabled)
                        Spacer()
                        Button("改用新 Token") { sharesCredentialFrom = "" }
                    }
                }
            }
        }
    }
    var importScope: String {
        guard localAccess else { return "调用时在「授权」页批准。" }
        if provider == "vidu" {
            return "允许查询视频任务。生成视频需单独核价，限一次 5 秒静音 Q1 视频。"
        }
        if provider == "custom" {
            if let openAPIPreview, !openAPIPreview.operations.isEmpty {
                return openAPIPreview.operations.compactMap { $0["name"] as? String }.joined(separator:"、") + " · 每天最多 120 次"
            }
            if !trimmed(customOperations).isEmpty,
               let definitions = (try? JSONSerialization.jsonObject(with:Data(customOperations.utf8))) as? [Object] {
                return definitions.compactMap { $0["name"] as? String }.joined(separator:"、") + " · 每天最多 120 次"
            }
            return "允许读取模型列表。识别为兼容端点后，允许文本对话和流式输出，每天最多 30 次。"
        }
        if provider == modelProvider || selectedEndpoint.map({ ModelWire(rawValue:$0.wireProtocol) != nil }) == true {
            return "允许调用文本对话，每天最多 30 次。可随时撤销。"
        }
        return "允许调用预设操作，每天最多 120 次。可随时撤销。"
    }
    func navigate(_ page: String) {
        usageURI = ""
        resourceUsage = nil
        tab = page
        model.note = ""
    }
    @ViewBuilder func videoOutcome(_ outcome: Object) -> some View {
        if let reason = outcome["reason"] as? String {
            Text(reason).font(.caption)
        } else if let video = outcome["result"] as? Object, let state = video["state"] as? String {
            if state == "success", let file = video["file"] as? String {
                Button("在 Finder 中查看视频") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:file)]) }
            } else {
                let labels = ["submitted":"已提交，将自动查询","created":"已创建，将自动查询","queueing":"排队中，将自动查询","processing":"生成中，将自动查询","failed":"上游生成失败"]
                Text(labels[state] ?? state).font(.caption)
            }
        }
    }
    @ViewBuilder func grantInfo(_ p: Object) -> some View {
        Text((p["uri"] as? String ?? "") + "   " + (p["operation"] as? String ?? "")).font(.headline)
        if let input = p["input"], let data = try? bytes(input) { Text(String(decoding:data,as:UTF8.self)).textSelection(.enabled) }
        if let source = p["source"] as? String {
            Text("有效期 24 小时 · 批准后 8 秒执行").font(.caption)
            Text((p["operation"] as? String == "getVideo") ? "已有任务每 30 秒查询一次，上限 120 次。" : (p["operation"] as? String == "inspect" || p["operation"] as? String == "models") ? "此版本最多调用 30 次。" : "此授权最多调用一次。").font(.caption)
            DisclosureGroup("审阅固定程序与版本") {
                Text(p["sha256"] as? String ?? "").font(.caption.monospaced())
                Text(source).font(.body.monospaced()).textSelection(.enabled)
            }
        }
    }
}
@MainActor final class KeyPortLifecycle: NSObject, NSApplicationDelegate {
    weak var catalogWindow: NSWindow?
    private var closeObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let icon = NSImage(contentsOf:assets.appendingPathComponent("AppIcon.icns")) {
            NSApp.applicationIconImage = icon
        }
        NSApp.appearance = DesktopSettings.shared.appearance.nativeAppearance
        DesktopSettings.shared.refreshLogin()
        KeyPortUpdates.shared.start()
    }
    func applicationDidBecomeActive(_ notification: Notification) { DesktopSettings.shared.refreshLogin() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        sender.setActivationPolicy(.regular)
        return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        KeyPortUpdates.shared.prepareGatewayAndTerminate(sender)
    }
    func trackWindow(_ window: NSWindow) {
        guard catalogWindow !== window else { return }
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        catalogWindow = window
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = true
        closeObserver = NotificationCenter.default.addObserver(forName:NSWindow.willCloseNotification,object:window,queue:.main) { _ in
            Task { @MainActor in
                if DesktopSettings.shared.closeToMenuBar { NSApp.setActivationPolicy(.accessory) }
            }
        }
    }
}

private struct CatalogWindowReader: NSViewRepresentable {
    let track: (NSWindow) -> Void
    func makeNSView(context: Context) -> Reader { Reader(track:track) }
    func updateNSView(_ view: Reader,context: Context) {}
    final class Reader: NSView {
        let track: (NSWindow) -> Void
        init(track: @escaping (NSWindow) -> Void) { self.track = track; super.init(frame:.zero) }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { track(window) }
        }
    }
}

@main struct KeyPortApp: App {
    @NSApplicationDelegateAdaptor(KeyPortLifecycle.self) private var lifecycle
    @StateObject var model = Model()
    @ObservedObject private var settings = DesktopSettings.shared
    private var menuLogo: Image {
        guard let image = NSImage(contentsOf:assets.appendingPathComponent("AppIcon.icns")) else { return Image(systemName:"key") }
        image.size = NSSize(width:19,height:19)
        return Image(nsImage:image)
    }
    var body: some Scene {
        Window("KeyPort",id:"catalog") {
            Content(model:model)
                .ignoresSafeArea(.container,edges:.top)
                .preferredColorScheme(settings.appearance.colorScheme)
                .background(CatalogWindowReader(track:lifecycle.trackWindow))
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width:990,height:625)
        MenuBarExtra { Tray(model:model) } label: { menuLogo.accessibilityLabel("KeyPort") }
    }
}
struct Tray: View {
    @ObservedObject var model: Model
    @Environment(\.openWindow) var openWindow
    var body: some View {
        Text(model.status).onAppear { model.refresh() }
        Button("打开资源面板") {
            NSApp.setActivationPolicy(.regular)
            openWindow(id:"catalog")
            NSApp.activate(ignoringOtherApps:true)
        }
        Button("退出前台") { NSApplication.shared.terminate(nil) }
    }
}
