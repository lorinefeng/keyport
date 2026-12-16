import SwiftUI
import AppKit
import CoreServices
import ServiceManagement
import os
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
    @State private var showsSkipped = false
    var body: some View {
        VStack(alignment:.leading,spacing:5) {
            Text(L("可导入 %d 项操作",value.operations.count)).font(.callout.weight(.medium)).foregroundStyle(.ink)
            ForEach(value.operations.indices,id:\.self) { index in
                let operation = value.operations[index]
                Text((operation["method"] as? String ?? "") + " " + (operation["path"] as? String ?? ""))
                    .font(.system(.caption,design:.monospaced)).foregroundStyle(.ink)
            }
            if !value.skipped.isEmpty {
                AdvancedSection(L("查看跳过的 %d 项",value.skipped.count),expanded:$showsSkipped) {
                    VStack(alignment:.leading,spacing:3) {
                        ForEach(value.skipped.indices,id:\.self) { index in
                            Text(value.skipped[index]).font(.caption).foregroundStyle(.inkSoft)
                        }
                    }
                }
            }
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
}

func operationTitle(_ name: String) -> String {
    let titles = ["models":L("读取模型列表"),"chat":L("文本对话"),"chatStream":L("流式文本对话"),
                  "getVideo":L("查询视频任务"),"renderQR":L("生成二维码")]
    return titles[name] ?? name
}

/// 图标按名字缓存：每次求值都从磁盘读 SVG 会在换页和切主题时卡住主线程。
private let actionIconCache: [String:NSImage] = {
    let folder = assets.appendingPathComponent("Actions")
    let files = (try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)) ?? []
    var cache = [String:NSImage]()
    for file in files where file.pathExtension == "svg" {
        if let image = NSImage(contentsOf:file) { cache[file.deletingPathExtension().lastPathComponent] = image }
    }
    return cache
}()

private struct ActionIcon: View {
    let name: String
    let fallback: String
    init(_ name: String,fallback: String) { self.name = name; self.fallback = fallback }
    var body: some View {
        Group {
            if let icon = actionIconCache[name] {
                Image(nsImage:icon).renderingMode(.template).resizable().scaledToFit()
            } else {
                Image(systemName:fallback)
            }
        }.frame(width:14,height:14).accessibilityHidden(true)
    }
}

/// 「高级设置」：同一个箭头旋转 90°，内容用 reveal 展开。
private struct AdvancedSection<Fields: View>: View {
    let title: String
    @Binding var expanded: Bool
    let fields: Fields
    @ReducedMotion private var reduceMotion

    init(_ title: String = L("高级设置"),expanded: Binding<Bool>,@ViewBuilder fields: () -> Fields) {
        self.title = title
        _expanded = expanded
        self.fields = fields()
    }

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Button {
                withKeyPortAnimation(KeyPortMotion.reveal,reduced:reduceMotion) { expanded.toggle() }
            } label: {
                HStack(spacing:6) {
                    DisclosureChevron(expanded:expanded,size:9).foregroundStyle(.inkSoft)
                    Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.ink)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(expanded ? L("已展开") : L("已折叠"))
            if expanded {
                fields.transition(.reveal(reduced:reduceMotion))
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
    }
}

/// 服务商图标只从磁盘读一次。列表重绘时不再逐行解码 PNG。
@MainActor private enum ProviderIconCache {
    private static var images = [String:NSImage?]()

    static func image(_ name: String) -> NSImage? {
        if let cached = images[name] { return cached }
        let image = NSImage(contentsOf:assets.appendingPathComponent("ProviderIcons").appendingPathComponent(name + ".png"))
        images[name] = .some(image)
        return image
    }
}

/// 搜索框：聚焦时细描边转为信号色，清空按钮缩放淡入。
private struct SearchField: View {
    let title: String
    @Binding var text: String
    @FocusState private var focused: Bool
    @ReducedMotion private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius:KeyPortShape.medium-1,style:.continuous)
        HStack(spacing:8) {
            ActionIcon("search",fallback:"magnifyingglass")
                .foregroundStyle(focused ? KeyPortColor.signalText : KeyPortColor.inkSoft)
            TextField(title,text:$text).textFieldStyle(.plain).focused($focused)
            if !text.isEmpty {
                Button { text = "" } label: { ActionIcon("x",fallback:"xmark") }
                    .buttonStyle(.plain).foregroundStyle(.inkSoft).accessibilityLabel(L("清空搜索"))
                    .transition(.swap(reduced:reduceMotion))
            }
        }
        .padding(.horizontal,10).padding(.vertical,7)
        .keyportWell(radius:KeyPortShape.medium-1,fill:KeyPortColor.sunken)
        .overlay(shape.strokeBorder(focused ? KeyPortColor.glint : Color.clear))
        .animation(KeyPortMotion.resolve(KeyPortMotion.hover,reduced:reduceMotion),value:focused)
        .animation(KeyPortMotion.resolve(KeyPortMotion.swap,reduced:reduceMotion),value:text.isEmpty)
        .animation(KeyPortMotion.resolve(KeyPortMotion.hover,reduced:reduceMotion),value:focused)
    }
}

@MainActor final class Model: ObservableObject {
    static let supportedAgents = [
        ("codex","Codex"), ("claude","Claude Code"), ("opencode","OpenCode"),
        ("deepseek","DeepSeek Harness"), ("workbuddy","WorkBuddy")
    ]

    struct AgentStatus {
        let detected: Bool
        let skill: String
        let mcp: String
        let target: String?
        let configPath: String?
        var installed: Bool { ["synced","outdated"].contains(skill) }
        var canRemove: Bool { installed || ["configured","disabled"].contains(mcp) }
        var skillLabel: String {
            switch skill {
            case "synced": return L("Skill 已同步")
            case "outdated": return L("Skill 有更新")
            case "conflict": return L("Skill 存在同名冲突或用户改动")
            default: return L("Skill 未同步")
            }
        }
        var mcpLabel: String? {
            switch mcp {
            case "configured": return L("MCP 已配置")
            case "disabled": return L("MCP 已在客户端停用")
            case "conflict": return L("MCP 存在用户的同名配置")
            case "unavailable": return L("无法读取 MCP 配置")
            case "manual": return nil
            default: return L("MCP 未配置")
            }
        }
    }
    func detectAgents() {
        for (id, _) in Self.supportedAgents { integration("detect",id,false) }
    }

    @Published var catalog = [Object]()
    @Published var pending = [Object]()
    @Published var grants = [Object]()
    @Published private(set) var gatewayRegistration: GatewayRegistration?
    @Published private(set) var online = false
    @Published private(set) var hasLoadedCatalog = false
    @Published private(set) var generationCalls: [Object]?
    @Published private(set) var projects = [Object]()
    @Published private(set) var projectCovers = [String:[Object]]()
    @Published private(set) var generationRefreshFailed = false
    @Published private(set) var generationRefreshRevision = 0
    @Published private(set) var generationFilter: GenerationFilter = .all
    @Published private(set) var hasArchivedGenerationCalls = false
    enum GenerationManualRefresh: String {
        case idle = "刷新"
        case refreshing = "刷新中"
        case refreshed = "已刷新"
    }
    @Published private(set) var generationManualRefresh = GenerationManualRefresh.idle
    @Published private(set) var configuringGateway = false
    @Published var note = ""
    @Published var agents = [String:AgentStatus]()
    @Published var agentNotes = [String:String]()
    @Published var syncing = Set<String>()
    private var gatewayTimer: Timer?
    private var gatewayRetry: Task<Void,Never>?
    private var fetching = false
    private var fetchingGenerationCalls = false
    private var repeatGenerationFetch = false
    private var generationHasActiveCalls = false
    private var generationSnapshots = [GenerationFilter:[Object]]()
    private var clearGenerationRefreshFeedback: Task<Void,Never>?
    private var rejectedProbes = 0
    private var failedProbes = 0
    private var registrationAttempts = 0
    private var nextRegistration = 0.0
    var connectingGateway: Bool {
        !online && gatewayRegistration != .requiresApproval && gatewayRegistration != .notFound &&
            (failedProbes < 3 || configuringGateway)
    }
    var status: String {
        if online { return L("网关已连接") }
        switch gatewayRegistration {
        case .requiresApproval: return GatewayRegistration.requiresApproval.summary
        case .notFound: return GatewayRegistration.notFound.summary
        default: return connectingGateway ? L("正在连接网关") : L("网关暂未连接")
        }
    }
    func start() {
        guard gatewayTimer == nil else { return }
        gatewayTimer = Timer.scheduledTimer(withTimeInterval:3,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        refresh()
        for (agent, _) in Self.supportedAgents { integration("refresh",agent,false,retries:2) }
    }
    func refresh() {
        guard !fetching, !configuringGateway,
              !KeyPortUpdates.shared.terminatingForUpdate else { return }
        gatewayRetry?.cancel()
        gatewayRetry = nil
        fetching = true
        let connecting = !online
        DispatchQueue.global().async {
            let result = Result {
                if connecting {
                    let registration = GatewayRegistration.current
                    switch registration {
                    case .notRegistered,.notDiscovered,.notFound,.requiresApproval:
                        throw registration.connectionFailure
                    default: break
                    }
                }
                return try rpc(["action":"overview","omitAudit":true],admin:true)
            }
            let unavailable: GatewayRegistration?
            switch result {
            case .success: unavailable = nil
            case .failure(let error):
                let registration = (error as? Failure)?.registration ?? .unknown
                if registration == .registered || registration == .unknown,
                   (try? rpc(["action":"gatewayHealth"],admin:true)["connected"] as? Bool) == true {
                    unavailable = nil
                } else { unavailable = registration }
            }
            DispatchQueue.main.async {
                self.fetching = false
                guard !KeyPortUpdates.shared.terminatingForUpdate else { return }
                self.gatewayRegistration = unavailable
                self.online = unavailable == nil
                if unavailable != nil, case .failure(let error) = result {
                    let rejected = (error as? Failure)?.transportRejected == true
                    self.failedProbes += 1
                    self.rejectedProbes = unavailable == .registered && rejected ? self.rejectedProbes + 1 : 0
                    self.recoverGateway()
                    self.scheduleGatewayRetry()
                    return
                }
                self.rejectedProbes = 0
                self.failedProbes = 0
                self.registrationAttempts = 0
                self.nextRegistration = 0
                guard case .success(let value) = result else { return }
                if !self.hasLoadedCatalog {
                    Logger(subsystem:"org.keyport.poc.desktop",category:"gateway-startup").info("Desktop received first gateway overview")
                }
                self.hasLoadedCatalog = true
                self.catalog = (value["catalog"] as? Object)?["resources"] as? [Object] ?? []
                self.pending = value["pending"] as? [Object] ?? []
                self.grants = value["grants"] as? [Object] ?? []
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
    var generationRefreshInterval: UInt64 {
        generationHasActiveCalls ? 2 : 15
    }
    func selectGenerationFilter(_ filter: GenerationFilter) {
        guard generationFilter != filter else { return }
        generationFilter = filter
        generationCalls = generationSnapshots[filter]
        generationRefreshFailed = false
        refreshGenerationCalls(afterMutation:true)
    }
    func refreshGenerationCalls(manual: Bool = false,afterMutation: Bool = false) {
        if manual {
            clearGenerationRefreshFeedback?.cancel()
            generationManualRefresh = .refreshing
        }
        guard !fetchingGenerationCalls else {
            repeatGenerationFetch = repeatGenerationFetch || afterMutation
            return
        }
        fetchingGenerationCalls = true
        let filter = generationFilter
        request(["action":"generationDashboard","filter":filter.rawValue]) { result in
            self.fetchingGenerationCalls = false
            if self.repeatGenerationFetch {
                self.repeatGenerationFetch = false
                self.refreshGenerationCalls()
                return
            }
            if case .success(let value) = result, let calls = value["calls"] as? [Object] {
                self.generationSnapshots[filter] = calls
                self.generationCalls = calls
                self.projects = value["projects"] as? [Object] ?? []
                self.projectCovers = value["projectCovers"] as? [String:[Object]] ?? [:]
                self.generationHasActiveCalls = value["hasActive"] as? Bool == true
                self.hasArchivedGenerationCalls = value["hasArchived"] as? Bool == true
                self.generationRefreshFailed = false
            } else {
                self.generationRefreshFailed = true
            }
            self.generationRefreshRevision &+= 1
            if self.generationManualRefresh == .refreshing {
                self.generationManualRefresh = self.generationRefreshFailed ? .idle : .refreshed
                if self.generationManualRefresh == .refreshed {
                    self.clearGenerationRefreshFeedback = Task { [weak self] in
                        try? await Task.sleep(nanoseconds:1_500_000_000)
                        guard !Task.isCancelled else { return }
                        self?.generationManualRefresh = .idle
                    }
                }
            }
        }
    }
    func refreshProjects() {
        request(["action":"projectPanel"]) { result in
            guard case .success(let panel) = result else { return }
            self.projects = panel["projects"] as? [Object] ?? []
        }
    }
    private func scheduleGatewayRetry() {
        guard !configuringGateway, failedProbes < 5,
              gatewayRegistration == .registered || gatewayRegistration == .notDiscovered else { return }
        let delay = UInt64(250_000_000) * UInt64(1 << max(0,failedProbes - 1))
        gatewayRetry = Task { [weak self] in
            try? await Task.sleep(nanoseconds:delay)
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }
    private func recoverGateway() {
        let registered = gatewayRegistration == .registered && failedProbes >= 2
        let rejected = rejectedProbes >= 2
        let missing = gatewayRegistration == .notRegistered || gatewayRegistration == .notDiscovered
        let uptime = ProcessInfo.processInfo.systemUptime
        guard registered || missing, uptime >= nextRegistration else { return }
        registrationAttempts = min(registrationAttempts + 1,4)
        nextRegistration = uptime + 6 * Double(1 << (registrationAttempts - 1))
        rejectedProbes = 0
        configuringGateway = true
        DispatchQueue.global().async {
            let registration = GatewayRegistration.current
            var reprobeDelay = 0.0
            do {
                let service = GatewayRegistration.service
                switch registration {
                case .notRegistered, .notDiscovered:
                    try GatewayLaunchRepair.register()
                    GatewayLaunchRepair.startRegisteredJob()
                case .registered where registered:
                    if GatewayLaunchRepair.removeStaleJob() {
                        reprobeDelay = 1
                        break
                    }
                    GatewayLaunchRepair.startRegisteredJob()
                    // 单纯超时可能是网关繁忙。只有确认启动失败或握手拒绝才撤销登记。
                    guard rejected, case .failure(let failure) = Result(catching: { try rpc(["action":"overview","omitAudit":true],admin:true) }),
                          (failure as? Failure)?.transportRejected == true,
                          GatewayRegistration(service.status) == .registered else { break }
                    try service.unregister()
                    GatewayLaunchRepair.refreshBundleRegistration()
                    reprobeDelay = 1
                default: break
                }
            } catch { /* 下次探测读取实际注册状态。 */ }
            let delay = reprobeDelay
            DispatchQueue.main.asyncAfter(deadline:.now() + delay) {
                if delay > 0 { self.nextRegistration = 0 }
                self.configuringGateway = false
                self.refresh()
            }
        }
    }
    func integration(_ verb: String,_ agent: String,_ mcp: Bool,retries: Int = 0) {
        guard syncing.insert(agent).inserted else { return }
        let readsStatus = verb == "detect" || verb == "refresh"
        if !readsStatus { agentNotes[agent] = nil }
        DispatchQueue.global().async {
            let p = Process(), output = Pipe()
            p.executableURL = macDir.appendingPathComponent("keyport-node")
            p.arguments = [assets.appendingPathComponent("AgentSupport/sync.mjs").path,verb,agent] + (mcp ? ["--mcp"] : [])
            p.standardOutput = output; p.standardError = output
            do {
                try p.run()
                let value = output.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                let synchronized = p.terminationStatus == 0 ? try? decode(value) : nil
                let verification: Result<String,Error>? = verb == "install" && synchronized != nil
                    ? Result { try verifyAgentEntryPoint(mcp:synchronized?["mcp"] as? String == "configured") }
                    : nil
                DispatchQueue.main.async {
                    self.syncing.remove(agent)
                    guard let data = synchronized else {
                        if verb == "refresh", retries > 0 {
                            self.retryIntegrationRefresh(agent,retries:retries)
                            return
                        }
                        self.agentNotes[agent] = p.terminationStatus == 0 ? "无法读取同步结果" : "同步失败，请核对客户端配置后重试"
                        if verb == "refresh" { self.integration("detect",agent,false) }
                        return
                    }
                    if readsStatus {
                        if self.agentNotes[agent] == "无法读取同步结果" { self.agentNotes[agent] = nil }
                        self.agents[agent] = AgentStatus(detected:data["detected"] as? Bool == true,
                            skill:data["skill"] as? String ?? "missing",mcp:data["mcp"] as? String ?? "missing",
                            target:data["target"] as? String,configPath:data["configPath"] as? String)
                    } else {
                        if verb == "remove" {
                            self.agentNotes[agent] = data["mcp"] as? String == "conflict" ? "已卸载 KeyPort 接入，保留用户的同名 MCP 配置" : "已卸载 KeyPort 接入"
                        } else {
                            switch data["mcp"] as? String {
                            case "conflict": self.agentNotes[agent] = "Skill 已同步，保留现有同名 MCP 配置。请在新会话中使用。"
                            case "unavailable": self.agentNotes[agent] = "Skill 已同步，客户端的 MCP 配置暂时无法读取。"
                            case "disabled": self.agentNotes[agent] = "Skill 已同步。MCP 仍在客户端停用。"
                            default:
                                switch verification {
                                case .success(let receipt):
                                    let entryPoint = data["mcp"] as? String == "configured" ? "MCP" : "CLI"
                                    self.agentNotes[agent] = "已通过 \(entryPoint) 本机试用 · 回执 \(receipt.prefix(8))"
                                case .failure(let error):
                                    self.agentNotes[agent] = failure(error)["error"] as? String ?? "本机试用失败"
                                case nil: self.agentNotes[agent] = "已同步 KeyPort 接入。请在新会话中使用。"
                                }
                            }
                        }
                        self.integration("detect",agent,false)
                    }
                }
            } catch { DispatchQueue.main.async {
                self.syncing.remove(agent)
                if verb == "refresh", retries > 0 { self.retryIntegrationRefresh(agent,retries:retries) }
                else { self.agentNotes[agent] = "客户端同步程序启动失败" }
            } }
        }
    }
    private func retryIntegrationRefresh(_ agent: String,retries: Int) {
        DispatchQueue.main.asyncAfter(deadline:.now() + .seconds(3 * (3 - retries))) {
            self.integration("refresh",agent,false,retries:retries - 1)
        }
    }
}

private func verifyAgentEntryPoint(mcp: Bool) throws -> String {
    let process = Process(), output = Pipe()
    process.executableURL = macDir.appendingPathComponent("keyport-cli")
    process.arguments = [mcp ? "mcp" : "doctor"]
    process.standardOutput = output
    process.standardError = output
    let input = Pipe()
    if mcp { process.standardInput = input }
    try process.run()
    if mcp {
        let request: Object = ["jsonrpc":"2.0","id":1,"method":"tools/call",
                               "params":["name":"keyport_doctor","arguments":Object()]]
        try input.fileHandleForWriting.write(contentsOf:bytes(request) + Data([10]))
        try input.fileHandleForWriting.close()
    }
    let response = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard let object = try? decode(response) else {
        throw Failure("客户端入口没有返回试用回执，请检查 KeyPort 接入设置。",code:"client_response_invalid")
    }
    let result = mcp ? (object["result"] as? Object)?["structuredContent"] as? Object ?? [:] : object
    if let error = result["error"] as? String {
        throw Failure(error,code:result["code"] as? String ?? "client_response_invalid")
    }
    guard let receipt = result["receipt"] as? String, UUID(uuidString:receipt) != nil else {
        throw Failure("本机试用缺少回执，请重新打开 KeyPort 后检查接入设置。",code:"client_response_invalid")
    }
    return receipt
}
private struct DirectAccessEditor: View {
    let model: Model
    let uri: String
    let name: String
    let operations: [String]
    let currentExpiry: Int?
    let finish: () -> Void
    let pendingID: String?
    let replacement: Object?
    let replacementSaved: (() -> Void)?
    @State private var selected: Set<String>
    @State private var duration: Int
    @State private var limit: String
    @State private var tokenLimitText: String
    @State private var saving = false
    @State private var problem = ""
    @State private var shakes = 0
    @ReducedMotion private var reduceMotion

    init(model: Model, uri: String, resource: Object, pendingID: String? = nil,
         requestedOperation: String? = nil, replacement: Object? = nil, replacementSaved: (() -> Void)? = nil,
         finish: @escaping () -> Void) {
        self.model = model
        self.uri = uri
        self.finish = finish
        self.pendingID = pendingID
        self.replacement = replacement
        self.replacementSaved = replacementSaved
        name = resource["displayName"] as? String ?? String(uri.dropFirst("keyport://api/".count))
        let available = (resource["operations"] as? [Object] ?? [])
            .compactMap { $0["name"] as? String }.filter { $0 != "createVideo" }
        operations = available
        let settings = resource["localAccessSettings"] as? Object ?? resource["suggestedAccessSettings"] as? Object
        let expiry = settings?["expiresAt"] as? Int
        let unexpired = expiry.flatMap { $0 > now() ? $0 : nil }
        currentExpiry = unexpired
        let defaults = replacement == nil ? (requestedOperation.map { [$0,"models"] } ?? available) : []
        let previous = settings?["operations"] as? [String] ?? defaults
        _selected = State(initialValue:Set(previous + (requestedOperation.map { [$0] } ?? [])).intersection(available))
        _duration = State(initialValue:unexpired != nil ? -1 : (expiry != nil ? 86400 : 0))
        _limit = State(initialValue:(settings?["dailyLimit"] as? Int).map(String.init) ?? "")
        _tokenLimitText = State(initialValue:(settings?["tokenLimit"] as? Int).map(String.init) ?? "")
    }

    private var dailyLimit: Int? { Int(trimmed(limit)) }
    private var tokenLimit: Int? { Int(trimmed(tokenLimitText)) }
    private var metersSelected: Bool { selected.contains("chat") || selected.contains("chatStream") }
    private var canSave: Bool {
        let validTokens = tokenLimit.map { (1...1_000_000_000).contains($0) } == true
        return !saving && !selected.isEmpty &&
            (trimmed(limit).isEmpty || dailyLimit.map { (1...dailyLimitCeiling).contains($0) } == true) &&
            (pendingID == nil || (metersSelected && validTokens)) &&
            (!metersSelected || trimmed(tokenLimitText).isEmpty || validTokens)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text(replacement != nil ? L("保存凭证和授权") : pendingID == nil ? L("设置授权范围") : L("允许，但规定用量范围"))
                .font(.keyportPanelTitle).foregroundStyle(.ink).accessibilityAddTraits(.isHeader)
            Text(name).font(.subheadline).foregroundStyle(.inkSoft)
            if replacement != nil {
                Text("旧授权当前无法读取。选好本机 Agent 可调用的操作，Key 会随本次授权一起保存。")
                    .font(.callout).foregroundStyle(.inkSoft)
            }
            Form {
                Section(L("允许的操作")) {
                    ForEach(operations,id:\.self) { operation in
                        Toggle(operationTitle(operation),isOn:Binding(
                            get:{ selected.contains(operation) },
                            set:{ if $0 { selected.insert(operation) } else { selected.remove(operation) } }))
                    }
                }
                Section {
                    Picker(L("有效期"),selection:$duration) {
                        if let currentExpiry {
                            let date = Date(timeIntervalSince1970:TimeInterval(currentExpiry))
                            Text(L("保留至 %@",date.formatted(date:.abbreviated,time:.shortened))).tag(-1)
                        }
                        Text(L("直到撤销")).tag(0)
                        Text(L("1 小时")).tag(3600)
                        Text(L("24 小时")).tag(86400)
                        Text(L("7 天")).tag(604800)
                        Text(L("30 天")).tag(2592000)
                    }
                    TextField(L("每日总次数"),text:$limit,prompt:Text(L("不限")))
                        .help("留空为不限。填写后，这个资源的所有操作合计每天最多调用这么多次。")
                } footer: {
                    Text("权限适用于同一登录用户的本机程序。次数按 UTC 日累计。")
                }
                if metersSelected {
                    Section {
                        TextField(L("累计 Token 上限"),text:$tokenLimitText,prompt:Text(pendingID == nil ? L("不限") : L("例如 10000")))
                            .monospacedDigit()
                    } footer: {
                        Text("累计此资源的输入和输出 Token，跨模型和日期。达到上限后拦截下一次请求。最后一笔可能超过阈值，未确认的用量会保留额度。")
                    }
                }
            }.formStyle(.grouped).scrollContentBackground(.hidden).disabled(saving)
            if !problem.isEmpty {
                KeyPortStatusLine(L(problem),tone:.failure).font(.callout).transition(.reveal(reduced:reduceMotion))
            }
            HStack {
                Spacer()
                Button(L("取消"),role:.cancel,action:finish).buttonStyle(.keyport).keyboardShortcut(.cancelAction).disabled(saving)
                Button(action:save) {
                    KeyPortWaitingLabel(saving ? L("正在保存…") : replacement == nil ? L("保存授权") : L("保存并授权"),waiting:saving,
                                        reserve:[L("正在保存…"),L("保存授权"),L("保存并授权")])
                }
                    .buttonStyle(.keyportPrimary).keyboardShortcut(.defaultAction).disabled(!canSave)
                    .keyportShake(shakes)
            }
        }.padding(22)
        .animation(KeyPortMotion.resolve(KeyPortMotion.reveal,reduced:reduceMotion),value:problem)
        .animation(KeyPortMotion.resolve(KeyPortMotion.reveal,reduced:reduceMotion),value:metersSelected)
    }

    private func save() {
        var options: Object = ["operations":operations.filter { selected.contains($0) }]
        options["dailyLimit"] = dailyLimit
        if metersSelected { options["tokenLimit"] = tokenLimit }
        if duration == -1 { options["expiresAt"] = currentExpiry }
        else if duration > 0 { options["expiresAt"] = now() + duration }
        var message: Object = ["action":"access","uri":uri,"enabled":true,"options":options]
        if let replacement {
            guard let revision = replacement["lockedAuthorizationRevision"] as? String else { return }
            message = replacement
            message.removeValue(forKey:"lockedAuthorizationRevision")
            message["replacementAuthorization"] = ["revision":revision,"options":options]
        }
        saving = true
        problem = ""
        model.send(message) { ok in
            saving = false
            if ok {
                if let pendingID { model.send(["action":"approve","id":pendingID]) }
                if let replacementSaved { replacementSaved() }
                else { finish() }
            }
            else { problem = model.note; model.note = ""; shakes += 1 }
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
                TextField(L("搜索模型"),text:$filter).textFieldStyle(.roundedBorder)
            }
            if visible.isEmpty {
                Text(models.isEmpty ? L("服务未返回模型") : L("没有匹配的模型"))
                    .font(.subheadline).foregroundStyle(.inkSoft)
            }
            LazyVStack(alignment:.leading,spacing:0) {
                ForEach(Array(visible.enumerated()),id:\.offset) { index, id in
                    Text(id).font(.system(.callout,design:.monospaced)).foregroundStyle(.ink).textSelection(.enabled)
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .padding(.horizontal,10).padding(.vertical,7)
                        .overlay(alignment:.top) { if index > 0 { KeyPortDivider() } }
                }
            }
            .keyportCard(radius:KeyPortShape.small+1)
        }
    }
}


/// 结构展示里用到的格式化：类型、长度和数量范围、枚举值、编码和响应格式的名称。
private enum StructureFormat {
    static func integer(_ value: Any?) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.intValue
    }
    static func decimal(_ value: Any?) -> String? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return number.stringValue
    }
    static func type(_ schema: Object) -> String {
        let type = schema["type"] as? String ?? ""
        if type == "array", let item = schema["items"] as? Object { return "array<\(item["type"] as? String ?? "")>" }
        return type
    }
    /// 字段的取值范围。数组先写元素数量，再写元素的范围。
    static func constraints(_ schema: Object) -> String? {
        var parts: [String] = []
        switch schema["type"] as? String ?? "" {
        case "string":
            let low = integer(schema["minLength"]), high = integer(schema["maxLength"])
            if let low, let high { parts.append(L("%d–%d 字符",low,high)) }
            else if let low { parts.append(L("至少 %d 字符",low)) }
            else if let high { parts.append(L("最多 %d 字符",high)) }
        case "integer","number":
            let low = decimal(schema["minimum"]), high = decimal(schema["maximum"])
            if let low, let high { parts.append(L("%@–%@",low,high)) }
            else if let low { parts.append(L("最小 %@",low)) }
            else if let high { parts.append(L("最大 %@",high)) }
        case "array":
            let low = integer(schema["minItems"]), high = integer(schema["maxItems"])
            if let low, let high { parts.append(L("%d–%d 项",low,high)) }
            else if let low { parts.append(L("至少 %d 项",low)) }
            else if let high { parts.append(L("最多 %d 项",high)) }
            if let item = schema["items"] as? Object, let inner = constraints(item) { parts.append(inner) }
        default: break
        }
        return parts.isEmpty ? nil : parts.joined(separator:" · ")
    }
    static func choices(_ values: [Any]) -> String {
        values.map { value in
            if let text = value as? String { return text }
            if let number = value as? NSNumber {
                return CFGetTypeID(number) == CFBooleanGetTypeID() ? (number.boolValue ? "true" : "false") : number.stringValue
            }
            return "\(value)"
        }.joined(separator:", ")
    }
    static func encoding(_ value: String) -> String {
        switch value {
        case "json": return "JSON"
        case "form": return L("表单")
        case "none": return L("无请求体")
        default: return value
        }
    }
    static func response(_ value: String) -> String {
        switch value {
        case "json": return "JSON"
        case "text": return L("文本")
        case "empty": return L("无内容")
        case "file": return L("文件")
        default: return value
        }
    }
}

/// 一组输入字段。嵌套对象按层缩进，最多展示 6 层。
private struct StructureFieldList: View {
    let properties: [String:Object]
    let required: Set<String>
    let depth: Int

    var body: some View {
        VStack(alignment:.leading,spacing:5) {
            ForEach(properties.keys.sorted(),id:\.self) { name in
                StructureFieldRow(name:name,schema:properties[name] ?? [:],required:required.contains(name),depth:depth)
            }
        }
    }
}

private struct StructureFieldRow: View {
    let name: String
    let schema: Object
    let required: Bool
    let depth: Int

    var body: some View {
        VStack(alignment:.leading,spacing:2) {
            HStack(alignment:.firstTextBaseline,spacing:6) {
                Text(name).font(.system(size:11,design:.monospaced)).foregroundStyle(.ink)
                Text(StructureFormat.type(schema)).font(.caption).foregroundStyle(.inkSoft)
                if required { Text(L("必填")).font(.caption2).foregroundStyle(.signalText) }
            }
            if let detail = StructureFormat.constraints(schema) {
                Text(detail).font(.caption2).foregroundStyle(.inkSoft)
            }
            if let choices = schema["enum"] as? [Any] {
                Text(StructureFormat.choices(choices)).font(.system(size:11,design:.monospaced)).foregroundStyle(.inkSoft)
                    .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
            }
            if depth < 6, schema["type"] as? String == "object", let nested = schema["properties"] as? [String:Object] {
                StructureFieldList(properties:nested,required:Set(schema["required"] as? [String] ?? []),depth:depth + 1)
                    .padding(.leading,14)
            }
        }
    }
}

/// 编辑资源页里的「接口结构」：展示渠道背后 Manifest 声明的服务信息和每项操作，
/// 同一服务商的不同渠道在能力上的差异可以直接看到。
private struct ResourceStructureView: View {
    let resource: Object
    let described: Object?
    @State private var expanded = Set<String>()
    @ReducedMotion private var reduceMotion

    private var operations: [Object] { resource["operations"] as? [Object] ?? [] }
    private var manifest: Object? { described?["manifest"] as? Object }
    private var isManifest: Bool { manifest != nil || resource["manifestVersion"] != nil }
    private var serviceName: String {
        manifest?["name"] as? String ?? resource["providerName"] as? String ?? resource["displayName"] as? String ?? ""
    }
    private var baseURL: String { resource["connectionURL"] as? String ?? resource["origin"] as? String ?? "" }
    private var docs: String { manifest?["docsURL"] as? String ?? resource["docs"] as? String ?? "" }
    private var authentication: String {
        let scope = resource["endpointConfiguration"] as? Object ?? [:]
        let kind = scope["authKind"] as? String ?? "header"
        let name = scope["name"] as? String ?? ""
        if kind == "none" || name.isEmpty { return L("无需鉴权") }
        if kind == "query" { return L("查询参数 · %@",name) }
        if (scope["prefix"] as? String ?? "") == "Bearer " { return L("Bearer 令牌 · %@",name) }
        return L("API Key 请求头 · %@",name)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack(alignment:.firstTextBaseline) {
                Text(L("接口结构")).font(.keyportSection).foregroundStyle(.ink)
                Spacer()
                Text(isManifest ? "Manifest · v\(StructureFormat.integer(resource["manifestVersion"]) ?? 1)" : L("内置预设"))
                    .font(.caption).foregroundStyle(.inkSoft)
            }
            VStack(alignment:.leading,spacing:6) {
                if !serviceName.isEmpty { row(L("服务名"),serviceName) }
                if !baseURL.isEmpty { row("Base URL",baseURL) }
                if !docs.isEmpty { row(L("文档"),docs) }
                row(L("鉴权"),authentication)
                if let revision = described?["manifestRevision"] as? String { row(L("结构版本"),String(revision.prefix(12))) }
            }
            Text(L("%d 项操作",operations.count)).font(.caption).foregroundStyle(.inkSoft)
            VStack(alignment:.leading,spacing:0) {
                ForEach(Array(operations.enumerated()),id:\.offset) { index, operation in
                    operationRow(operation)
                        .overlay(alignment:.top) { if index > 0 { KeyPortDivider() } }
                }
            }
            .keyportCard(radius:KeyPortShape.small + 1)
        }
    }

    @ViewBuilder private func row(_ label: String,_ value: String) -> some View {
        HStack(alignment:.firstTextBaseline,spacing:8) {
            Text(label).font(.caption).foregroundStyle(.inkSoft).frame(width:64,alignment:.leading)
            Text(value).font(.caption).foregroundStyle(.ink).textSelection(.enabled)
                .fixedSize(horizontal:false,vertical:true)
        }
    }

    @ViewBuilder private func operationRow(_ operation: Object) -> some View {
        let name = operation["name"] as? String ?? ""
        let isExpanded = expanded.contains(name)
        let title = operationTitle(name)
        VStack(alignment:.leading,spacing:8) {
            Button {
                withKeyPortAnimation(KeyPortMotion.reveal,reduced:reduceMotion) {
                    if isExpanded { expanded.remove(name) } else { expanded.insert(name) }
                }
            } label: {
                HStack(alignment:.firstTextBaseline,spacing:8) {
                    DisclosureChevron(expanded:isExpanded,size:9).foregroundStyle(.inkSoft)
                    Text(operation["method"] as? String ?? "")
                        .font(.system(size:11,weight:.semibold,design:.monospaced)).foregroundStyle(.signalText)
                    Text(operation["path"] as? String ?? "")
                        .font(.system(size:11,design:.monospaced)).foregroundStyle(.ink).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength:0)
                    Text(title == name ? name : title + " · " + name).font(.caption).foregroundStyle(.inkSoft)
                        .lineLimit(1).layoutPriority(1)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? L("已展开") : L("已折叠"))
            if isExpanded { details(operation).transition(.reveal(reduced:reduceMotion)) }
        }
        .padding(.horizontal,10).padding(.vertical,8)
    }

    @ViewBuilder private func details(_ operation: Object) -> some View {
        VStack(alignment:.leading,spacing:6) {
            if let encoding = operation["requestEncoding"] as? String { row(L("请求编码"),StructureFormat.encoding(encoding)) }
            if let response = operation["responseFormat"] as? String { row(L("响应格式"),StructureFormat.response(response)) }
            if let media = operation["mediaType"] as? String { row(L("媒体类型"),media) }
            if let links = operation["assetLinks"] as? Object, let pointer = links["pointer"] as? String {
                row(L("文件来源"),L("链接 %@ · %@",pointer,links["mediaType"] as? String ?? ""))
            }
            if let embedded = operation["embeddedAssets"] as? Object, let pointer = embedded["pointer"] as? String {
                row(L("文件来源"),L("内嵌 %@ · %@",pointer,embedded["mediaType"] as? String ?? ""))
            }
            if let limit = StructureFormat.integer(operation["maxResponseBytes"]) {
                row(L("大小上限"),ByteCountFormatter.string(fromByteCount:Int64(limit),countStyle:.file))
            }
            if let header = operation["idempotencyHeader"] as? String { row(L("幂等头"),header) }
            if let task = operation["task"] as? Object, let kind = task["kind"] as? String {
                if kind == "submit" {
                    row(L("任务跟踪"),L("提交任务 · 编号取自 %@ · 由 %@ 查询",task["idPointer"] as? String ?? "",
                                      task["statusOperation"] as? String ?? ""))
                } else {
                    let mapping = (task["states"] as? [String:String] ?? [:]).sorted { $0.key < $1.key }
                        .map { "\($0.key)=\($0.value)" }.joined(separator:", ")
                    row(L("任务跟踪"),L("查询任务 · 编号 %@ · 状态映射 %@",task["idInput"] as? String ?? "",mapping))
                    if let state = task["statePointer"] as? String { row(L("状态字段"),state) }
                    if let progress = task["progressPointer"] as? String { row(L("进度字段"),progress) }
                }
            }
            if let cost = operation["cost"] as? String { row(L("计费"),L(cost)) }
            input(operation)
        }
    }

    @ViewBuilder private func input(_ operation: Object) -> some View {
        let fields = operation["input"] as? [String:String] ?? [:]
        let schema = operation["inputSchema"] as? Object
        let properties = schema?["properties"] as? [String:Object] ?? [:]
        VStack(alignment:.leading,spacing:6) {
            if !fields.isEmpty {
                Text(L("输入")).font(.caption).foregroundStyle(.inkSoft)
                ForEach(fields.keys.sorted(),id:\.self) { name in
                    HStack(alignment:.firstTextBaseline,spacing:8) {
                        Text(name).font(.system(size:11,design:.monospaced)).foregroundStyle(.ink)
                            .frame(width:64,alignment:.leading)
                        Text(L(fields[name] ?? "")).font(.caption).foregroundStyle(.inkSoft)
                            .fixedSize(horizontal:false,vertical:true)
                    }
                }
            } else if !properties.isEmpty {
                if Set(properties.keys).isSubset(of:["path","query","body"]) {
                    ForEach(["path","query","body"],id:\.self) { part in
                        if let section = properties[part] {
                            VStack(alignment:.leading,spacing:4) {
                                Text(part == "path" ? L("路径参数") : part == "query" ? L("查询参数") : L("请求体"))
                                    .font(.caption).foregroundStyle(.inkSoft)
                                StructureFieldList(properties:section["properties"] as? [String:Object] ?? [:],
                                                   required:Set(section["required"] as? [String] ?? []),depth:0)
                            }
                        }
                    }
                } else {
                    VStack(alignment:.leading,spacing:4) {
                        Text(L("输入")).font(.caption).foregroundStyle(.inkSoft)
                        StructureFieldList(properties:properties,
                                           required:Set(schema?["required"] as? [String] ?? []),depth:0)
                    }
                }
            } else {
                Text(L("此操作无需参数")).font(.caption).foregroundStyle(.inkSoft)
            }
        }
    }
}

/// 编辑资源页里的模型列表：默认全部勾选，取消勾选的模型保存后立即停用。
private struct ModelSelectionList: View {
    let models: [String]
    @Binding var checked: Set<String>
    @State private var filter = ""

    var body: some View {
        let visible = filter.isEmpty ? models : models.filter { $0.localizedCaseInsensitiveContains(filter) }
        VStack(alignment:.leading,spacing:8) {
            if models.count > 8 {
                TextField(L("搜索模型"),text:$filter).textFieldStyle(.roundedBorder)
            }
            if visible.isEmpty {
                Text(models.isEmpty ? L("服务未返回模型") : L("没有匹配的模型"))
                    .font(.subheadline).foregroundStyle(.inkSoft)
            }
            LazyVStack(alignment:.leading,spacing:0) {
                ForEach(Array(visible.enumerated()),id:\.offset) { index, id in
                    Toggle(isOn:Binding(get:{ checked.contains(id) },
                                        set:{ if $0 { checked.insert(id) } else { checked.remove(id) } })) {
                        Text(id).font(.system(.callout,design:.monospaced)).foregroundStyle(.ink)
                    }
                    .toggleStyle(.checkbox)
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .padding(.horizontal,10).padding(.vertical,5)
                    .overlay(alignment:.top) { if index > 0 { KeyPortDivider() } }
                }
            }
            .keyportCard(radius:KeyPortShape.small + 1)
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
    let export: () -> Void
    @State private var name: String
    @State private var baseURL: String
    @State private var token = ""
    @State private var models: [String]?
    @State private var modelChoices: [String:Bool] = [:]
    @State private var described: Object?
    @State private var readingStructure = false
    @State private var testing = false
    @Binding private var saving: Bool
    @State private var problem = ""
    @State private var connectionEpoch = 0
    @State private var probeID = UUID()
    @State private var editingAccess = false
    @State private var replacingCredential = false
    @State private var authorizeReplacement = false
    @State private var importingOpenAPI = false
    @State private var importedOpenAPI: ImportedOperationList?
    @State private var saveShakes = 0
    @FocusState private var credentialFocused: Bool
    @ReducedMotion private var reduceMotion

    init(model: Model,uri: String,resource: Object,accent: Color,saving: Binding<Bool>,
         close: @escaping (Bool) -> Void,share: @escaping () -> Void,export: @escaping () -> Void) {
        self.model = model
        self.uri = uri
        self.resource = resource
        self.accent = accent
        _saving = saving
        self.close = close
        self.share = share
        self.export = export
        _name = State(initialValue:resource["displayName"] as? String ?? "")
        _baseURL = State(initialValue:resource["connectionURL"] as? String ?? "")
    }
    private var saved: Object { model.catalog.first { $0["uri"] as? String == uri } ?? resource }
    private var addressChanged: Bool { trimmed(baseURL) != (resource["connectionURL"] as? String ?? "") }
    private var hasCredential: Bool { resource["hasCredential"] as? Bool == true }
    private var acceptsOptionalKey: Bool { usesCustomURL(resource["provider"] as? String ?? "") }
    private var requiresCredential: Bool { saved["credentialRequired"] as? Bool == true }
    private var replacesAuthority: Bool { addressChanged || (!hasCredential && !requiresCredential && !trimmed(token).isEmpty) }
    private var needsReplacementAuthorization: Bool {
        !replacesAuthority && importedOpenAPI?.operations.isEmpty != false &&
            !trimmed(token).isEmpty && saved["lockedAuthorizationRevision"] != nil
    }
    private var editableAddress: Bool { resource["allowsAddressEdit"] as? Bool == true }
    private var modelListOperation: String? { saved["modelListOperation"] as? String }
    private var savedExclusions: Set<String> { Set(saved["excludedModels"] as? [String] ?? []) }
    private var supportsModels: Bool {
        modelListOperation != nil || (resource["operations"] as? [Object])?.contains { $0["name"] as? String == "models" } == true
    }
    /// 只要有已停用的模型就显示模型区：即使模型列表读不到或已被移除，停用的模型也必须能重新勾选。
    private var showsModels: Bool { supportsModels || !savedExclusions.isEmpty || !modelChoices.isEmpty }
    private var connectionEdited: Bool { addressChanged || !trimmed(token).isEmpty }
    /// Manifest 渠道的模型列表只读取已保存的资源和凭证，连接有未保存改动时不请求。
    private var modelListBlocked: Bool { modelListOperation != nil && connectionEdited }
    /// 保存时提交的排除名单：已保存名单加上用户明确取消的，减去明确重新勾选的。
    /// 只看用户的切换，不依赖模型列表是否已读到，所以改连接或读取失败都不会悄悄恢复已停用的模型。
    private var pendingExclusions: [String] {
        var result = savedExclusions
        for (name, allowed) in modelChoices { if allowed { result.remove(name) } else { result.insert(name) } }
        return result.sorted()
    }
    private var exclusionsChanged: Bool { Set(pendingExclusions) != savedExclusions }
    /// 列表里没有、但已停用或本次被取消勾选的模型也列出来。
    private var shownModels: [String] {
        var extra = savedExclusions
        for (name, allowed) in modelChoices where !allowed { extra.insert(name) }
        let extras = extra.sorted()
        guard let models else { return extras }
        return models + extras.filter { !models.contains($0) }
    }
    /// 默认全部勾选；已保存名单里的模型保持取消，除非用户明确切换过。
    private func allows(_ name: String) -> Bool { modelChoices[name] ?? !savedExclusions.contains(name) }
    private var allowedModels: Binding<Set<String>> {
        Binding(get: { Set(shownModels.filter(allows)) }, set: { value in
            for name in shownModels where allows(name) != value.contains(name) { modelChoices[name] = value.contains(name) }
        })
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
        // 编辑栏在左，授权范围和更换凭证在右；进入时横向推入，返回时反向。
        ZStack(alignment:.topLeading) {
            if replacingCredential {
                DirectAccessEditor(model:model,uri:uri,resource:saved,replacement:credentialEditMessage(),replacementSaved:{ close(true) }) {
                    withKeyPortAnimation(KeyPortMotion.page,reduced:reduceMotion) { replacingCredential = false }
                }.tint(KeyPortColor.controlTint)
                .transition(.push(.trailing,reduced:reduceMotion))
            } else if editingAccess {
                DirectAccessEditor(model:model,uri:uri,resource:saved) {
                    withKeyPortAnimation(KeyPortMotion.page,reduced:reduceMotion) { editingAccess = false }
                }.tint(KeyPortColor.controlTint)
                .transition(.push(.trailing,reduced:reduceMotion))
            } else {
                editorBody.transition(.push(.leading,reduced:reduceMotion))
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        .clipped()
    }
    private var editorBody: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(alignment:.top) {
                VStack(alignment:.leading,spacing:4) {
                    Text(L("编辑资源")).font(.keyportPanelTitle).foregroundStyle(.ink).accessibilityAddTraits(.isHeader)
                    // 正在编辑的资源：引用被门缝光照亮。
                    Text(uri).font(.keyportMono).foregroundStyle(.signalText)
                        .textSelection(.enabled)
                }
                Spacer()
                Button { close(false) } label: { ActionIcon("x",fallback:"xmark") }
                    .buttonStyle(.keyportQuiet)
                    .help(L("取消编辑")).accessibilityLabel(L("关闭编辑栏")).disabled(saving)
            }.padding(22)
            KeyPortDivider()
            ScrollView {
                VStack(alignment:.leading,spacing:22) {
                    VStack(alignment:.leading,spacing:11) {
                        Text(L("连接")).font(.keyportSection).foregroundStyle(.ink)
                        entry(L("显示名称")) { TextField(L("显示名称"),text:$name,prompt:Text(slug)).labelsHidden() }
                        entry("Base URL") {
                            TextField("Base URL",text:$baseURL).labelsHidden().disabled(!editableAddress)
                        }
                        if hasCredential || requiresCredential || acceptsOptionalKey {
                            entry("API Token") {
                                SecureField(addressChanged && hasCredential ? L("填入新地址的 Token") :
                                                hasCredential ? L("留空保留已保存的 Token") :
                                                requiresCredential ? L("填入此设备使用的 API Key") : L("填入 API Key（可选）"),text:$token)
                                    .accessibilityLabel("API Token")
                                    .focused($credentialFocused)
                            }
                        }
                        if replacesAuthority || importedOpenAPI?.operations.isEmpty == false {
                            if (importedOpenAPI?.operations ?? (saved["operations"] as? [Object] ?? [])).isEmpty == false {
                                Toggle(L("保存并授权此 Mac 当前账户"),isOn:$authorizeReplacement).foregroundStyle(.ink)
                                Text((importedOpenAPI?.operations ?? (saved["operations"] as? [Object] ?? [])).compactMap { ($0["name"] as? String).map(operationTitle) }.joined(separator:"、"))
                                    .font(.caption).foregroundStyle(.inkSoft)
                            }
                        }
                    }.textFieldStyle(.roundedBorder).disabled(saving)
                    .animation(KeyPortMotion.resolve(KeyPortMotion.reveal,reduced:reduceMotion),value:replacesAuthority)
                    if resource["provider"] as? String == "custom" {
                        Button(L("导入 OpenAPI")) { importingOpenAPI = true }.buttonStyle(.keyport).disabled(!validConnection)
                        if let importedOpenAPI { OpenAPIPreview(value:importedOpenAPI).transition(.reveal(reduced:reduceMotion)) }
                    }
                    KeyPortDivider()
                    if readingStructure && described == nil {
                        KeyPortWaitingLabel(L("正在读取接口结构…")).font(.callout).foregroundStyle(.inkSoft)
                    } else {
                        ResourceStructureView(resource:saved,described:described)
                    }
                    if showsModels {
                        KeyPortDivider()
                        VStack(alignment:.leading,spacing:9) {
                            HStack {
                                Text(L("模型列表")).font(.keyportSection).foregroundStyle(.ink)
                                if let models {
                                    HStack(spacing:0) { RollingNumber(models.count); Text(L("个模型")) }
                                        .font(.caption).foregroundStyle(.inkSoft)
                                        .transition(.opacity)
                                }
                                Spacer()
                                if supportsModels {
                                    Button(action:fetchModels) {
                                        KeyPortWaitingLabel(testing ? L("正在获取模型…") : L("获取模型列表"),waiting:testing,
                                                            reserve:[L("正在获取模型…"),L("获取模型列表")])
                                    }
                                        .buttonStyle(.keyport)
                                        .help(modelListBlocked ? L("保存连接改动后才能获取模型列表") : L("获取模型列表"))
                                        .disabled(testing || saving || !validConnection || !model.online || modelListBlocked)
                                }
                            }
                            if models == nil, !testing, !shownModels.isEmpty {
                                Text(L("未读取模型列表，仅显示已取消勾选的模型")).font(.caption).foregroundStyle(.inkSoft)
                            }
                            if !shownModels.isEmpty {
                                ModelSelectionList(models:shownModels,checked:allowedModels).transition(.reveal(reduced:reduceMotion))
                                if !pendingExclusions.isEmpty {
                                    Text(L("已排除 %d 个模型",pendingExclusions.count)).font(.caption).foregroundStyle(.inkSoft)
                                }
                            }
                        }
                        .animation(KeyPortMotion.resolve(KeyPortMotion.reveal,reduced:reduceMotion),value:models)
                    }
                    KeyPortDivider()
                    maintenance
                }.padding(22)
                .animation(KeyPortMotion.resolve(KeyPortMotion.reveal,reduced:reduceMotion),value:importedOpenAPI?.operations.count)
            }
            KeyPortDivider()
            VStack(alignment:.leading,spacing:8) {
                if !problem.isEmpty {
                    KeyPortStatusLine(L(problem),tone:.failure)
                        .font(.callout)
                        .transition(.reveal(reduced:reduceMotion))
                }
                HStack {
                    Spacer()
                    Button(L("取消")) { close(false) }.buttonStyle(.keyport).keyboardShortcut(.cancelAction).disabled(saving)
                    Button(action:save) {
                        KeyPortWaitingLabel(saving ? L("正在保存…") : needsReplacementAuthorization ? L("继续") : L("保存"),waiting:saving,
                                            reserve:[L("正在保存…"),L("继续"),L("保存")])
                    }
                        .buttonStyle(.keyportPrimary)
                        .disabled(saving || testing || !validConnection || (!hasChanges && !exclusionsChanged) || !model.online)
                        .keyportShake(saveShakes)
                }
            }.padding(.horizontal,22).padding(.vertical,14)
            .animation(KeyPortMotion.resolve(KeyPortMotion.reveal,reduced:reduceMotion),value:problem)
        }
        .fileImporter(isPresented:$importingOpenAPI,allowedContentTypes:[.json]) { choice in
            do { importedOpenAPI = try readOpenAPI(choice.get(),address:baseURL); connectionChanged() }
            catch { problem = failure(error)["error"] as? String ?? "无法读取 OpenAPI" }
        }
        .onChange(of:baseURL) { _ in importedOpenAPI = nil; connectionChanged() }
        .onChange(of:token) { _ in connectionChanged() }
        .task { loadStructure() }
        .task(id:connectionEpoch) {
            guard supportsModels,modelListOperation == nil,validConnection,model.online else { return }
            if connectionEpoch != 0 { try? await Task.sleep(nanoseconds:750_000_000) }
            if !Task.isCancelled { fetchModels() }
        }
    }
    private var maintenance: some View {
        let authorized = saved["access"] as? String == "localAgents"
        let needsRecovery = saved["accessNeedsRecovery"] as? Bool == true
        let unavailable = saved["access"] as? String == "unavailable"
        let state = needsRecovery ? L("凭证暂不可用") : unavailable ? L("暂不可用") : requiresCredential ? L("待保存 API Key") : authorized ? L("本机 Agent 已授权") : L("未开启直接调用")
        return VStack(alignment:.leading,spacing:10) {
            Text(L("授权")).font(.keyportSection).foregroundStyle(.ink)
            HStack {
                Label(state,systemImage:needsRecovery ? "key" : authorized ? "checkmark.shield" : "lock.shield")
                    .font(.callout)
                    .foregroundStyle(authorized ? KeyPortColor.signalText : needsRecovery || unavailable ? KeyPortColor.ochre : KeyPortColor.inkSoft)
                    .contentTransition(.opacity)
                Spacer()
                if authorized || needsRecovery {
                    Button(L("撤销授权")) {
                        model.send(["action":"access","uri":uri,"enabled":false])
                    }.buttonStyle(.keyportDanger)
                    .transition(.swap(reduced:reduceMotion,scale:0.9))
                }
                let canAuthorizeWithoutKey = !hasCredential && !requiresCredential && saved["lockedAuthorizationRevision"] != nil
                Button(L("设置授权范围")) {
                    withKeyPortAnimation(KeyPortMotion.page,reduced:reduceMotion) { editingAccess = true }
                }
                    .buttonStyle(.keyport)
                    .disabled((unavailable && !canAuthorizeWithoutKey) || requiresCredential || hasChanges)
            }
            if let limit = (saved["localAccessSettings"] as? Object)?["tokenLimit"] as? Int {
                Text(L("累计上限 %@ Token",limit.formatted())).font(.caption).foregroundStyle(.inkSoft).monospacedDigit()
            }
            if authorized {
                let daily = (saved["localAccessSettings"] as? Object)?["dailyLimit"] as? Int
                Text(daily.map { L("每日上限 %@ 次",$0.formatted()) } ?? L("每日次数不限"))
                    .font(.caption).foregroundStyle(.inkSoft).monospacedDigit()
            }
            HStack {
                if hasCredential && resource["provider"] as? String != "vidu" {
                    Button(L("复用凭证"),action:share).buttonStyle(.keyport).disabled(hasChanges)
                }
                Button(L("导出配置…"),action:export).buttonStyle(.keyport).disabled(hasChanges || !model.online)
                if let docs = resource["docs"] as? String, let url = URL(string:docs), url.scheme == "https" {
                    Link(L("接口文档"),destination:url).foregroundStyle(.signalText)
                }
            }
        }.disabled(saving)
        .animation(KeyPortMotion.resolve(KeyPortMotion.swap,reduced:reduceMotion),value:state)
    }
    private func entry<V: View>(_ label: String,@ViewBuilder content: () -> V) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(label).font(.callout).foregroundStyle(.inkSoft)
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
    private func loadStructure() {
        guard described == nil, !readingStructure else { return }
        readingStructure = true
        model.request(["action":"describe","uri":uri]) { result in
            readingStructure = false
            if case .success(let answer) = result { described = answer }
            // Manifest 渠道的模型列表由它声明的只读操作读取；打开编辑栏时读一次。
            if modelListOperation != nil, models == nil { fetchModels() }
        }
    }
    private func fetchModels() {
        guard !testing, !saving, validConnection, !modelListBlocked else { return }
        let id = UUID()
        probeID = id
        testing = true
        problem = ""
        // Manifest 渠道读取它声明的只读模型列表操作；内置渠道随连接测试一起返回。
        let message: Object = modelListOperation != nil ? ["action":"modelList","uri":uri] : connectionMessage("testConnection")
        model.request(message) { result in
            guard probeID == id else { return }
            testing = false
            switch result {
            case .success(let answer):
                models = answer["models"] as? [String]
            case .failure(let error):
                problem = failure(error)["error"] as? String ?? "无法读取模型列表"
                if (error as? Failure)?.code == "upstream_auth" { credentialFocused = true }
            }
        }
    }
    private func credentialEditMessage() -> Object {
        var message = connectionMessage("editResource")
        message["provider"] = resource["provider"]
        message["slug"] = slug
        message["displayName"] = name
        if replacesAuthority || importedOpenAPI?.operations.isEmpty == false { message["localAccess"] = authorizeReplacement }
        message["lockedAuthorizationRevision"] = saved["lockedAuthorizationRevision"]
        return message
    }
    private func save() {
        if needsReplacementAuthorization {
            withKeyPortAnimation(KeyPortMotion.page,reduced:reduceMotion) { replacingCredential = true }
            return
        }
        var message = credentialEditMessage()
        message.removeValue(forKey:"lockedAuthorizationRevision")
        saving = true
        problem = ""
        let finished: (Bool) -> Void = { ok in
            saving = false
            if ok { close(true) }
            else { problem = model.note; saveShakes += 1 }
        }
        // 取消勾选的模型单独保存；名单独立于资源记录，不影响凭证和授权。
        let applyExclusions: () -> Void = {
            model.request(["action":"modelExclusions","uri":uri,"models":self.pendingExclusions]) { result in
                switch result {
                case .success(let answer):
                    // 目录里的名单立即更新，重新打开编辑页时保持取消勾选。
                    if let index = model.catalog.firstIndex(where: { $0["uri"] as? String == uri }) {
                        model.catalog[index]["excludedModels"] = answer["excludedModels"] as? [String] ?? []
                    }
                    model.refresh()
                    finished(true)
                case .failure(let error):
                    saving = false
                    problem = failure(error)["error"] as? String ?? "保存失败"
                    saveShakes += 1
                }
            }
        }
        if !exclusionsChanged { model.send(message,done:finished); return }
        if !hasChanges { applyExclusions(); return }
        model.send(message) { ok in if ok { applyExclusions() } else { finished(false) } }
    }
}

private struct ExportedResources: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw Failure("无法读取配置文件") }
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents:data)
    }
}

private struct ResourceImportPreview: Identifiable {
    let id = UUID()
    let archive: Object
    let items: [Object]
    let ready: Int
}

@MainActor struct Content: View {
    @ObservedObject var model: Model
    @ObservedObject private var settings = DesktopSettings.shared
    @ObservedObject private var updates = KeyPortUpdates.shared
    @ObservedObject private var locale = KeyPortLocale.shared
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
    @State private var showingAgentPrompt = false
    @State private var copiedAgentPrompt = false
    @State private var showingResourceGuide = false
    @State private var importingResourceArchive = false
    @State private var exportingResourceArchive = false
    @State private var resourceTransferStatus: String?
    @State private var grantOperations = Set<String>()
    @State private var exportedResources: ExportedResources?
    @State private var resourceImportPreview: ResourceImportPreview?
    @State private var copiedResourcePrompt = false
    @Environment(\.colorScheme) private var appearance
    @State private var query = ""
    @State private var catalogQuery = ""
    @State private var creatingResource = false
    @State private var choosingProvider = true
    @State private var testEpoch = UUID()
    @State private var rowTest = [String:RowTest]()
    @State private var testingRows = Set<String>()
    @State private var copyToken = 0
    /// 已经在列表里的资源。新出现的资源所在行亮一下，首次读取不亮。
    @State private var knownResources: [String:String]?
    @State private var glowingResources = [String:Int]()
    @State private var glowEpoch = 0
    @State private var testShakes = 0
    @State private var saveShakes = 0
    @State private var openedGenerationChannels = Set<String>()
    @State private var openedInitialGenerationChannel = false
    @State private var projectGallery: ProjectGallerySource?
    @State private var resourceEditorVisible = false
    @State private var resourceEditorSaving = false
    @State private var undoRemoval: (uri:String, since:Date, until:Date)?
    @State private var scrollToResource = ""
    @State private var resourceAccess = "全部"
    @State private var copiedURI = ""
    @State private var retiringURI = ""
    @State private var retireVisible = false
    @State private var resourceEditor: CatalogEntry?
    @State private var iconPickerURI: String?
    @State private var savingIconURI: String?
    @State private var iconPickerProblem = ""
    @State private var actionMenuURI = ""
    @State private var usageURI = ""
    @State private var limitedApproval: CatalogEntry?
    @State private var testFeedback: (text: String, tone: KeyPortTone)?
    @State private var testModels: [String]?
    @FocusState private var connectionFocus: ConnectionField?
    private enum ConnectionField { case address, key }
    @ReducedMotion private var reduceMotion
    private let libraryPages = [("资源","square.stack"),("生成状态与资产","waveform.path.ecg")]
    private let managementPages = [("Agent 接入","terminal"), ("授权","lock.shield"), ("用量统计","list.bullet.rectangle"), ("设置","gearshape")]
    private let pageHeaderHeight: CGFloat = 68
    /// 门缝光的信号色：进度、开关和细描边。文字请用 `.signalText`。
    var accent: Color { KeyPortColor.signal }
    var lineColor: Color { KeyPortColor.hairline }
    var panelColor: Color { KeyPortColor.surface }

    var body: some View {
        HStack(spacing:0) {
            sidebar
                .id(roomID)
            VStack(spacing:0) {
                pageHeader
                    .id(roomID)
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment:.leading,spacing:16) {
                            if !model.note.isEmpty {
                                feedback(L(model.note),success:nil).transition(.drop(reduced:reduceMotion))
                            }
                            if let resourceTransferStatus {
                                KeyPortWaitingLabel(L(resourceTransferStatus)).font(.callout).foregroundStyle(.inkSoft)
                                    .transition(.drop(reduced:reduceMotion))
                            }
                            // 两页叠放，切换瞬间不会上下堆叠把页面撑高。
                            ZStack(alignment:.topLeading) {
                                currentPage
                                    .frame(maxWidth:.infinity,alignment:.leading)
                                    // 进场状态放在 id 里面：换页时整个子树重建，进场才会重播。
                                    .modifier(KeyPortPageEnter(token:tab,reduced:reduceMotion))
                                    .id(tab)
                                    .transition(.page(reduced:reduceMotion))
                            }
                            .animation(KeyPortMotion.resolve(KeyPortMotion.page,reduced:reduceMotion),value:tab)
                        }
                         .id(roomID)
                         // 左右留白相等：表格在侧栏右缘和窗口右缘之间居中。
                         .frame(maxWidth:820)
                         .padding(.horizontal,28).padding(.vertical,22)
                         .frame(maxWidth:.infinity)
                         .id("keyport.page.top")
                         .animation(KeyPortMotion.resolve(KeyPortMotion.reveal,reduced:reduceMotion),value:model.note)
                         .animation(KeyPortMotion.resolve(KeyPortMotion.reveal,reduced:reduceMotion),value:resourceTransferStatus)
                    }
                    .onChange(of:catalogSignature) { signature in noteCatalogChanges(signature) }
                    .onChange(of:model.catalog.compactMap { $0["uri"] as? String }) { uris in
                        guard !scrollToResource.isEmpty, uris.contains(scrollToResource) else { return }
                        withKeyPortAnimation(KeyPortMotion.page,reduced:reduceMotion) {
                            scroll.scrollTo(scrollToResource,anchor:.center)
                        }
                        scrollToResource = ""
                    }
                    .onChange(of:tab) { _ in
                        scroll.scrollTo("keyport.page.top",anchor:.top)
                    }
                }
            }
            .disabled(panelOpen)
            .overlay {
                // 面板绘制在遮罩之上。
                Color(nsColor:.keyportScrim)
                    .opacity(panelOpen ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .animation(KeyPortMotion.resolve(KeyPortMotion.panel,reduced:reduceMotion),value:panelOpen)
            }
            .overlay {
                GeometryReader { geometry in
                    let editorWidth = min(geometry.size.width,500)
                    let createWidth = min(geometry.size.width,560)
                    if resourceEditorVisible && geometry.size.width > editorWidth {
                        Button { setResourceEditor(nil) } label: {
                            Color.clear.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .frame(width:geometry.size.width - editorWidth,height:geometry.size.height)
                        .disabled(resourceEditorSaving)
                        .accessibilityLabel(L("点击阴影关闭编辑栏"))
                    }
                    if let item = resourceEditor {
                        ResourceInspector(model:model,uri:item.uri,resource:item.value,accent:accent,saving:$resourceEditorSaving) { saved in
                            setResourceEditor(nil)
                            // 保存后连同面板一起收起，下次打开读取保存后的资源。
                            if saved { withKeyPortAnimation(KeyPortMotion.panel,reduced:reduceMotion) { resourceEditor = nil } }
                        } share: {
                            setResourceEditor(nil)
                            shareCredential(item.value,uri:item.uri)
                        } export: {
                            exportResourceArchive(uris:[item.uri])
                        }
                        .id(item.uri + "/" + roomID)
                        .frame(width:editorWidth)
                        .frame(maxHeight:.infinity)
                        .keyportRaised(radius:0)
                        .contentShape(Rectangle())
                        .frame(maxWidth:.infinity,alignment:.trailing)
                        // 面板本身不淡化，像开门一样从右侧滑入。减少动态效果时改为淡入。
                        .offset(x:resourceEditorVisible || reduceMotion ? 0 : editorWidth + 40)
                        .opacity(resourceEditorVisible || !reduceMotion ? 1 : 0)
                        .allowsHitTesting(resourceEditorVisible)
                        .accessibilityHidden(!resourceEditorVisible)
                        .accessibilityElement(children:.contain)
                        .accessibilityLabel(L("编辑资源"))
                        .transition(reduceMotion ? .opacity : .offset(x:editorWidth + 40))
                    }
                    if creatingResource {
                        createPanel
                            .id(roomID)
                            .frame(width:createWidth)
                            .keyportRaised(radius:0)
                            .frame(maxWidth:.infinity,alignment:.trailing)
                            .transition(reduceMotion ? .opacity : .offset(x:createWidth + 40))
                    }
                }
            }
            .clipped()
            .overlay(alignment:.leading) {
                KeyPortSeamShadow()
                    .padding(.top,pageHeaderHeight)
            }
        }
        .background { KeyPortRoomBackdrop(room:roomIndex).id(roomID) }
        .disabled(projectGallery != nil)
        .accessibilityHidden(projectGallery != nil)
        .overlay {
            ProjectGalleryLayer(model:model,source:projectGallery,close:closeProjectGallery)
        }
        .coordinateSpace(name:ProjectGallerySource.coordinateSpace)
        .frame(minWidth:800,minHeight:530)
        .onAppear {
            if tab == "调用记录" { tab = "用量统计" }
            if !(libraryPages + managementPages).contains(where:{ $0.0 == tab }) { tab = "资源" }
            model.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
            if tab == "Agent 接入" { model.detectAgents() }
        }
        .sheet(item:$limitedApproval) { item in
            DirectAccessEditor(model:model,uri:item.uri,resource:item.value,
                               pendingID:item.value["pendingID"] as? String,
                               requestedOperation:item.value["requestedOperation"] as? String) {
                limitedApproval = nil
            }.frame(width:460,height:510).tint(KeyPortColor.controlTint).background(KeyPortColor.raised)
        }
        .sheet(isPresented:$showingResourceGuide) {
            ResourceBuilderGuide(source:choosingProvider ? catalogQuery : docs,accent:accent,
                                 cliPath:macDir.appendingPathComponent("keyport-cli").path) {
                showingResourceGuide = false
            } copied: {
                copiedResourcePrompt = true
                showingResourceGuide = false
            }
        }
        .fileImporter(isPresented:$importingResourceArchive,allowedContentTypes:[.json]) { result in
            do { try inspectResourceArchive(result.get()) }
            catch { model.note = failure(error)["error"] as? String ?? "无法读取资源配置" }
        }
        .fileExporter(isPresented:$exportingResourceArchive,document:exportedResources,
                      contentType:.json,defaultFilename:"KeyPort 资源配置") { result in
            if case .success = result { model.note = "资源配置已导出，可在其他设备导入。" }
            else { model.note = "配置文件保存失败。" }
        }
        .sheet(item:$resourceImportPreview) { preview in
            resourceArchiveSheet(preview)
        }
        .confirmationDialog(L("删除资源"),isPresented:$retireVisible,titleVisibility:.visible) {
            Button(L("删除"),role:.destructive,action:removeResource)
            Button(L("取消"),role:.cancel) {}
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
            if projectGallery != nil { closeProjectGallery() }
            else if creatingResource && !saving { showCreate(false) }
            else if resourceEditorVisible { setResourceEditor(nil) }
        }
        .onChange(of:tab) { if $0 != "生成状态与资产" { closeProjectGallery() } }
        .onChange(of:updateCanInstall) { updates.setEditingFinished($0) }
    }
    private func closeProjectGallery() {
        guard projectGallery != nil else { return }
        withKeyPortAnimation(KeyPortMotion.panel,reduced:reduceMotion) { projectGallery = nil }
    }
    private var panelOpen: Bool { resourceEditorVisible || creatingResource }
    /// 浅色房间的编号。SwiftUI 只在明暗变化时重新解析动态颜色，同为浅色的两间房互换时不会重画，
    /// 所以界面按这个编号重建。Content 自己的状态在重建范围之外，不会丢。
    private var roomID: String { settings.lightTheme.rawValue + "/" + locale.language.rawValue }
    /// 当前是第几间房，按侧栏的页面顺序。
    private var roomIndex: Int {
        (libraryPages + managementPages).firstIndex { $0.0 == tab } ?? 0
    }

    /// 每个资源的配置与授权摘要。保存、新建或授权后摘要会变。
    private var catalogSignature: [String:String] {
        var signature = [String:String]()
        for item in model.catalog {
            guard let uri = item["uri"] as? String else { continue }
            let settings = item["localAccessSettings"] as? Object
            let scope = (settings?["operations"] as? [String] ?? []).joined(separator:",") +
                ";\(settings?["expiresAt"] as? Int ?? 0);\(settings?["dailyLimit"] as? Int ?? 0);\(settings?["tokenLimit"] as? Int ?? 0)"
            signature[uri] = [item["configurationRevision"] as? String ?? "",item["access"] as? String ?? "",
                              item["displayName"] as? String ?? "",item["resourceIcon"] as? String ?? "",scope].joined(separator:"|")
        }
        return signature
    }

    /// 刚保存、新建或授权的资源回到列表时，所在行亮一下。首次读取和别的刷新不亮。
    private func noteCatalogChanges(_ signature: [String:String]) {
        defer { knownResources = signature }
        guard let known = knownResources, model.hasLoadedCatalog else { return }
        let changed = signature.filter { uri, value in known[uri] != value }.map(\.key)
        guard !changed.isEmpty, changed.count <= 3 else { return }
        for uri in changed {
            glowEpoch += 1
            let epoch = glowEpoch
            glowingResources[uri] = epoch
            // 光暗下去后清掉标记，之后再回到资源页不会重复亮起。
            DispatchQueue.main.asyncAfter(deadline:.now() + 1.3) {
                if glowingResources[uri] == epoch { glowingResources[uri] = nil }
            }
        }
    }

    @ViewBuilder private var currentPage: some View {
        switch tab {
        case "资源": resources
        case "生成状态与资产":
            GenerationDashboard(model:model,accent:accent,opened:$openedGenerationChannels,
                                openedInitialChannel:$openedInitialGenerationChannel) { source in
                withKeyPortAnimation(KeyPortMotion.panel,reduced:reduceMotion) { projectGallery = source }
            }
        case "授权": approvals
        case "用量统计": history
        case "设置":
            ReleaseSettingsView(preferences:settings,updates:updates,accent:accent,exportDiagnostics:exportDiagnostics)
        default: integrations
        }
    }

    var sidebar: some View {
        VStack(alignment:.leading,spacing:14) {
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
            navigation(managementPages).disabled(panelOpen)
            VStack(alignment:.leading,spacing:8) {
                KeyPortDivider()
                VStack(alignment:.leading,spacing:5) {
                    HStack(spacing:6) {
                        GatewayLamp(phase:model.connectingGateway ? .connecting : model.online ? .online : .offline)
                        Text(L(model.status)).font(.caption).foregroundStyle(.inkSoft)
                            .contentTransition(.opacity)
                            .animation(KeyPortMotion.resolve(KeyPortMotion.swap,reduced:reduceMotion),value:model.status)
                    }
                    Text("KeyPort v" + ReleaseInfo.version).font(.caption2).foregroundStyle(.inkSoft)
                        .padding(.leading,20)
                }
                if !model.online && model.gatewayRegistration == .requiresApproval {
                    Button(L("打开登录项设置")) { SMAppService.openSystemSettingsLoginItems() }
                        .buttonStyle(KeyPortButtonStyle(compact:true)).font(.caption)
                        .transition(.reveal(reduced:reduceMotion))
                }
                if tab != "设置" && (updates.availableVersion != nil || updates.installing || updates.showDownloadFeedback) {
                    HStack(spacing:0) {
                        if updates.showDownloadFeedback && !updates.installing {
                            Text(L(updates.message)).font(.caption).foregroundStyle(.inkSoft)
                                .transition(.opacity)
                        }
                        Spacer(minLength:0)
                        if updates.availableVersion != nil || updates.installing {
                            UpdateDownloadControl(updates:updates,accent:accent,compact:true)
                                .transition(.swap(reduced:reduceMotion,scale:0.8))
                        }
                    }.transition(.reveal(reduced:reduceMotion))
                }
            }.padding(.horizontal,6)
                .animation(KeyPortMotion.resolve(KeyPortMotion.panel,reduced:reduceMotion),value:updates.installing)
                .animation(KeyPortMotion.resolve(KeyPortMotion.reveal,reduced:reduceMotion),value:updates.availableVersion)
                .animation(KeyPortMotion.resolve(KeyPortMotion.reveal,reduced:reduceMotion),value:updates.showDownloadFeedback)
                .animation(KeyPortMotion.resolve(KeyPortMotion.reveal,reduced:reduceMotion),value:model.online)
        }
        .padding(15)
        .frame(width:216)
        // 贴住窗口的左边和上边，把窗口按钮包在里面；右上角是直角，右边线一直通到窗口上沿。
        // 右边线就是和页头之间的那条细线。
        .keyportShellGlass(topRight:0,level:.none)
    }
    private var updateCanInstall: Bool { !panelOpen && !saving && !testing }

    /// 侧栏里的一组页面。选中底在整组下面滑动：同组的切换在组内滑，跨组的切换先收拢再展开。
    func navigation(_ items: [(String,String)]) -> some View {
        KeyPortSelectionGroup(selection:tab,axis:.vertical) { space in
            VStack(alignment:.leading,spacing:2) {
                ForEach(items,id:\.0) { name, symbol in
                    let selected = tab == name
                    Button { navigate(name) } label: {
                        HStack(spacing:9) {
                            Image(systemName:symbol)
                                .font(.system(size:13,weight:.medium))
                                .foregroundStyle(selected ? Color.signalText : Color.inkSoft)
                                .frame(width:18)
                                .accessibilityHidden(true)
                            Text(L(name))
                                .font(.system(size:13,weight:.medium))
                                .foregroundStyle(selected ? Color.ink : Color.inkSoft)
                            if name == "授权", !model.pending.isEmpty {
                                Spacer(minLength:2)
                                Text(model.pending.count.formatted()).font(.caption2.monospacedDigit().weight(.semibold))
                                    .foregroundStyle(.signalText).padding(.horizontal,6).padding(.vertical,2)
                                    .background(Color.signal.opacity(0.22),in:Capsule())
                            }
                        }
                        .frame(maxWidth:.infinity,alignment:.leading)
                        .padding(.leading,12).padding(.trailing,10).padding(.vertical,8)
                    }
                    .buttonStyle(KeyPortNavigationStyle(selected:selected))
                    .keyportSelectionFrame(name,in:space)
                    .accessibilityLabel(L(name))
                    .accessibilityValue(name == "授权" && !model.pending.isEmpty ? model.pending.count.formatted() : "")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
        .frame(maxWidth:.infinity,alignment:.leading)
    }

    private var pageTitle: String { tab == "资源" ? L("API 资源") : L(tab) }

    var pageHeader: some View {
        HStack(alignment:.center,spacing:14) {
            ZStack(alignment:.leading) {
                Text(pageTitle)
                    .font(.keyportTitle).foregroundStyle(.ink)
                    .lineLimit(1)
                    .id(pageTitle)
                    .transition(.opacity)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength:12)
            ZStack(alignment:.trailing) {
                headerActions
                    .id(tab)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with:.scale(scale:0.96,anchor:.trailing)))
            }
        }
        // 标题和操作按钮与页面内容走同一条内容列：窗口变宽时两者一起居中，不会各走各的。
        .frame(maxWidth:820)
        .padding(.horizontal,28)
        .frame(maxWidth:.infinity)
        .frame(height:pageHeaderHeight)
        // 紧贴侧栏右缘，和侧栏拼成一体：不投影，左缘不画线，中间只有侧栏的那条右边线。
        .keyportShellGlass(topRight:0,level:.none)
        .animation(KeyPortMotion.resolve(KeyPortMotion.swap,reduced:reduceMotion),value:tab)
    }

    @ViewBuilder private var headerActions: some View {
        if tab == "资源" {
            HStack(spacing:10) {
                Menu {
                    Button(L("导入配置…")) { importingResourceArchive = true }
                    Button(L("导出全部资源…")) { exportResourceArchive() }
                } label: {
                    Label(L("配置"),systemImage:"arrow.up.arrow.down")
                }
                .menuStyle(.button).buttonStyle(KeyPortButtonStyle()).fixedSize()
                .disabled(!model.online || resourceTransferStatus != nil)
                Button { showCreate(true) } label: {
                    HStack(spacing:6) { ActionIcon("plus",fallback:"plus"); Text(L("新建资源")) }
                }.buttonStyle(.keyportPrimary).accessibilityLabel(L("新建 API 资源"))
                    .disabled(!model.online)
            }
        } else if tab == "生成状态与资产" {
            HStack(spacing:10) {
                if model.hasArchivedGenerationCalls || model.generationFilter == .archived {
                    let archived = model.generationFilter == .archived
                    Button {
                        model.selectGenerationFilter(archived ? .all : .archived)
                    } label: {
                        HStack(spacing:6) {
                            SwapIcon(name:archived ? "chevron.left" : "archivebox").frame(width:14)
                                .accessibilityHidden(true)
                            ReservedText(archived ? L("返回记录") : L("已归档"),reserve:[L("返回记录"),L("已归档")])
                        }
                    }
                    .buttonStyle(KeyPortButtonStyle())
                    .accessibilityLabel(archived ? L("返回记录") : L("已归档"))
                    .transition(.swap(reduced:reduceMotion,scale:0.9))
                }
                let feedback = model.generationManualRefresh
                Button { model.refreshGenerationCalls(manual:true) } label: {
                    HStack(spacing:6) {
                        ZStack {
                            if feedback == .refreshing {
                                KeyPortDotSpinner(size:14).transition(.swap(reduced:reduceMotion,scale:0.5))
                            } else {
                                Image(systemName:feedback == .refreshed ? "checkmark" : "arrow.clockwise")
                                    .font(.system(size:12,weight:.semibold))
                                    .foregroundStyle(feedback == .refreshed ? Color.verdigris : Color.ink)
                                    .id(feedback == .refreshed)
                                    .transition(.swap(reduced:reduceMotion,scale:0.5))
                            }
                        }.frame(width:14,height:14).accessibilityHidden(true)
                        ReservedText(L(feedback.rawValue),reserve:[L("刷新"),L("刷新中"),L("已刷新")])
                    }
                    .animation(KeyPortMotion.resolve(feedback == .refreshed ? KeyPortMotion.settle : KeyPortMotion.swap,
                                                     reduced:reduceMotion),value:feedback)
                }
                .buttonStyle(KeyPortButtonStyle())
                .keyboardShortcut("r",modifiers:.command)
                .accessibilityLabel(L("刷新调用记录"))
                .accessibilityValue(feedback == .idle ? "" : L(feedback.rawValue))
                .help(L("立即刷新调用记录（⌘R）"))
                .disabled(feedback == .refreshing)
            }
            .animation(KeyPortMotion.resolve(KeyPortMotion.reveal,reduced:reduceMotion),value:model.hasArchivedGenerationCalls)
        }
    }

    private func exportResourceArchive(uris: [String]? = nil) {
        guard resourceTransferStatus == nil else { return }
        resourceTransferStatus = "正在准备导出…"
        var request: Object = ["action":"exportResourceArchive"]
        request["uris"] = uris
        model.request(request) { result in
            resourceTransferStatus = nil
            do {
                let reply = try result.get()
                guard let archive = reply["archive"] as? Object else { throw Failure("无法读取资源配置") }
                try require((reply["count"] as? Int ?? 0) > 0,"暂无可导出的资源")
                exportedResources = ExportedResources(data:try bytes(archive))
                exportingResourceArchive = true
            } catch {
                model.note = failure(error)["error"] as? String ?? "配置导出失败"
            }
        }
    }

    private func exportDiagnostics() {
        model.request(["action":"diagnosticReport"]) { result in
            var report: Object
            switch result {
            case .success(let value): report = value
            case .failure(let error):
                report = ["schemaVersion":1,"gateway":"offline","stage":"gateway",
                          "code":(error as? Failure)?.code ?? "gateway_unavailable","receipts":[]]
                report["registration"] = (error as? Failure)?.registration?.rawValue
            }
            report["version"] = ReleaseInfo.version
            report["build"] = ReleaseInfo.build
            let os = ProcessInfo.processInfo.operatingSystemVersion
            report["macOS"] = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
            let dialog = NSSavePanel()
            dialog.allowedContentTypes = [.json]
            dialog.nameFieldStringValue = "KeyPort-诊断.json"
            dialog.begin { reply in
                guard reply == .OK, let url = dialog.url else { return }
                do {
                    try bytes(report).write(to:url,options:.atomic)
                    model.note = "已导出诊断"
                } catch { model.note = "无法保存诊断文件" }
            }
        }
    }

    private func inspectResourceArchive(_ url: URL) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom:url)
        defer { try? file.close() }
        var data = Data()
        while let chunk = try file.read(upToCount:resourceArchiveLimit + 1 - data.count), !chunk.isEmpty {
            data.append(chunk)
            try require(data.count <= resourceArchiveLimit,"资源配置文件超过 8 MiB")
        }
        let archive = try decode(data)
        resourceTransferStatus = "正在读取资源配置…"
        model.request(["action":"inspectResourceArchive","archive":archive]) { result in
            resourceTransferStatus = nil
            switch result {
            case .success(let reply):
                resourceImportPreview = ResourceImportPreview(archive:archive,items:reply["items"] as? [Object] ?? [],
                                                              ready:reply["importable"] as? Int ?? 0)
            case .failure(let error): model.note = failure(error)["error"] as? String ?? "无法读取资源配置"
            }
        }
    }

    private func resourceArchiveSheet(_ preview: ResourceImportPreview) -> some View {
        VStack(alignment:.leading,spacing:14) {
            Text(L("导入资源配置")).font(.keyportPanelTitle).foregroundStyle(.ink).accessibilityAddTraits(.isHeader)
            Text("将保留文件中的资源链接。需要凭证的资源可在导入后填写本机 API Key。")
                .font(.callout).foregroundStyle(.inkSoft)
            ScrollView {
                if !preview.items.isEmpty {
                    VStack(alignment:.leading,spacing:0) {
                        ForEach(preview.items.indices,id:\.self) { index in
                            let row = preview.items[index]
                            let uri = row["uri"] as? String ?? ""
                            let name = row["name"] as? String ?? ""
                            HStack {
                                Text(!name.isEmpty ? name : uri.isEmpty ? L("第 %d 项",index + 1) : uri).foregroundStyle(.ink)
                                Spacer()
                                if row["status"] as? String == "existing" { Text(L("标识已使用，跳过")).foregroundStyle(.inkSoft) }
                                else if let problem = row["reason"] as? String { Text(problem).foregroundStyle(.inkSoft) }
                                else if row["requiresKey"] as? Bool == true { Text(L("待保存 API Key")).foregroundStyle(.inkSoft) }
                            }.font(.callout).padding(.horizontal,12).padding(.vertical,9)
                                .overlay(alignment:.top) { if index > 0 { KeyPortDivider(inset:12) } }
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading).keyportCard(radius:KeyPortShape.medium)
                }
            }
            HStack {
                Spacer()
                Button(L("取消"),role:.cancel) { resourceImportPreview = nil }.buttonStyle(.keyport).keyboardShortcut(.cancelAction)
                Button(L("导入 %d 条资源",preview.ready)) {
                    resourceImportPreview = nil
                    resourceTransferStatus = "正在导入资源…"
                    model.request(["action":"importResourceArchive","archive":preview.archive]) { result in
                        resourceTransferStatus = nil
                        switch result {
                        case .success(let reply):
                            model.note = "已导入 \(reply["importable"] as? Int ?? 0) 条资源"
                            model.refresh()
                        case .failure(let error): model.note = failure(error)["error"] as? String ?? "资源导入失败"
                        }
                    }
                }.buttonStyle(.keyportPrimary).disabled(preview.ready == 0)
            }
        }.padding(22).frame(width:490,height:350).background(KeyPortColor.raised)
    }

    var resources: some View {
        let filter = trimmed(query)
        let visible = model.catalog.filter { item in
            let access = item["access"] as? String
            let matchesAccess = resourceAccess == "全部" || access == (resourceAccess == "已授权" ? "localAgents" : "approval")
            let matchedOperation = (item["operations"] as? [Object] ?? []).contains {
                ($0["name"] as? String ?? "").localizedCaseInsensitiveContains(filter)
            }
            return matchesAccess && (filter.isEmpty || matchedOperation || ["uri","origin","provider","providerName","displayName"].contains {
                (item[$0] as? String ?? "").localizedCaseInsensitiveContains(filter)
            })
        }
        let rows = visible.compactMap { item in (item["uri"] as? String).map { CatalogEntry(uri:$0,value:item) } }
        return VStack(alignment:.leading,spacing:12) {
            if !model.hasLoadedCatalog {
                HStack(spacing:10) {
                    if model.online || model.connectingGateway {
                        KeyPortDotSpinner(size:20)
                    }
                    Text(model.online ? L("正在读取资源…") : L(model.status)).foregroundStyle(.inkSoft)
                        .contentTransition(.opacity)
                }.padding(.vertical,12)
                .transition(.opacity)
            } else {
            if let undoRemoval, undoRemoval.until > Date() {
                undoBanner(undoRemoval).transition(.drop(reduced:reduceMotion))
            }
            HStack(spacing:12) {
                KeyPortChoiceRow(values:["全部","已授权","未授权"],selection:resourceAccess,spacing:2,
                                 inset:EdgeInsets(top:5,leading:12,bottom:5,trailing:12)) { value in
                    resourceAccess = value
                } content: { value, _ in
                    Text(L(value)).font(.system(size:12,weight:.medium))
                }
                .keyportTrack()
                .accessibilityElement(children:.contain)
                .accessibilityLabel(L("授权筛选"))
                Spacer()
                SearchField(title:L("搜索资源、地址或操作"),text:$query).frame(maxWidth:235)
            }
            if rows.isEmpty {
                emptyState(filter.isEmpty ? L("暂无资源") : L("没有匹配的资源"),
                           filter.isEmpty ? "添加一个服务后，即可复制它的资源链接。" : "试试资源标识或服务域名。")
                    .transition(.opacity)
            } else {
                KeyPortSelectionGroup(selection:selectedResource,axis:.vertical,look:.row) { space in
                    VStack(spacing:0) {
                        ForEach(rows) { row in
                            resourceRow(row.id,row.value,space:space)
                                .overlay(alignment:.top) { if row.id != rows.first?.id { KeyPortDivider() } }
                                .id(row.id)
                                .transition(.reveal(reduced:reduceMotion))
                        }
                    }
                }
                .keyportCard()
                .clipShape(RoundedRectangle(cornerRadius:KeyPortShape.large,style:.continuous))
                .transition(.opacity)
            }
            }
        }
        .animation(KeyPortMotion.resolve(KeyPortMotion.reveal,reduced:reduceMotion),value:rows.map(\.id))
        .animation(KeyPortMotion.resolve(KeyPortMotion.reveal,reduced:reduceMotion),value:undoRemoval?.until)
        .animation(KeyPortMotion.resolve(KeyPortMotion.swap,reduced:reduceMotion),value:model.hasLoadedCatalog)
        .animation(KeyPortMotion.resolve(KeyPortMotion.glide,reduced:reduceMotion),value:selectedResource)
    }

    /// 撤销删除横幅：底边一道细光燃尽，到期自动收起。
    private func undoBanner(_ removal: (uri:String, since:Date, until:Date)) -> some View {
        KeyPortBanner(L("已删除资源"),tone:.success) {
            Button(L("撤销")) {
                model.send(["action":"restoreRetiredResource","uri":removal.uri]) { ok in
                    guard ok else { return }
                    withKeyPortAnimation(KeyPortMotion.reveal,reduced:reduceMotion) { self.undoRemoval = nil }
                    selectedResource = removal.uri
                }
            }.buttonStyle(KeyPortButtonStyle(compact:true))
        }
        .overlay(alignment:.bottom) {
            KeyPortCountdown(since:removal.since,until:removal.until).padding(.horizontal,10).padding(.bottom,1)
        }
        .task(id:removal.until) {
            let wait = removal.until.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(nanoseconds:UInt64(wait * 1_000_000_000)) }
            guard !Task.isCancelled, self.undoRemoval?.until == removal.until else { return }
            withKeyPortAnimation(KeyPortMotion.reveal,reduced:reduceMotion) { self.undoRemoval = nil }
        }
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
            agentImportEntry
            SearchField(title:L("搜索品牌或 API 域名"),text:$catalogQuery)
            providerChoice(L("自定义 API"),icon:nil,id:"custom")
            if visible.isEmpty { Text(L("暂无匹配服务商")).foregroundStyle(.inkSoft).font(.callout) }
            LazyVGrid(columns:[GridItem(.adaptive(minimum:160),spacing:8)],spacing:8) {
                ForEach(visible) { preset in
                    providerChoice(preset.name,icon:preset.icon,id:preset.id)
                }
            }
        }
    }

    private var agentImportEntry: some View {
        Button {
            copiedResourcePrompt = false
            showingResourceGuide = true
        } label: {
            HStack(spacing:12) {
                Image(systemName:"doc.text.magnifyingglass")
                    .font(.system(size:17,weight:.medium)).foregroundStyle(.signalText)
                    .frame(width:34,height:34)
                    .keyportWell(radius:KeyPortShape.medium-1,fill:KeyPortColor.wash)
                    .accessibilityHidden(true)
                VStack(alignment:.leading,spacing:4) {
                    Text(L("让 Agent 接入")).font(.callout.weight(.semibold)).foregroundStyle(.ink)
                    Text("给一个文档链接或服务商名称，Agent 会把接口配置好。")
                        .font(.caption).foregroundStyle(.inkSoft).fixedSize(horizontal:false,vertical:true)
                }
                Spacer(minLength:6)
                Image(systemName:"chevron.right").font(.caption2.weight(.semibold))
                    .foregroundStyle(.signalText).accessibilityHidden(true)
            }.padding(.vertical,5).frame(maxWidth:.infinity,alignment:.leading)
        }
        .buttonStyle(KeyPortButtonStyle(selected:true))
        .accessibilityLabel(L("让 Agent 接入"))
        .accessibilityHint(L("打开窗口并生成可复制的接入提示词"))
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
            // 服务商列表向左退出，表单从右侧推入。
            withKeyPortAnimation(KeyPortMotion.page,reduced:reduceMotion) { choosingProvider = false }
        } label: {
            HStack(spacing:9) {
                providerIcon(icon,fallback:"link")
                Text(name).font(.callout.weight(.medium)).foregroundStyle(.ink).lineLimit(2).minimumScaleFactor(0.90)
                Spacer(minLength:0)
                Image(systemName:"chevron.right").font(.caption2.weight(.semibold))
                    .foregroundStyle(.inkSoft).accessibilityHidden(true)
            }.padding(.vertical,3).frame(maxWidth:.infinity,alignment:.leading)
        }.buttonStyle(KeyPortButtonStyle())
    }

    private var createPanel: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:10) {
                if !choosingProvider {
                    Button {
                        // 表单向右退出，服务商列表从左侧回来。
                        withKeyPortAnimation(KeyPortMotion.page,reduced:reduceMotion) { choosingProvider = true }
                        clearTest()
                    } label: { Image(systemName:"chevron.left").font(.system(size:12,weight:.semibold)) }
                        .buttonStyle(KeyPortButtonStyle(kind:.quiet))
                        .accessibilityLabel(L("选择服务商"))
                        .transition(.swap(reduced:reduceMotion,scale:0.8))
                }
                Text(L("新建资源")).font(.keyportPanelTitle).foregroundStyle(.ink).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { showCreate(false) } label: { ActionIcon("x",fallback:"xmark") }
                    .buttonStyle(KeyPortButtonStyle(kind:.quiet))
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(L("关闭新建资源")).disabled(saving)
            }.padding(.horizontal,22).padding(.vertical,17)
            KeyPortDivider()
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    if copiedResourcePrompt {
                        KeyPortBanner(L("已复制提示词，粘贴到你的 Agent 对话。"),tone:.success)
                            .transition(.drop(reduced:reduceMotion))
                    }
                    // 两层叠放：服务商列表在左，表单在右，换层时横向推入。
                    ZStack(alignment:.topLeading) {
                        if choosingProvider {
                            providerLibrary.transition(.push(.leading,reduced:reduceMotion))
                        } else {
                            form.transition(.push(.trailing,reduced:reduceMotion))
                        }
                    }
                }.padding(22).frame(maxWidth:.infinity,alignment:.leading)
                 .animation(KeyPortMotion.resolve(KeyPortMotion.reveal,reduced:reduceMotion),value:copiedResourcePrompt)
            }
            if !choosingProvider {
                VStack(spacing:0) {
                    KeyPortDivider()
                    HStack(spacing:9) {
                        Button(L("取消")) { showCreate(false) }.buttonStyle(.keyport).disabled(saving)
                        Spacer(minLength:4)
                        if offersTest {
                            Button(action:testResource) {
                                KeyPortWaitingLabel(testing ? L("测试中…") : L("测试连接"),waiting:testing,reserve:[L("测试中…"),L("测试连接")])
                            }
                                .buttonStyle(.keyport)
                                .disabled(!canSave || testing)
                                .keyportShake(testShakes)
                        }
                        Button(action:saveResource) {
                            KeyPortWaitingLabel(saving ? L("正在保存…") : (localAccess ? L("保存并授权") : L("保存资源")),waiting:saving,
                                                reserve:[L("正在保存…"),L("保存并授权"),L("保存资源")])
                        }
                            .buttonStyle(.keyportPrimary).disabled(!canSave)
                            .keyportShake(saveShakes)
                    }.padding(.horizontal,22).padding(.vertical,14)
                }.transition(.opacity)
            }
        }
        .animation(KeyPortMotion.resolve(KeyPortMotion.page,reduced:reduceMotion),value:choosingProvider)
    }

    private func showCreate(_ show: Bool) {
        guard !saving else { return }
        if show { tab = "资源"; setResourceEditor(nil) }
        else { clearTest(); copiedResourcePrompt = false }
        withKeyPortAnimation(KeyPortMotion.panel,reduced:reduceMotion) { creatingResource = show }
    }

    func providerIcon(_ icon: String?,fallback: String) -> some View {
        let shape = RoundedRectangle(cornerRadius:KeyPortShape.medium-1,style:.continuous)
        return Group {
            if let icon, matches(icon,#"[a-z][a-z0-9-]*\.svg"#),
               let image = ProviderIconCache.image(String(icon.dropLast(4))) {
                Image(nsImage:image).resizable().scaledToFit().frame(width:22,height:22)
            } else {
                Image(systemName:fallback).font(.system(size:15,weight:.medium)).foregroundStyle(KeyPortColor.chipGlyph)
            }
        }.frame(width:34,height:34)
         .background(shape.fill(KeyPortColor.chip).shadow(color:KeyPortColor.shadowContact,radius:1.5,x:0.5,y:1.5))
         .overlay(shape.strokeBorder(keyportEdge))
         .accessibilityHidden(true)
    }

    private func resourceIconButton(_ uri: String,name: String,resource: Object) -> some View {
        let provider = resource["provider"] as? String ?? ""
        let brand = resource["icon"] as? String ?? ProviderCatalog.provider(provider)?.icon
        let fallback = provider == modelProvider ? "bubble.left" : provider == "vidu" ? "video" : "link"
        let current = ResourceIconChoice.choice(resource["resourceIcon"] as? String)
        let label = L("更换 %@ 的图标",name)
        let automatic = ResourceIconChoice(id:"",name:L("自动图标"),icon:brand,symbol:fallback)
        return Button {
            iconPickerProblem = ""
            iconPickerURI = uri
        } label: {
            providerIcon((current ?? automatic).icon,fallback:(current ?? automatic).symbol)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(L("更换资源图标"))
        .accessibilityLabel(label)
        .accessibilityValue(current.map { L($0.name) } ?? automatic.name)
        .popover(isPresented:Binding(get:{ iconPickerURI == uri },set:{ if !$0 && iconPickerURI == uri { iconPickerURI = nil } }),
                 arrowEdge:.trailing) {
            VStack(alignment:.leading,spacing:12) {
                Text(L("更换资源图标")).font(.headline)
                iconChoiceButton(automatic,selected:current == nil,uri:uri)
                iconChoices(ResourceIconChoice.brands,title:L("品牌"),selected:current?.id,uri:uri)
                iconChoices(ResourceIconChoice.symbols,title:L("通用图标"),selected:current?.id,uri:uri)
                if !iconPickerProblem.isEmpty { KeyPortStatusLine(L(iconPickerProblem),tone:.failure) }
            }
            .padding(14)
            .frame(width:366)
            .disabled(savingIconURI == uri)
        }
    }

    private func iconChoices(_ choices: [ResourceIconChoice],title: String,selected: String?,uri: String) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(title).font(.caption).foregroundStyle(.inkSoft)
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:4),count:6),spacing:4) {
                ForEach(choices) { choice in
                    iconChoiceButton(choice,selected:choice.id == selected,uri:uri)
                }
            }
        }
    }

    private func iconChoiceButton(_ choice: ResourceIconChoice,selected: Bool,uri: String) -> some View {
        let title = choice.id.isEmpty ? choice.name : L(choice.name)
        return Button {
            guard savingIconURI == nil else { return }
            iconPickerProblem = ""
            savingIconURI = uri
            model.request(["action":"setResourceIcon","uri":uri,"resourceIcon":choice.id]) { result in
                savingIconURI = nil
                switch result {
                case .success:
                    if let index = model.catalog.firstIndex(where:{ $0["uri"] as? String == uri }) {
                        model.catalog[index]["resourceIcon"] = choice.id.isEmpty ? nil : choice.id
                    }
                    if iconPickerURI == uri { iconPickerURI = nil }
                    model.refresh()
                case .failure(let error):
                    let message = failure(error)["error"] as? String ?? "操作失败"
                    if iconPickerURI == uri { iconPickerProblem = message }
                    else { model.note = message }
                }
            }
        } label: {
            HStack(spacing:6) {
                providerIcon(choice.icon,fallback:choice.symbol)
                if choice.id.isEmpty { Text(title).font(.caption) }
            }
        }
        .buttonStyle(KeyPortButtonStyle(kind:.quiet,selected:selected,compact:true))
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    struct CatalogEntry: Identifiable {
        let uri: String
        let value: Object
        var id: String { uri }
    }

    /// 资源行里「测试连接」的结果。测试中没有色调；失败时文字转朱砂并抖一次。
    struct RowTest: Equatable {
        var text: String
        var tone: KeyPortTone?
        var shakes = 0
    }

    func resourceRow(_ uri: String, _ resource: Object,space: String) -> some View {
        let access = resource["access"] as? String == "localAgents"
        let needsRecovery = resource["accessNeedsRecovery"] as? Bool == true
        let unavailable = resource["access"] as? String == "unavailable"
        let address = (resource["origin"] as? String ?? "") + (resource["basePath"] as? String ?? "")
        let name = resource["displayName"] as? String ?? String(uri.dropFirst("keyport://api/".count))
        let selected = selectedResource == uri
        let copied = copiedURI == uri
        return HStack(alignment:.center,spacing:12) {
            if uri == demoURI { providerIcon(nil,fallback:"link") }
            else { resourceIconButton(uri,name:name,resource:resource) }
            VStack(alignment:.leading,spacing:4) {
                Text(name).font(.keyportHeadline).foregroundStyle(.ink).lineLimit(1)
                // 当前所在的资源，引用被门缝光照亮。
                Text(uri).font(.keyportMono).foregroundStyle(selected ? KeyPortColor.signalText : KeyPortColor.inkSoft)
                    .lineLimit(1).textSelection(.enabled)
                Text(address).font(.caption).foregroundStyle(.inkSoft).lineLimit(1).truncationMode(.middle)
                if let result = rowTest[uri] {
                    KeyPortStatusLine(L(result.text),tone:result.tone,waiting:testingRows.contains(uri))
                        .font(.caption)
                        .keyportShake(result.shakes)
                        .transition(.reveal(reduced:reduceMotion))
                }
            }
            Spacer(minLength:8)
            if uri == demoURI || needsRecovery || unavailable || access {
                resourceBadge(uri == demoURI ? L("演示资源") : needsRecovery ? L("凭证暂不可用") : unavailable ? L("暂不可用") : L("已授权"),
                              symbol:needsRecovery ? "key" : unavailable ? "exclamationmark.circle" : "checkmark.shield",
                              tone:access ? nil : needsRecovery || unavailable ? .pending : .info)
                    .transition(.swap(reduced:reduceMotion,scale:0.9))
            }
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(uri,forType:.string)
                markCopied(uri)
            } label: {
                ViewThatFits(in:.horizontal) {
                    HStack(spacing:5) {
                        copyIcon(copied)
                        ReservedText(copied ? L("已复制") : L("复制引用"),reserve:[L("复制引用"),L("已复制")])
                            .font(.caption.weight(.medium))
                    }
                    copyIcon(copied)
                }
            }.buttonStyle(KeyPortButtonStyle(selected:copied))
                .help(copied ? L("已复制") : L("复制资源引用")).accessibilityLabel(L("复制资源引用"))
            if uri != demoURI {
                Button { setResourceEditor(CatalogEntry(uri:uri,value:resource)) } label: {
                    ActionIcon("pencil",fallback:"pencil")
                }.buttonStyle(KeyPortButtonStyle(kind:.quiet,selected:selected && resourceEditorVisible))
                    .help(L("编辑资源")).accessibilityLabel(L("编辑 %@",name))
            }
            Button { actionMenuURI = uri } label: {
                    ActionIcon("ellipsis",fallback:"ellipsis.circle")
                }.buttonStyle(KeyPortButtonStyle(kind:.quiet,selected:actionMenuURI == uri))
                    .help(L("更多操作")).accessibilityLabel(L("资源选项 %@",name))
                    .popover(isPresented:Binding(get:{ actionMenuURI == uri },set:{ if !$0 { actionMenuURI = "" } }),
                             arrowEdge:.bottom) {
                        resourceActions(uri)
                    }
        }.padding(.horizontal,14).padding(.vertical,13)
            .keyportSelectionFrame(uri,in:space)
            .keyportGlow(glowingResources[uri])
            // 测试连接通过时，所在行扫过一道光。
            .keyportShine(rowTest[uri]?.tone == .success ? (rowTest[uri]?.shakes ?? 0) : -1,duration:1.0)
            .animation(KeyPortMotion.resolve(KeyPortMotion.swap,reduced:reduceMotion),value:copied)
            .animation(KeyPortMotion.resolve(KeyPortMotion.reveal,reduced:reduceMotion),value:rowTest[uri])
            .animation(KeyPortMotion.resolve(KeyPortMotion.swap,reduced:reduceMotion),value:resource["access"] as? String)
    }

    /// 资源状态。已授权的资源可以经过这扇门，用门缝光标出。
    private func resourceBadge(_ title: String,symbol: String,tone: KeyPortTone?) -> some View {
        Label(title,systemImage:symbol)
            .font(.caption.weight(.medium)).lineLimit(1)
            .foregroundStyle(tone?.color ?? KeyPortColor.signalText)
            .padding(.horizontal,7).padding(.vertical,3)
            .background((tone == nil ? KeyPortColor.wash : Color.clear),in:Capsule())
    }

    private func copyIcon(_ copied: Bool) -> some View {
        ZStack {
            ActionIcon(copied ? "check" : "copy",fallback:copied ? "checkmark" : "doc.on.doc")
                .foregroundStyle(copied ? KeyPortColor.verdigris : KeyPortColor.ink)
                .id(copied)
                .transition(.swap(reduced:reduceMotion))
        }
    }

    /// 复制后显示勾，1.6 秒后复原。连续复制时以最后一次为准。
    private func markCopied(_ uri: String) {
        copyToken += 1
        let token = copyToken
        withKeyPortAnimation(KeyPortMotion.swap,reduced:reduceMotion) { copiedURI = uri }
        DispatchQueue.main.asyncAfter(deadline:.now() + 1.6) {
            guard copyToken == token else { return }
            withKeyPortAnimation(KeyPortMotion.swap,reduced:reduceMotion) { copiedURI = "" }
        }
    }

    func setResourceEditor(_ item: CatalogEntry?) {
        guard !resourceEditorSaving else { return }
        withKeyPortAnimation(KeyPortMotion.panel,reduced:reduceMotion) {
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
                    withKeyPortAnimation(KeyPortMotion.reveal,reduced:reduceMotion) {
                        // 上一条提示（例如「已恢复资源」）已过时，只留下这次删除的横幅。
                        model.note = ""
                        undoRemoval = (uri,Date(),Date(timeIntervalSince1970:Double(deadline)))
                    }
                }
                if resourceEditor?.uri == uri { resourceEditor = nil }
                model.refresh()
            case .failure(let error):
                model.note = failure(error)["error"] as? String ?? "删除失败"
            }
        }
    }
    func resourceActions(_ uri: String) -> some View {
        VStack(alignment:.leading,spacing:1) {
            if uri != demoURI { quickAction(L("测试连接"),symbol:"bolt.horizontal.circle") {
                guard testingRows.insert(uri).inserted else { return }
                let shakes = rowTest[uri]?.shakes ?? 0
                rowTest[uri] = RowTest(text:"正在测试连接…",shakes:shakes)
                model.request(["action":"testConnection","uri":uri]) { result in
                    testingRows.remove(uri)
                    switch result {
                    case .success(let answer):
                        rowTest[uri] = RowTest(text:answer["message"] as? String ?? "连接成功",
                                               tone:answer["verified"] as? Bool == false ? .pending : .success,shakes:shakes)
                    case .failure(let error):
                        rowTest[uri] = RowTest(text:failure(error)["error"] as? String ?? "连接失败",tone:.failure,shakes:shakes + 1)
                    }
                }
            }.disabled(testingRows.contains(uri))
            }
            quickAction(L("查询用量"),symbol:"chart.bar") { showUsage(uri) }
            KeyPortDivider().padding(.vertical,3)
            quickAction(L("删除"),symbol:"trash",color:KeyPortColor.cinnabar) { retiringURI = uri; retireVisible = true }
        }.padding(6).frame(width:164)
    }
    func quickAction(_ label: String, symbol: String, color: Color = KeyPortColor.ink, action: @escaping () -> Void) -> some View {
        Button {
            actionMenuURI = ""
            action()
        } label: {
            Label(label,systemImage:symbol)
                .foregroundStyle(color)
                .frame(maxWidth:.infinity,alignment:.leading)
                .padding(.horizontal,8).padding(.vertical,6)
                .contentShape(Rectangle())
        }.buttonStyle(KeyPortButtonStyle(kind:.quiet))
    }
    func showUsage(_ uri: String) {
        navigate("用量统计")
        usageURI = uri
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
            if usesCustomURL(provider) { agentImportEntry.disabled(saving || testing) }
            panel {
                VStack(alignment:.leading,spacing:16) {
                    if let preset = ProviderCatalog.provider(provider) {
                        HStack(spacing:9) {
                            providerIcon(preset.icon,fallback:"link")
                            Text(preset.name).font(.keyportSection).foregroundStyle(.ink)
                        }
                    }
                    if usesCustomURL(provider) {
                        customFields.disabled(saving || testing)
                    } else {
                        if let preset = ProviderCatalog.provider(provider) {
                            if preset.endpoints.count > 1 {
                                formField(L("服务区域")) {
                                    KeyPortChoiceRow(values:preset.endpoints.map(\.id),selection:endpointID,spacing:6) { id in
                                        endpointID = id
                                        secret = ""
                                    } content: { id, _ in
                                        Text(preset.endpoints.first { $0.id == id }?.label ?? id)
                                    }
                                    .accessibilityElement(children:.contain).disabled(saving)
                                }
                            }
                            if let endpoint = selectedEndpoint {
                                HStack(spacing:9) {
                                    Text(endpoint.baseURL).font(.system(size:12,design:.monospaced))
                                        .foregroundStyle(.inkSoft).textSelection(.enabled).lineLimit(1)
                                        .contentTransition(.opacity)
                                    Spacer(minLength:0)
                                    if let url = URL(string:endpoint.documentation) {
                                        Link(destination:url) { ActionIcon("book-open",fallback:"book") }
                                            .help(L("打开 API 文档")).accessibilityLabel(L("打开 API 文档"))
                                    }
                                }
                            }
                        }
                        if selectedEndpoint?.auth.kind != "none" && provider != "quickchart" {
                            credentialField
                        }
                        if provider != "quickchart" {
                            AdvancedSection(expanded:$advanced) {
                                TextField(L("资源标识"),text:$slug).textFieldStyle(.roundedBorder)
                            }
                        }
                    }
                }
            }
            panel {
                VStack(alignment:.leading,spacing:5) {
                    Toggle(L("允许此 Mac 当前账户的 Agent 直接调用"),isOn:$localAccess)
                        .font(.system(size:13,weight:.semibold)).foregroundStyle(.ink)
                    Text(importScope).font(.caption).foregroundStyle(.inkSoft).fixedSize(horizontal:false,vertical:true)
                        .contentTransition(.opacity)
                        .animation(KeyPortMotion.resolve(KeyPortMotion.swap,reduced:reduceMotion),value:importScope)
                    if provider == "vidu" && localAccess {
                        Toggle(L("已核价，允许提交一次不超过 1 美元的视频"),isOn:$importQuote)
                    }
                }
            }
            if let testFeedback {
                KeyPortBanner(L(testFeedback.text),tone:testFeedback.tone).transition(.reveal(reduced:reduceMotion))
            }
            if let testModels {
                VStack(alignment:.leading,spacing:8) {
                    Text(L("模型列表 · %d 个",testModels.count)).font(.keyportHeadline).foregroundStyle(.ink)
                    DiscoveredModels(models:testModels)
                }.transition(.reveal(reduced:reduceMotion))
            }
        }.frame(maxWidth:540,alignment:.leading)
        .animation(KeyPortMotion.resolve(KeyPortMotion.reveal,reduced:reduceMotion),value:testFeedback?.text)
        .animation(KeyPortMotion.resolve(KeyPortMotion.reveal,reduced:reduceMotion),value:testModels)
        .fileImporter(isPresented:$importingOpenAPI,allowedContentTypes:[.json]) { choice in
            do {
                openAPIPreview = try readOpenAPI(choice.get(),address:origin)
                customOperations = ""
                clearTest()
            } catch { testFeedback = (failure(error)["error"] as? String ?? "无法读取 OpenAPI",.failure) }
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
        guard let message = formMessage("add") else { saveShakes += 1; return }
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
                // 面板整体滑出时，内部不再横向推回服务商列表。
                var reset = Transaction()
                reset.disablesAnimations = true
                withTransaction(reset) { choosingProvider = true }
                showCreate(false)
                model.refresh()
            case .failure(let error):
                testFeedback = (failure(error)["error"] as? String ?? "保存失败",.failure)
                saveShakes += 1
            }
        }
    }

    func testResource() {
        guard let message = formMessage("testConnection") else { testShakes += 1; return }
        let id = UUID()
        testEpoch = id
        testing = true
        testFeedback = nil
        model.request(message) { result in
            guard testEpoch == id else { return }
            testing = false
            switch result {
            case .success(let answer):
                // 地址可达但尚未确认 API 时用「待确认」的赭色，不算失败。
                testFeedback = (answer["message"] as? String ?? "连接成功",answer["verified"] as? Bool == false ? .pending : .success)
                testModels = answer["models"] as? [String]
            case .failure(let error):
                testFeedback = (failure(error)["error"] as? String ?? "连接失败",.failure)
                testModels = nil
                testShakes += 1
                if (error as? Failure)?.code == "upstream_auth" { connectionFocus = .key }
                if (error as? Failure)?.code == "upstream_transport" && usesCustomURL(provider) { connectionFocus = .address }
            }
        }
    }

    func formField<V: View>(_ title: String,@ViewBuilder field: () -> V) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(title).font(.system(size:12,weight:.semibold)).foregroundStyle(.ink).accessibilityHidden(true)
            field().controlSize(.large).accessibilityLabel(title)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }

    func panel<V: View>(@ViewBuilder content: () -> V) -> some View {
        content().frame(maxWidth:.infinity,alignment:.leading).padding(15)
            .keyportCard(radius:KeyPortShape.large-1)
    }

    func emptyState(_ heading: String,_ detail: String) -> some View {
        KeyPortEmptyState(heading,detail:detail)
    }

    func feedback(_ message: String,success: Bool?) -> some View {
        KeyPortBanner(message,tone:success.map { $0 ? .success : .failure } ?? .info)
    }

    var approvals: some View {
        VStack(alignment:.leading,spacing:12) {
            if model.pending.isEmpty && model.grants.isEmpty { emptyState(L("暂无待批请求"),"按请求授权的调用会出现在这里。") }
            ForEach(model.pending.indices,id:\.self) { index in
                let request = model.pending[index], id = request["id"] as? String ?? ""
                let running = grantOperations.contains(id)
                panel {
                    VStack(alignment:.leading,spacing:9) {
                        Text(L("等待批准")).font(.caption).foregroundStyle(.inkSoft)
                        grantInfo(request)
                        if request["operation"] as? String == "createVideo" {
                            Toggle(L("本次生成预计不超过 1 美元"),isOn:$quote)
                            Text("Vidu Q1 · 5 秒 · 1080p · 唯一一次提交").font(.caption).foregroundStyle(.inkSoft)
                        }
                        HStack {
                            Button {
                                performGrantAction("approve",id:id,quoteConfirmed:quote)
                                quote = false
                            } label: {
                                KeyPortWaitingLabel(running ? L("正在处理…") : L("批准此请求"),waiting:running)
                            }.buttonStyle(.keyportPrimary)
                            if request["kind"] as? String == "invoke",
                               ["chat","chatStream"].contains(request["operation"] as? String ?? ""),
                               let uri = request["uri"] as? String,
                               let resource = model.catalog.first(where:{ $0["uri"] as? String == uri }) {
                                Button(L("允许，但规定用量范围")) {
                                    var value = resource
                                    value["pendingID"] = id
                                    value["requestedOperation"] = request["operation"]
                                    limitedApproval = CatalogEntry(uri:uri,value:value)
                                }
                            }
                            Button(L("拒绝")) { model.send(["action":"reject","id":id]) }
                        }.disabled(running)
                    }
                }
            }
            ForEach(model.grants.indices,id:\.self) { index in
                let grant = model.grants[index], id = grant["id"] as? String ?? ""
                let running = grantOperations.contains(id)
                let recovery = grant["operation"] as? String == "createVideo"
                panel {
                    VStack(alignment:.leading,spacing:9) {
                        Text(L("固定版本授权")).font(.caption).foregroundStyle(.inkSoft)
                        grantInfo(grant)
                        if let outcome = grant["outcome"] as? Object { videoOutcome(outcome) }
                        HStack {
                            Button {
                                performGrantAction(recovery ? "recover" : "run",id:id)
                            } label: {
                                KeyPortWaitingLabel(running ? L("正在处理…") : (recovery ? L("仅查询原任务") : L("执行此版本")),
                                                   waiting:running)
                            }.disabled(running)
                            Button(L("撤销授权")) { model.send(["action":"revoke","id":id]) }
                        }
                    }
                }
            }
        }
    }

    private func performGrantAction(_ action: String,id: String,quoteConfirmed: Bool? = nil) {
        guard grantOperations.insert(id).inserted else { return }
        var request: Object = ["action":action,"id":id]
        request["quoteConfirmed"] = quoteConfirmed
        model.send(request) { _ in grantOperations.remove(id) }
    }

    var history: some View {
        CallUsageDashboard(model:model,selectedURI:$usageURI,accent:accent,operationName:operationTitle,statusName:callStatus) { entry in
            AnyView(Menu {
                Button(L("复制诊断")) { copyDiagnostics(entry) }
                if let file = entry["file"] as? String {
                    Button(L("打开产物")) { NSWorkspace.shared.open(URL(fileURLWithPath:file)) }
                }
                if let id = originalGrant(for:entry) {
                    Button(L("查询原任务")) { performGrantAction("recover",id:id) }.disabled(grantOperations.contains(id))
                }
            } label: {
                if let id = originalGrant(for:entry), grantOperations.contains(id) { KeyPortDotSpinner(size:14) }
                else { Image(systemName:"ellipsis") }
            }.menuIndicator(.hidden).fixedSize().accessibilityLabel(L("调用详情菜单")))
        }
    }

    private func callStatus(_ entry: Object) -> String {
        switch entry["taskState"] as? String {
        case "submitted": return L("已提交")
        case "created","queueing","processing": return L("处理中")
        case "success": return L("已完成")
        case "failed": return L("失败")
        default: return L(entry["status"] as? String ?? "")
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
        let detected = Model.supportedAgents.filter { id, _ in
            guard let status = model.agents[id] else { return model.agentNotes[id] != nil }
            return status.detected || status.canRemove
        }
        return VStack(alignment:.leading,spacing:14) {
            HStack {
                Text(L("本机 Agent")).font(.keyportSection).foregroundStyle(.ink).accessibilityAddTraits(.isHeader)
                Spacer()
                Button {
                    model.detectAgents()
                } label: {
                    ActionIcon("refresh-cw",fallback:"arrow.clockwise")
                }.buttonStyle(KeyPortButtonStyle(kind:.quiet))
                    .accessibilityLabel(L("重新检测 Agent")).help(L("重新检测 Agent"))
                    .disabled(!model.syncing.isEmpty)
            }
            if detected.isEmpty {
                if model.syncing.isEmpty {
                    emptyState(L("暂未检测到可直接同步的 Agent"),"也可以将 KeyPort 的安装提示词发给你的 Agent。")
                } else {
                    KeyPortWaitingLabel(L("正在检测本机 Agent…")).font(.callout).foregroundStyle(.inkSoft)
                }
            }
            ForEach(detected,id:\.0) { agent, name in
                agentRow(agent,name)
            }
            panel {
                HStack(spacing:12) {
                    Image(systemName:"terminal").font(.system(size:17)).foregroundStyle(accent)
                        .accessibilityHidden(true)
                    Text(L("没找到你想接入的 Agent？")).font(.subheadline.weight(.medium))
                    Spacer()
                    Button(L("安装提示词")) {
                        copiedAgentPrompt = false
                        showingAgentPrompt = true
                    }.buttonStyle(KeyPortButtonStyle())
                }
            }
        }.frame(maxWidth:680,alignment:.leading)
            .onAppear { model.detectAgents() }
            .sheet(isPresented:$showingAgentPrompt) { agentPromptSheet }
    }

    private func agentRow(_ agent: String,_ name: String) -> some View {
        let status = model.agents[agent]
        let busy = model.syncing.contains(agent)
        let mcpCanSync = status?.mcp == "missing"
        let canSync = status?.detected == true && status?.skill != "conflict" &&
            (status?.skill != "synced" || mcpCanSync)
        return panel {
            HStack(spacing:12) {
                VStack(alignment:.leading,spacing:4) {
                    Text(name).font(.headline)
                    if busy {
                        Text(L("正在检查或同步…")).font(.caption).foregroundStyle(.inkSoft)
                    } else if let status {
                        if !status.detected { Text(L("客户端已移除")).font(.caption).foregroundStyle(.inkSoft) }
                        Text([status.skillLabel,status.mcpLabel].compactMap { $0 }.joined(separator:" · "))
                            .font(.caption).foregroundStyle(.inkSoft)
                    }
                    if let note = model.agentNotes[agent] {
                        Text(L(note)).font(.caption).foregroundStyle(.inkSoft)
                    }
                }
                Spacer()
                if busy { KeyPortDotSpinner(size:16) }
                if let status,
                   let path = status.skill == "conflict" ? status.target :
                    ["conflict","unavailable","disabled"].contains(status.mcp) ? status.configPath : nil {
                    Button(L("查看配置")) { revealAgentConfig(path) }.disabled(busy)
                }
                if canSync {
                    Button(status?.skill == "outdated" ? L("更新") : L("同步")) {
                        model.integration("install",agent,mcpCanSync)
                    }.buttonStyle(KeyPortButtonStyle(selected:true)).disabled(busy)
                }
                if status?.canRemove == true {
                    Button(L("卸载")) { model.integration("remove",agent,true) }.disabled(busy)
                }
            }
        }
    }

    private var agentPromptSheet: some View {
        let prompt = manualAgentPrompt
        return VStack(alignment:.leading,spacing:16) {
            Text(L("接入其他 Agent")).font(.title2.weight(.semibold))
            Text("把这段提示词发给同一台 Mac 上的 Agent。").foregroundStyle(.inkSoft)
            ScrollView {
                Text(prompt).font(.callout).textSelection(.enabled)
                    .frame(maxWidth:.infinity,alignment:.leading).padding(14)
            }.keyportWell(radius:KeyPortShape.medium)
            HStack {
                Button(L("关闭")) { showingAgentPrompt = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    copiedAgentPrompt = NSPasteboard.general.setString(prompt,forType:.string)
                } label: {
                    Label(copiedAgentPrompt ? L("已复制提示词") : L("复制安装提示词"),
                          systemImage:copiedAgentPrompt ? "checkmark" : "doc.on.doc")
                }.buttonStyle(.keyportPrimary)
            }
        }.padding(22).frame(width:570,height:370)
    }

    private var manualAgentPrompt: String {
        let cli = macDir.appendingPathComponent("keyport-cli").path
        let source = assets.appendingPathComponent("SKILL.md").path
        let shellCLI = "'" + cli.replacingOccurrences(of:"'",with:"'\\''") + "'"
        return """
        请为当前运行的 Agent 接入这台 Mac 上已安装的 KeyPort，供以后通过 keyport://api/ 引用调用资源。

        1. 识别你自己的客户端和当前版本，查明用户级 Agent Skill 和本地 stdio MCP 的支持方式。优先使用客户端自己的安装工具，保留已有配置。同名 Skill 或 MCP 已存在时先核对归属，无法确认就保留并说明。
        2. 将本机文件「\(source)」安装为名为 keyport 的 Skill。把其中的 __KEYPORT_CLI__ 替换为「\(cli)」。如果客户端没有原生 Skill，但支持持久用户指令，使用相同内容。
        3. 如支持本地 stdio MCP，添加名为 keyport 的服务器。程序「\(cli)」，参数数组 ["mcp"]，无需配置令牌。仅支持终端时可使用 KeyPort CLI。
        4. 用 MCP 的 keyport_list，或从终端执行 \(shellCLI) list，做只读验收。报告实际安装结果、是否需要重开会话，或哪项客户端能力不可用。

        资源引用用于寻址，按 KeyPort 已有授权执行。凭证留在 KeyPort，接入过程无需读取钥匙串、导出 API Key 或修改授权。
        """
    }

    private func revealAgentConfig(_ path: String) {
        let config = URL(fileURLWithPath:path)
        let target = FileManager.default.fileExists(atPath:path) ? config : config.deletingLastPathComponent()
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
                testFeedback = ("请粘贴有效的操作定义 JSON 数组。",.failure)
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
            AdvancedSection(expanded:$advanced) {
                VStack(alignment:.leading,spacing:10) {
                    TextField(L("显示名称（可选）"),text:$displayName,prompt:Text((try? CustomEndpoint(origin).host) ?? L("按域名生成")))
                    TextField(L("资源标识（留空自动生成）"),text:$slug)
                    if provider == "custom" {
                        TextField(L("附加路径（可选）"),text:$path)
                        Button(L("导入 OpenAPI")) { importingOpenAPI = true }
                            .buttonStyle(.keyport)
                            .disabled((try? CustomEndpoint(origin)) == nil || !path.isEmpty)
                        if let openAPIPreview { OpenAPIPreview(value:openAPIPreview) }
                        formField(L("操作定义（可选 JSON）")) {
                            TextEditor(text:$customOperations).font(.system(.caption,design:.monospaced))
                                .frame(minHeight:52).accessibilityLabel(L("操作定义 JSON"))
                        }
                    }
                    TextField(L("API 文档链接（可选）"),text:$docs)
                    let modes = [("bearer","Bearer Token"),("header",L("自定义请求头")),("query",L("查询参数"))]
                    KeyPortChoiceRow(values:modes.map(\.0),selection:authMode,spacing:6) { mode in
                        withKeyPortAnimation(KeyPortMotion.reveal,reduced:reduceMotion) { authMode = mode }
                    } content: { mode, _ in
                        Text(modes.first { $0.0 == mode }?.1 ?? mode)
                    }
                    if authMode != "bearer" {
                        TextField(authMode == "query" ? L("参数名称") : L("请求头名称"),text:$header,
                                  prompt:Text(authMode == "query" ? "api_key" : "X-Api-Key"))
                            .transition(.reveal(reduced:reduceMotion))
                    }
                }.textFieldStyle(.roundedBorder)
            }
        }
    }
    var credentialField: some View {
        Group {
            if sharesCredentialFrom.isEmpty {
                formField(usesCustomURL(provider) ? L("API Key（可选）") : "API Key") {
                    SecureField(L("粘贴 API Key"),text:$secret).textFieldStyle(.roundedBorder)
                        .focused($connectionFocus,equals:.key)
                }
            } else {
                formField(L("凭证来源")) {
                    HStack {
                        Text(sharesCredentialFrom).font(.keyportMono).foregroundStyle(.ink).textSelection(.enabled)
                        Spacer()
                        Button(L("改用新 Token")) { sharesCredentialFrom = "" }
                            .buttonStyle(KeyPortButtonStyle(compact:true))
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
                return L("%@ · 不限次数",openAPIPreview.operations.compactMap { $0["name"] as? String }.joined(separator:"、"))
            }
            if !trimmed(customOperations).isEmpty,
               let definitions = (try? JSONSerialization.jsonObject(with:Data(customOperations.utf8))) as? [Object] {
                return L("%@ · 不限次数",definitions.compactMap { $0["name"] as? String }.joined(separator:"、"))
            }
            return "允许读取模型列表。识别为兼容端点后，允许文本对话和流式输出，不限次数。"
        }
        if provider == modelProvider || selectedEndpoint.map({ ModelWire(rawValue:$0.wireProtocol) != nil }) == true {
            return "允许调用文本对话，不限次数。可随时撤销。"
        }
        return "允许调用预设操作，不限次数。可随时撤销。"
    }
    func navigate(_ page: String) {
        usageURI = ""
        tab = page
        model.note = ""
    }
    @ViewBuilder func videoOutcome(_ outcome: Object) -> some View {
        if let reason = outcome["reason"] as? String {
            Text(reason).font(.caption)
        } else if let video = outcome["result"] as? Object, let state = video["state"] as? String {
            if state == "success", let file = video["file"] as? String {
                Button(L("在 Finder 中查看视频")) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:file)]) }
            } else {
                let labels = ["submitted":L("已提交，将自动查询"),"created":L("已创建，将自动查询"),"queueing":L("排队中，将自动查询"),"processing":L("生成中，将自动查询"),"failed":L("上游生成失败")]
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
            DisclosureGroup(L("审阅固定程序与版本")) {
                Text(p["sha256"] as? String ?? "").font(.caption.monospaced())
                Text(source).font(.body.monospaced()).textSelection(.enabled)
            }
        }
    }
}
@MainActor final class KeyPortLifecycle: NSObject, NSApplicationDelegate {
    let model = Model()
    weak var catalogWindow: NSWindow?
    private var closeObserver: NSObjectProtocol?
    let provisioning = ProvisioningPanelCoordinator()
    private var hideCatalogOnLaunch = CommandLine.arguments.contains("--keyport-provisioning")

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let icon = NSImage(contentsOf:assets.appendingPathComponent("AppIcon.icns")) {
            NSApp.applicationIconImage = icon
        }
        NSApp.appearance = DesktopSettings.shared.appearance.nativeAppearance
        DesktopSettings.shared.refreshLogin()
        model.start()
        KeyPortUpdates.shared.start()
        provisioning.inboxChanged = { [weak self] in self?.model.refresh() }
        provisioning.start()
    }
    func applicationDidBecomeActive(_ notification: Notification) {
        provisioning.cancelAttention()
        DesktopSettings.shared.refreshLogin()
        model.refresh()
        provisioning.refresh()
    }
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
        // 缩放时露出的窗口底色与画布一致，不闪白；换配色时一起换。
        KeyPortThemeStore.paint(window)
        if hideCatalogOnLaunch {
            hideCatalogOnLaunch = false
            // SwiftUI 完成场景初始展示后再隐藏目录，只保留非激活的审批面板。
            DispatchQueue.main.asyncAfter(deadline:.now() + .milliseconds(250)) {
                if !NSApp.isActive { window.orderOut(nil) }
            }
        }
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
    @ObservedObject private var settings = DesktopSettings.shared
    @ObservedObject private var locale = KeyPortLocale.shared
    private var menuLogo: Image {
        guard let image = NSImage(contentsOf:assets.appendingPathComponent("AppIcon.icns")) else { return Image(systemName:"key") }
        image.size = NSSize(width:19,height:19)
        return Image(nsImage:image)
    }
    var body: some Scene {
        Window("KeyPort",id:"catalog") {
            Content(model:lifecycle.model)
                .ignoresSafeArea(.container,edges:.top)
                .preferredColorScheme(settings.appearance.colorScheme)
                .background(CatalogWindowReader(track:lifecycle.trackWindow))
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width:990,height:625)
        MenuBarExtra { Tray(model:lifecycle.model,showProvisioning:lifecycle.provisioning.showPending).id(locale.language) } label: { menuLogo.accessibilityLabel("KeyPort") }
    }
}
struct Tray: View {
    @ObservedObject var model: Model
    let showProvisioning: () -> Void
    @Environment(\.openWindow) var openWindow
    var body: some View {
        Text(L(model.status)).onAppear { model.refresh() }
        Button(L("打开资源面板")) {
            NSApp.setActivationPolicy(.regular)
            openWindow(id:"catalog")
            NSApp.activate(ignoringOtherApps:true)
        }
        Button(L("查看资源申请"),action:showProvisioning)
        Button(L("退出前台")) { NSApplication.shared.terminate(nil) }
    }
}
