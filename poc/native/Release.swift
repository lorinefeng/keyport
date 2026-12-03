import AppKit
import CoreServices
import ServiceManagement
import SwiftUI
#if canImport(Sparkle)
import Sparkle
#endif

struct ResourceActionStyle: ButtonStyle {
    let accent: Color
    var selected = false
    var outline = true

    func makeBody(configuration: Configuration) -> some View {
        Surface(label:configuration.label,accent:accent,selected:selected,outline:outline,pressed:configuration.isPressed)
    }

    private struct Surface<Label: View>: View {
        let label: Label
        let accent: Color
        let selected: Bool
        let outline: Bool
        let pressed: Bool
        @State private var hovered = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        var body: some View {
            let shape = RoundedRectangle(cornerRadius:8)
            label.padding(.horizontal,10).padding(.vertical,7)
                .contentShape(shape)
                .background(accent.opacity(!enabled ? 0 : pressed ? 0.19 : selected ? 0.12 : hovered ? 0.08 : 0),in:shape)
                .overlay(shape.strokeBorder(selected ? accent : .primary.opacity(outline ? 0.12 : 0)))
                .opacity(enabled ? 1 : 0.58)
                .animation(reduceMotion ? nil : .easeOut(duration:0.13),value:hovered)
                .onHover { hovered = $0 }
        }
    }
}

enum ReleaseInfo {
    static let repository = URL(string:"https://github.com/lorinefeng/keyport")!
    static let releases = repository.appendingPathComponent("releases")
    static let changelog = repository.appendingPathComponent("blob/main/CHANGELOG.md")
    static let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "0.4.3"
    static let build = Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "19"
}

// launchctl 的输出只作启动失败证据。无法确认时继续使用 ServiceManagement 和签名 XPC。
enum GatewayLaunchRepair {
    private static var target: String { "gui/\(getuid())/" + label }

    private static func launchctl(_ arguments: [String]) -> (Int32,String)? {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath:"/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus,String(decoding:data,as:UTF8.self))
    }

    static func isStaleJob(_ output: String,bundleID: String) -> Bool {
        let properties = output.split(separator:"\n").filter { $0.hasPrefix("\t") && !$0.hasPrefix("\t\t") }
        func contains(_ line: String) -> Bool { properties.contains { $0.trimmingCharacters(in:.whitespaces) == line } }
        return contains("managed_by = com.apple.xpc.ServiceManagement") &&
            contains("parent bundle identifier = " + bundleID) &&
            properties.contains { $0.hasPrefix("\tprogram identifier = Contents/MacOS/keyportd (") } &&
            contains("active count = 0") && contains("job state = spawn failed") &&
            contains("last exit code = 78: EX_CONFIG") && !properties.contains { $0.hasPrefix("\tpid = ") }
    }

    static func hasStaleJob() -> Bool {
        guard let id = Bundle.main.bundleIdentifier,
              let (code, output) = launchctl(["print",target]), code == 0 else { return false }
        return isStaleJob(output,bundleID:id)
    }

    static func startRegisteredJob() {
        guard GatewayRegistration.current == .registered, let id = Bundle.main.bundleIdentifier,
              let (code, output) = launchctl(["print",target]), code == 0 else { return }
        let properties = output.split(separator:"\n").filter { $0.hasPrefix("\t") && !$0.hasPrefix("\t\t") }
        guard properties.contains("\tmanaged_by = com.apple.xpc.ServiceManagement"),
              properties.contains(Substring("\tparent bundle identifier = " + id)),
              properties.contains(where:{ $0.hasPrefix("\tprogram identifier = Contents/MacOS/keyportd (") }),
              properties.contains("\tactive count = 0"),
              !properties.contains(where:{ $0.hasPrefix("\tpid = ") }) else { return }
        _ = launchctl(["kickstart",target])
    }

    static func refreshBundleRegistration() {
        _ = LSRegisterURL(Bundle.main.bundleURL as CFURL,true)
    }

    static func removeStaleJob() -> Bool {
        guard GatewayRegistration.current == .registered, hasStaleJob() else { return false }
        refreshBundleRegistration()
        // 核对两次，避免刚启动的进程被误卸载。
        guard GatewayRegistration.current == .registered, hasStaleJob() else { return false }
        return launchctl(["bootout",target])?.0 == 0
    }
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
    private var resourceEditorFinished = true
    private var provisioningVisible = false
    private var editingFinished: Bool { resourceEditorFinished && !provisioningVisible }
    private var pendingRelaunch: (() -> Void)?
    private var readinessTask: Task<Void,Never>?

    #if canImport(Sparkle)
    private var updater: SPUUpdater?
    #endif

    func start() {
        guard !started else { return }
        started = true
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

    func setEditingFinished(_ finished: Bool) {
        resourceEditorFinished = finished
        editingStateChanged()
    }

    func setProvisioningVisible(_ visible: Bool) {
        provisioningVisible = visible
        editingStateChanged()
    }

    private func editingStateChanged() {
        if !editingFinished && pendingRelaunch != nil { message = "更新已下载，编辑结束后重启" }
        checkRelaunchReadiness()
    }

    private func checkRelaunchReadiness() {
        guard editingFinished, pendingRelaunch != nil, readinessTask == nil else { return }
        readinessTask = Task {
            defer { readinessTask = nil }
            while editingFinished && pendingRelaunch != nil && !Task.isCancelled {
                let idle = await withCheckedContinuation { (result: CheckedContinuation<Bool,Never>) in
                    DispatchQueue.global(qos:.utility).async {
                        let registration = GatewayRegistration.current
                        let idle = registration != .registered ||
                            GatewayLaunchRepair.hasStaleJob() ||
                            ((try? rpc(["action":"updateReadiness"],admin:true))?["idle"] as? Bool == true)
                        result.resume(returning:idle)
                    }
                }
                guard editingFinished, let install = pendingRelaunch, !Task.isCancelled else { return }
                if idle {
                    pendingRelaunch = nil
                    beginRelaunch()
                    install()
                    return
                }
                message = "更新已下载，调用完成后重启"
                try? await Task.sleep(nanoseconds:1_000_000_000)
            }
        }
    }

    func prepareGatewayAndTerminate(_ application: NSApplication) -> NSApplication.TerminateReply {
        guard terminatingForUpdate, GatewayRegistration.current == .registered else { return .terminateNow }
        DispatchQueue.global(qos:.userInitiated).async {
            let result = Result {
                if GatewayLaunchRepair.removeStaleJob() {
                    UserDefaults.standard.set(true,forKey:Self.resumeGatewayKey)
                    return
                }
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
                    self.terminatingForUpdate = false
                    self.message = "网关仍在工作。调用完成后可继续更新。"
                    application.reply(toApplicationShouldTerminate:false)
                }
            }
        }
        return .terminateLater
    }

    func gatewayDidConnect() {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey:Self.resumeGatewayKey) { defaults.removeObject(forKey:Self.resumeGatewayKey) }
    }

    fileprivate func beginRelaunch() {
        terminatingForUpdate = true
        message = "正在重新启动"
    }

    fileprivate func waitToRelaunch(_ install: @escaping () -> Void) {
        pendingRelaunch = install
        if !editingFinished { message = "更新已下载，编辑结束后重启" }
        checkRelaunchReadiness()
    }

    fileprivate func showUpdateFailure() {
        message = installing ? "更新未完成，可重试" : "暂时无法检查更新"
    }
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
            showUpdateFailure()
            terminatingForUpdate = false
            readinessTask?.cancel()
            pendingRelaunch = nil
        }
        if !terminatingForUpdate { installing = false }
    }
}

@MainActor private final class KeyPortUpdateDriver: SPUStandardUserDriver {
    weak var owner: KeyPortUpdates?
    override func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        owner?.showUpdateFailure()
        acknowledgement()
    }
    override func showUpdateFound(with appcastItem: SUAppcastItem,state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        reply(owner?.installing == true && !appcastItem.isInformationOnlyUpdate ? .install : .dismiss)
    }
    @objc(showReadyToInstallAndRelaunch:)
    func readyToInstall(_ reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard let owner else { reply(.dismiss); return }
        owner.waitToRelaunch { reply(.install) }
    }
}
#endif

@MainActor struct ReleaseSettingsView: View {
    @ObservedObject var preferences: DesktopSettings
    @ObservedObject var updates: KeyPortUpdates
    let accent: Color
    let exportDiagnostics: () -> Void

    var body: some View {
        VStack(alignment:.leading,spacing:23) {
            group("外观") {
                HStack(spacing:10) {
                    ForEach([DesktopAppearance.light,.dark,.system],id:\.self) { appearance in
                        let selected = preferences.appearance == appearance
                        Button {
                            preferences.appearance = appearance
                        } label: {
                            VStack(alignment:.leading,spacing:9) {
                                themePreview(appearance)
                                Text(appearance.title).font(.callout.weight(.medium))
                            }.frame(maxWidth:.infinity,alignment:.leading)
                        }
                        .buttonStyle(ResourceActionStyle(accent:accent,selected:selected))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }.padding(12).accessibilityElement(children:.contain).accessibilityLabel("应用主题")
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
                            .disabled(updates.installing || updates.checking)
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
                Divider()
                row("连接与调用故障",detail:"包含版本、出错环节和脱敏回执。") {
                    Button("导出诊断…",action:exportDiagnostics)
                }
            }
            group("本机历史") {
                row("调用明细保留 \(detailedHistoryDays) 天",detail:"到期后保留额度汇总与调用去重记录。待确认请求可继续核对。") {
                    EmptyView()
                }
                Divider()
                row("审批有效期",detail:"资源接入申请 15 分钟，单次调用申请 24 小时。") {
                    EmptyView()
                }
            }
        }.tint(accent).frame(maxWidth:640,alignment:.leading)
            .task { preferences.refreshLogin() }
    }

    private func themePreview(_ appearance: DesktopAppearance) -> some View {
        HStack(spacing:0) {
            switch appearance {
            case .light: themeSample(dark:false)
            case .dark: themeSample(dark:true)
            case .system: themeSample(dark:false); themeSample(dark:true)
            }
        }.frame(height:32)
            .clipShape(RoundedRectangle(cornerRadius:5))
            .overlay(RoundedRectangle(cornerRadius:5).strokeBorder(.primary.opacity(0.18)))
            .accessibilityHidden(true)
    }

    private func themeSample(dark: Bool) -> some View {
        HStack(alignment:.top,spacing:5) {
            RoundedRectangle(cornerRadius:2).fill(dark ? .white.opacity(0.16) : .black.opacity(0.12))
                .frame(width:11)
            VStack(alignment:.leading,spacing:4) {
                Capsule().fill(dark ? .white.opacity(0.58) : .black.opacity(0.48)).frame(width:20,height:3)
                Capsule().fill(accent.opacity(0.54)).frame(height:3)
            }.frame(maxWidth:.infinity,alignment:.leading)
        }.padding(6).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .background(dark ? Color(white:0.14) : Color(white:0.95))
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
