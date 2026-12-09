import SwiftUI
import AppKit
import LocalAuthentication
import os

@MainActor final class ProvisioningPanelCoordinator: NSObject, ObservableObject, NSWindowDelegate {
    @Published private(set) var saving = false
    @Published private(set) var problem = ""
    @Published private(set) var credentialSources = [Object]()
    private var currentTicket: String?
    private var panel: NSPanel?
    private var observer: NSObjectProtocol?
    private var polling: Timer?
    private var fetching = false
    private var refreshRequested = false
    private var startupUntil = Date.distantPast
    private var approvalIDs = Set<String>()
    private var attentionRequest: Int?
    var inboxChanged: (() -> Void)?

    func cancelAttention() {
        if let attentionRequest {
            NSApp.cancelUserAttentionRequest(attentionRequest)
            self.attentionRequest = nil
            Logger(subsystem:label,category:"approval-attention").info("Cancelled Dock attention request")
        }
    }

    private func updateInbox(_ ids: Set<String>) {
        let incoming = ids.subtracting(approvalIDs)
        if ids != approvalIDs { inboxChanged?() }
        approvalIDs = ids
        if ids.isEmpty { cancelAttention() }
        let canBounce = !NSApp.isActive && NSApp.activationPolicy() == .regular
        if !incoming.isEmpty, !canBounce {
            Logger(subsystem:label,category:"approval-attention").info("Approval arrived without a background Dock tile")
        }
        if !incoming.isEmpty, attentionRequest == nil, canBounce {
            let request = NSApp.requestUserAttention(.criticalRequest)
            attentionRequest = request
            Logger(subsystem:label,category:"approval-attention").info("Requested Dock attention: \(request,privacy:.public)")
        }
    }

    func start() {
        guard observer == nil else { return }
        observer = DistributedNotificationCenter.default().addObserver(forName:provisionNotification,object:nil,queue:.main) {
            [weak self] _ in Task { @MainActor in self?.refresh() }
        }
        startupUntil = Date().addingTimeInterval(12)
        polling = Timer.scheduledTimer(withTimeInterval:2,repeats:true) { [weak self] _ in
            Task { @MainActor in
                if let self, self.panel != nil || !self.approvalIDs.isEmpty || Date() < self.startupUntil ||
                    (!NSApp.isActive && NSApp.activationPolicy() == .regular) { self.refresh() }
            }
        }
        refresh()
    }

    func refresh() {
        guard !saving, !KeyPortUpdates.shared.terminatingForUpdate else { return }
        guard !fetching else { refreshRequested = true; return }
        fetching = true
        send(["action":"provisionQueue"]) { result in
            self.fetching = false
            if case .success(let response) = result, !self.saving, !KeyPortUpdates.shared.terminatingForUpdate {
                self.updateInbox(Set(response["approvalIDs"] as? [String] ?? []))
                let draft = response["draft"] as? Object
                let ticket = draft?["ticket"] as? String
                let sources = draft?["credentialSources"] as? [Object] ?? []
                if ticket != self.currentTicket {
                    self.dismiss()
                    if let ticket, let draft { self.present(draft,ticket:ticket,sources:sources) }
                } else if sources.map({ $0["revision"] as? String }) != self.credentialSources.map({ $0["revision"] as? String }) {
                    self.credentialSources = sources
                }
            }
            if self.refreshRequested {
                self.refreshRequested = false
                self.refresh()
            }
        }
    }

    func showPending() {
        refresh()
        panel?.orderFrontRegardless()
    }

    private func present(_ draft: Object,ticket: String,sources: [Object]) {
        guard let manifest = draft["manifest"] as? Object,
              let revision = draft["hash"] as? String else { return }
        currentTicket = ticket
        credentialSources = sources
        problem = ""
        let operationCount = (manifest["operations"] as? [Object])?.count ?? 1
        let height = CGFloat(350 + min(operationCount,4) * 38)
        let panel = NSPanel(contentRect:NSRect(x:0,y:0,width:490,height:height),
                            styleMask:[.titled,.closable,.nonactivatingPanel,.fullSizeContentView],
                            backing:.buffered,defer:false)
        panel.title = L("接入 API 资源")
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.contentView = NSHostingView(rootView:ProvisioningForm(
            coordinator:self,manifest:manifest,revision:revision,ticket:ticket,height:height))
        panel.center()
        self.panel = panel
        KeyPortUpdates.shared.setProvisioningVisible(true)
        panel.orderFrontRegardless()
    }

    private func dismiss() {
        panel?.orderOut(nil)
        panel?.delegate = nil
        panel?.close()
        panel = nil
        currentTicket = nil
        saving = false
        problem = ""
        KeyPortUpdates.shared.setProvisioningVisible(false)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if let currentTicket { cancel(currentTicket) }
        return false
    }

    func approve(_ ticket: String,revision: String,operations: [String],secret: String,source: Object?) {
        var message: Object = ["action":"provisionApprove","ticket":ticket,"revision":revision,"operations":operations]
        guard let source else {
            message["secret"] = secret
            complete(message)
            return
        }
        guard !saving, currentTicket == ticket,
              let uri = source["uri"] as? String, let fingerprint = source["revision"] as? String else { return }
        message["credentialSource"] = uri
        message["credentialRevision"] = fingerprint
        saving = true
        problem = ""
        Task { @MainActor in
            let context = LAContext()
            defer { context.invalidate() }
            do {
                let verified = try await context.evaluatePolicy(.deviceOwnerAuthentication,
                    localizedReason:L("验证身份，允许 KeyPort 为此资源复用已保存的 API Key"))
                guard verified else {
                    saving = false
                    problem = "身份验证未完成，可再次确认。"
                    return
                }
                saving = false
                complete(message)
            } catch {
                saving = false
                problem = "身份验证未完成，可再次确认。"
            }
        }
    }

    func cancel(_ ticket: String) {
        complete(["action":"provisionCancel","ticket":ticket])
    }

    private func complete(_ message: Object) {
        guard !saving, message["ticket"] as? String == currentTicket else { return }
        saving = true
        problem = ""
        send(message) { result in
            self.saving = false
            switch result {
            case .failure(let error):
                self.problem = failure(error)["error"] as? String ?? "操作失败"
                self.refresh()
            case .success:
                self.dismiss()
                self.refresh()
            }
        }
    }

    private func send(_ message: Object,done: @escaping @MainActor (Result<Object,Error>) -> Void) {
        DispatchQueue.global(qos:.userInitiated).async {
            let result = Result { try rpc(message,admin:true) }
            DispatchQueue.main.async { done(result) }
        }
    }
}

private struct ProvisioningForm: View {
    @ObservedObject var coordinator: ProvisioningPanelCoordinator
    let manifest: Object
    let revision: String
    let ticket: String
    let height: CGFloat
    @State private var secret = ""
    @State private var sourceURI: String?
    @State private var useNewKey: Bool
    @ObservedObject private var settings = DesktopSettings.shared
    @ObservedObject private var locale = KeyPortLocale.shared

    init(coordinator: ProvisioningPanelCoordinator,manifest: Object,revision: String,ticket: String,height: CGFloat) {
        self.coordinator = coordinator
        self.manifest = manifest
        self.revision = revision
        self.ticket = ticket
        self.height = height
        let sources = coordinator.credentialSources
        _sourceURI = State(initialValue:sources.count == 1 ? sources.first?["uri"] as? String : nil)
        _useNewKey = State(initialValue:false)
    }

    private var needsKey: Bool { (manifest["authentication"] as? Object)?["type"] as? String != "none" }
    private var operations: [Object] { manifest["operations"] as? [Object] ?? [] }
    private var baseURL: String { manifest["baseURL"] as? String ?? "" }
    private var sources: [Object] { coordinator.credentialSources }
    private var enteringKey: Bool { useNewKey || sources.isEmpty }
    private var selectedSource: Object? {
        guard !useNewKey, let sourceURI else { return nil }
        return sources.first { $0["uri"] as? String == sourceURI }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            VStack(alignment:.leading,spacing:5) {
                Text(L("接入 API 资源")).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text(manifest["name"] as? String ?? "").font(.headline)
                Text(baseURL).font(.system(.callout,design:.monospaced)).foregroundStyle(.inkSoft).textSelection(.enabled)
                if baseURL.hasPrefix("http://") {
                    Text("此地址使用未加密的 HTTP。").font(.caption).foregroundStyle(.inkSoft)
                }
            }.padding(.top,40).padding(.bottom,16).padding(.horizontal,24)
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
                    Text(L("Agent 发现的操作")).font(.headline)
                    ForEach(operations.indices,id:\.self) { index in
                        let operation = operations[index]
                        let name = operation["name"] as? String ?? ""
                        VStack(alignment:.leading,spacing:3) {
                            Text(name)
                            Text((operation["method"] as? String ?? "") + " " + baseURL + (operation["path"] as? String ?? ""))
                                .font(.system(.caption,design:.monospaced)).foregroundStyle(.inkSoft)
                                .textSelection(.enabled)
                        }
                    }
                    Text("Agent 可以在此地址下补充接口。服务商可能计费，授权可在资源编辑页调整。")
                        .font(.caption).foregroundStyle(.inkSoft)
                }.padding(.horizontal,24).padding(.vertical,14).frame(maxWidth:.infinity,alignment:.leading)
            }.disabled(coordinator.saving)
            Divider()
            VStack(alignment:.leading,spacing:9) {
                if needsKey && !sources.isEmpty {
                    if useNewKey {
                        Button(L("改用已保存的凭证")) { useNewKey = false; secret = "" }
                            .buttonStyle(.plain).disabled(coordinator.saving)
                    } else {
                        if sources.count == 1, let name = selectedSource?["name"] as? String {
                            Label(L("复用「%@」的 API Key",name),systemImage:"key")
                                .font(.callout)
                        } else {
                            Picker(L("复用已保存的凭证"),selection:$sourceURI) {
                                Text(L("请选择来源")).tag(nil as String?)
                                ForEach(sources.indices,id:\.self) { index in
                                    let source = sources[index]
                                    Text(source["name"] as? String ?? "").tag(source["uri"] as? String)
                                }
                            }.disabled(coordinator.saving)
                        }
                        Button(L("使用另一个 API Key")) { useNewKey = true }
                            .buttonStyle(.plain).disabled(coordinator.saving)
                    }
                }
                if needsKey && enteringKey {
                    SecureField(L("填入 API Key"),text:$secret).textFieldStyle(.roundedBorder)
                        .accessibilityLabel("API Key").disabled(coordinator.saving)
                    Text("API Key 仅保存在本机钥匙串。").font(.caption).foregroundStyle(.inkSoft)
                }
                if !coordinator.problem.isEmpty {
                    Label(L(coordinator.problem),systemImage:"exclamationmark.circle").font(.callout).foregroundStyle(.red)
                }
                HStack {
                    Spacer()
                    Button(L("取消申请")) { coordinator.cancel(ticket) }.keyboardShortcut(.cancelAction).disabled(coordinator.saving)
                    Button {
                        coordinator.approve(ticket,revision:revision,operations:operations.compactMap { $0["name"] as? String },
                                            secret:secret,source:selectedSource)
                        secret = ""
                    } label: {
                        KeyPortWaitingLabel(coordinator.saving ? L("正在确认…") : selectedSource == nil ? L("连接并授权") : L("验证身份并授权"),
                                            waiting:coordinator.saving)
                    }.buttonStyle(.keyportPrimary)
                        .keyboardShortcut(.defaultAction)
                        .disabled(coordinator.saving || operations.isEmpty ||
                                  (needsKey && (enteringKey ? trimmed(secret).isEmpty : selectedSource == nil)))
                }
            }.padding(24)
        }.frame(width:490,height:height)
            .id(locale.language)
            .preferredColorScheme(settings.appearance.colorScheme)
            .onChange(of:sources.compactMap { $0["uri"] as? String }) { available in
                if available.count == 1 { sourceURI = available.first }
                else if let sourceURI, !available.contains(sourceURI) { self.sourceURI = nil }
            }
    }
}
