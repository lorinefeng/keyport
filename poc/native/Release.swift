import AppKit
import ServiceManagement
import SwiftUI
#if canImport(Sparkle)
import Sparkle
#endif

enum ReleaseInfo {
    static let repository = URL(string:"https://github.com/lorinefeng/keyport")!
    static let releases = repository.appendingPathComponent("releases")
    static let changelog = repository.appendingPathComponent("blob/main/CHANGELOG.md")
    static let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "0.2.0"
    static let build = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "12"
}

enum DesktopAppearance: String, CaseIterable {
    case system, light, dark
    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
    var colorScheme: ColorScheme? { self == .system ? nil : self == .dark ? .dark : .light }
    var nativeAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named:.aqua)
        case .dark: return NSAppearance(named:.darkAqua)
        }
    }
}

@MainActor final class DesktopSettings: ObservableObject {
    static let shared = DesktopSettings()
    @Published var appearance: DesktopAppearance {
        didSet {
            UserDefaults.standard.set(appearance.rawValue,forKey:"desktopAppearance")
            NSApp.appearance = appearance.nativeAppearance
        }
    }
    @Published var closeToMenuBar: Bool {
        didSet {
            UserDefaults.standard.set(closeToMenuBar,forKey:"closeToMenuBar")
            if !closeToMenuBar { NSApp.setActivationPolicy(.regular) }
        }
    }
    @Published private(set) var loginStatus = SMAppService.Status.notRegistered
    @Published private(set) var loginMessage = ""
    var startsAtLogin: Bool { loginStatus == .enabled || loginStatus == .requiresApproval }

    private init() {
        let defaults = UserDefaults.standard
        appearance = DesktopAppearance(rawValue:defaults.string(forKey:"desktopAppearance") ?? "") ?? .system
        closeToMenuBar = defaults.object(forKey:"closeToMenuBar") as? Bool ?? true
    }
    func refreshLogin() { loginStatus = SMAppService.mainApp.status }
    func setStartsAtLogin(_ enabled: Bool) {
        guard startsAtLogin != enabled else { return }
        do {
            let service = SMAppService.mainApp
            if enabled { try service.register() }
            else { try service.unregister() }
            loginMessage = ""
        } catch {
            loginMessage = "macOS 未能修改登录项，请在系统设置中核对。"
        }
        refreshLogin()
    }
}

@MainActor final class KeyPortUpdates: NSObject, ObservableObject {
    static let shared = KeyPortUpdates()
    nonisolated private static let resumeGatewayKey = "resumeGatewayAfterUpdate"
    @Published private(set) var availableVersion: String?
    @Published private(set) var checking = false
    @Published private(set) var installing = false
    @Published private(set) var message = ""
    @Published private(set) var automaticChecks = false
    @Published private(set) var enabled = false
    private(set) var terminatingForUpdate = false
    private var started = false
    private var foundNone = false

    #if canImport(Sparkle)
    private var updater: SPUUpdater?
    #endif

    func start() {
        guard !started else { return }
        started = true
        resumeGatewayIfNeeded()
        #if canImport(Sparkle)
        let bundle = Bundle.main
        guard bundle.object(forInfoDictionaryKey:"SUFeedURL") is String,
              bundle.object(forInfoDictionaryKey:"SUPublicEDKey") is String else {
            message = "此构建没有配置更新源"
            return
        }
        let driver = KeyPortUpdateDriver(hostBundle:bundle,delegate:nil)
        driver.owner = self
        let updater = SPUUpdater(hostBundle:bundle,applicationBundle:bundle,userDriver:driver,delegate:self)
        do {
            try updater.start()
            self.updater = updater
            enabled = true
            automaticChecks = updater.automaticallyChecksForUpdates
            if automaticChecks { check() }
        } catch {
            message = "无法启用更新服务"
        }
        #endif
    }

    func setAutomaticChecks(_ value: Bool) {
        #if canImport(Sparkle)
        guard let updater else { return }
        updater.automaticallyChecksForUpdates = value
        automaticChecks = updater.automaticallyChecksForUpdates
        if value { check() }
        #endif
    }

    func check() {
        #if canImport(Sparkle)
        guard let updater, updater.canCheckForUpdates, !checking, !installing else { return }
        checking = true
        foundNone = false
        message = "正在检查更新"
        updater.checkForUpdateInformation()
        #endif
    }

    func install() {
        #if canImport(Sparkle)
        guard let updater, updater.canCheckForUpdates, availableVersion != nil, !checking, !installing else { return }
        installing = true
        foundNone = false
        message = "正在下载更新"
        updater.checkForUpdates()
        #endif
    }

    func prepareGatewayAndTerminate(_ application: NSApplication) -> NSApplication.TerminateReply {
        guard terminatingForUpdate, GatewayRegistration.current == .registered else { return .terminateNow }
        DispatchQueue.global(qos:.userInitiated).async {
            let result = Result {
                _ = try rpc(["action":"prepareForUpdate"],admin:true)
                UserDefaults.standard.set(true,forKey:Self.resumeGatewayKey)
                do { try GatewayRegistration.service.unregister() }
                catch {
                    UserDefaults.standard.removeObject(forKey:Self.resumeGatewayKey)
                    _ = try? rpc(["action":"cancelUpdatePreparation"],admin:true)
                    throw error
                }
            }
            DispatchQueue.main.async {
                switch result {
                case .success: application.reply(toApplicationShouldTerminate:true)
                case .failure:
                    self.message = "网关仍在工作。调用完成后可继续更新。"
                    application.reply(toApplicationShouldTerminate:false)
                }
            }
        }
        return .terminateLater
    }

    private func resumeGatewayIfNeeded() {
        guard UserDefaults.standard.bool(forKey:Self.resumeGatewayKey) else { return }
        DispatchQueue.global(qos:.userInitiated).async {
            switch GatewayRegistration.current {
            case .notRegistered, .notDiscovered:
                do { try GatewayRegistration.service.register() }
                catch { return }
            case .registered, .requiresApproval: break
            case .notFound, .unknown: return
            }
            UserDefaults.standard.removeObject(forKey:Self.resumeGatewayKey)
        }
    }

    #if canImport(Sparkle)
    fileprivate func beginRelaunch() {
        terminatingForUpdate = true
        message = "正在重新启动"
    }
    #endif
}

#if canImport(Sparkle)
extension KeyPortUpdates: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater,didFindValidUpdate item: SUAppcastItem) {
        availableVersion = item.isInformationOnlyUpdate ? nil : item.displayVersionString
        if !installing, let availableVersion { message = "可更新至 \(availableVersion)" }
    }
    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        availableVersion = nil
        foundNone = true
        message = "已是最新版本"
    }
    func updater(_ updater: SPUUpdater,didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,error: Error?) {
        checking = false
        if error != nil && !foundNone {
            message = installing ? "更新未完成，可重试" : "暂时无法检查更新"
            terminatingForUpdate = false
            resumeGatewayIfNeeded()
        }
        if !terminatingForUpdate { installing = false }
    }
}

@MainActor private final class KeyPortUpdateDriver: SPUStandardUserDriver {
    weak var owner: KeyPortUpdates?
    override func showUpdateFound(with appcastItem: SUAppcastItem,state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        reply(owner?.installing == true && !appcastItem.isInformationOnlyUpdate ? .install : .dismiss)
    }
    @objc(showReadyToInstallAndRelaunch:)
    func readyToInstall(_ reply: @escaping (SPUUserUpdateChoice) -> Void) {
        owner?.beginRelaunch()
        reply(.install)
    }
}
#endif

@MainActor struct ReleaseSettingsView: View {
    @ObservedObject var preferences: DesktopSettings
    @ObservedObject var updates: KeyPortUpdates
    let accent: Color
    let canInstall: Bool

    var body: some View {
        VStack(alignment:.leading,spacing:23) {
            group("外观") {
                row("应用主题") {
                    Picker("应用主题",selection:$preferences.appearance) {
                        ForEach(DesktopAppearance.allCases,id:\.self) { appearance in
                            Text(appearance.title).tag(appearance)
                        }
                    }.labelsHidden().frame(width:124)
                }
            }
            group("窗口与启动") {
                row("登录时启动",detail:"打开 KeyPort 窗口。后台网关由独立的登录项管理。") {
                    Toggle("登录时启动",isOn:Binding(get:{ preferences.startsAtLogin },set:preferences.setStartsAtLogin))
                        .labelsHidden().toggleStyle(.switch)
                }
                Divider()
                row("关闭窗口时最小化到菜单栏") {
                    Toggle("关闭窗口时最小化到菜单栏",isOn:$preferences.closeToMenuBar)
                        .labelsHidden().toggleStyle(.switch)
                }
                if preferences.loginStatus == .requiresApproval {
                    Divider()
                    row("等待系统允许") {
                        Button("打开登录项设置") { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                if !preferences.loginMessage.isEmpty {
                    Divider()
                    row(preferences.loginMessage) { EmptyView() }
                }
            }
            group("软件更新") {
                row("启动时自动检查更新",detail:"发现新版本后，可在窗口左下角下载并重启应用。") {
                    Toggle("启动时自动检查更新",
                           isOn:Binding(get:{ updates.automaticChecks },set:updates.setAutomaticChecks))
                        .labelsHidden().toggleStyle(.switch).disabled(!updates.enabled)
                }
                Divider()
                row(updates.message.isEmpty ? "检查版本" : updates.message) {
                    if let version = updates.availableVersion {
                        Button("更新至 " + version,action:updates.install)
                            .disabled(updates.installing || updates.checking || !canInstall)
                    } else {
                        Button("检查更新",action:updates.check)
                            .disabled(!updates.enabled || updates.checking || updates.installing)
                    }
                }
            }
            group("关于") {
                row("KeyPort",detail:"版本 \(ReleaseInfo.version) · 构建 \(ReleaseInfo.build)") {
                    Link("GitHub 仓库",destination:ReleaseInfo.repository)
                }
                Divider()
                row("更新日志") {
                    Link("查看更新日志",destination:ReleaseInfo.changelog)
                }
            }
        }.tint(accent).frame(maxWidth:640,alignment:.leading)
            .task { preferences.refreshLogin() }
    }

    private func group<V:View>(_ title: String,@ViewBuilder content: () -> V) -> some View {
        VStack(alignment:.leading,spacing:9) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            VStack(spacing:0,content:content)
                .background(Color(nsColor:.controlBackgroundColor),in:RoundedRectangle(cornerRadius:10))
                .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(.primary.opacity(0.10)))
        }
    }

    private func row<V:View>(_ label: String,detail: String? = nil,@ViewBuilder action: () -> V) -> some View {
        HStack(spacing:16) {
            VStack(alignment:.leading,spacing:4) {
                Text(label).font(.subheadline)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            action()
        }.padding(.horizontal,14).padding(.vertical,12)
    }
}
