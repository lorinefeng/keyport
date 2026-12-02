import SwiftUI
import AppKit

@MainActor final class ProvisioningPanelCoordinator: NSObject, ObservableObject, NSWindowDelegate {
    @Published private(set) var saving = false
    @Published private(set) var problem = ""
    private var currentTicket: String?
    private var panel: NSPanel?
    private var observer: NSObjectProtocol?
    private var polling: Timer?
    private var fetching = false
    private var refreshRequested = false
    private var startupUntil = Date.distantPast

    func start() {
        guard observer == nil else { return }
        observer = DistributedNotificationCenter.default().addObserver(forName:provisionNotification,object:nil,queue:.main) {
            [weak self] _ in Task { @MainActor in self?.refresh() }
        }
        startupUntil = Date().addingTimeInterval(12)
        polling = Timer.scheduledTimer(withTimeInterval:2,repeats:true) { [weak self] _ in
            Task { @MainActor in
                if let self, self.panel != nil || Date() < self.startupUntil { self.refresh() }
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
                let draft = response["draft"] as? Object
                let ticket = draft?["ticket"] as? String
                if ticket != self.currentTicket {
                    self.dismiss()
                    if let ticket, let draft { self.present(draft,ticket:ticket) }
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

    private func present(_ draft: Object,ticket: String) {
        guard let manifest = draft["manifest"] as? Object,
              let revision = draft["hash"] as? String else { return }
        currentTicket = ticket
        problem = ""
        let operationCount = (manifest["operations"] as? [Object])?.count ?? 1
        let height = CGFloat(350 + min(operationCount,4) * 38)
        let panel = NSPanel(contentRect:NSRect(x:0,y:0,width:490,height:height),
                            styleMask:[.titled,.closable,.nonactivatingPanel,.fullSizeContentView],
                            backing:.buffered,defer:false)
        panel.title = "接入 API 资源"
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

    func approve(_ ticket: String,revision: String,operations: [String],secret: String) {
        complete(["action":"provisionApprove","ticket":ticket,"revision":revision,"operations":operations,"secret":secret])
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
            case .failure(let error): self.problem = failure(error)["error"] as? String ?? "操作失败"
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
    @State private var selected: Set<String>
    @ObservedObject private var settings = DesktopSettings.shared

    init(coordinator: ProvisioningPanelCoordinator,manifest: Object,revision: String,ticket: String,height: CGFloat) {
        self.coordinator = coordinator
        self.manifest = manifest
        self.revision = revision
        self.ticket = ticket
        self.height = height
        _selected = State(initialValue:Set((manifest["operations"] as? [Object] ?? []).compactMap { $0["name"] as? String }))
    }

    private var needsKey: Bool { (manifest["authentication"] as? Object)?["type"] as? String != "none" }
    private var operations: [Object] { manifest["operations"] as? [Object] ?? [] }
    private var baseURL: String { manifest["baseURL"] as? String ?? "" }

    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            VStack(alignment:.leading,spacing:5) {
                Text("接入 API 资源").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text(manifest["name"] as? String ?? "").font(.headline)
                Text(baseURL).font(.system(.callout,design:.monospaced)).foregroundStyle(.secondary).textSelection(.enabled)
                if baseURL.hasPrefix("http://") {
                    Text("此地址使用未加密的 HTTP。").font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.top,40).padding(.bottom,16).padding(.horizontal,24)
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
                    Text("允许调用的操作").font(.headline)
                    ForEach(operations.indices,id:\.self) { index in
                        let operation = operations[index]
                        let name = operation["name"] as? String ?? ""
                        Toggle(isOn:Binding(get:{ selected.contains(name) },
                                            set:{ if $0 { selected.insert(name) } else { selected.remove(name) } })) {
                            VStack(alignment:.leading,spacing:3) {
                                Text(name)
                                Text((operation["method"] as? String ?? "") + " " + baseURL + (operation["path"] as? String ?? ""))
                                    .font(.system(.caption,design:.monospaced)).foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    Text("授权后，此 Mac 当前登录账户可持续调用所选操作，每项每天最多 120 次。服务商可能计费，可随时撤销授权。")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(.horizontal,24).padding(.vertical,14).frame(maxWidth:.infinity,alignment:.leading)
            }.disabled(coordinator.saving)
            Divider()
            VStack(alignment:.leading,spacing:9) {
                if needsKey {
                    SecureField("填入 API Key",text:$secret).textFieldStyle(.roundedBorder)
                        .accessibilityLabel("API Key").disabled(coordinator.saving)
                    Text("API Key 仅保存在本机钥匙串。").font(.caption).foregroundStyle(.secondary)
                }
                if !coordinator.problem.isEmpty {
                    Label(coordinator.problem,systemImage:"exclamationmark.circle").font(.callout).foregroundStyle(.red)
                }
                HStack {
                    Spacer()
                    Button("取消申请") { coordinator.cancel(ticket) }.keyboardShortcut(.cancelAction).disabled(coordinator.saving)
                    Button(coordinator.saving ? "正在保存…" : "连接并授权") {
                        coordinator.approve(ticket,revision:revision,operations:selected.sorted(),secret:secret)
                        secret = ""
                    }.buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(coordinator.saving || selected.isEmpty || (needsKey && trimmed(secret).isEmpty))
                }
            }.padding(24)
        }.frame(width:490,height:height)
            .preferredColorScheme(settings.appearance.colorScheme)
    }
}
