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
                .scaleEffect(pressed && !reduceMotion ? 0.97 : 1)
                .animation(reduceMotion ? nil : KeyPortMotion.press,value:pressed)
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
    private static func target(_ job: String) -> String { "gui/\(getuid())/" + job }
    private static var target: String { target(GatewayRegistration.jobLabel) }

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

    static func isStaleJob(_ output: String,bundleID: String,program: String = "Contents/MacOS/keyportd") -> Bool {
        let properties = output.split(separator:"\n").filter { $0.hasPrefix("\t") && !$0.hasPrefix("\t\t") }
        func contains(_ line: String) -> Bool { properties.contains { $0.trimmingCharacters(in:.whitespaces) == line } }
        return contains("managed_by = com.apple.xpc.ServiceManagement") &&
            contains("parent bundle identifier = " + bundleID) &&
            properties.contains { $0.hasPrefix("\tprogram identifier = " + program + " (") } &&
            contains("active count = 0") && contains("job state = spawn failed") &&
            contains("last exit code = 78: EX_CONFIG") && !properties.contains { $0.hasPrefix("\tpid = ") }
    }

    static func hasStaleJob() -> Bool {
        guard let id = Bundle.main.bundleIdentifier,
              let (code, output) = launchctl(["print",target]), code == 0 else { return false }
        return isStaleJob(output,bundleID:id,program:GatewayRegistration.jobProgram)
    }

    static func startRegisteredJob() {
        guard GatewayRegistration.current == .registered, let id = Bundle.main.bundleIdentifier,
              let (code, output) = launchctl(["print",target]), code == 0 else { return }
        let properties = output.split(separator:"\n").filter { $0.hasPrefix("\t") && !$0.hasPrefix("\t\t") }
        guard properties.contains("\tmanaged_by = com.apple.xpc.ServiceManagement"),
              properties.contains(Substring("\tparent bundle identifier = " + id)),
              properties.contains(where:{ $0.hasPrefix("\tprogram identifier = " + GatewayRegistration.jobProgram + " (") }),
              properties.contains("\tactive count = 0"),
              !properties.contains(where:{ $0.hasPrefix("\tpid = ") }) else { return }
        _ = launchctl(["kickstart",target])
    }

    static func refreshBundleRegistration() {
        _ = LSRegisterURL(Bundle.main.bundleURL as CFURL,true)
    }

    static func register() throws {
        refreshBundleRegistration()
        // 首次切换启动身份时，由旧任务让出原有 Mach 服务名。
        if GatewayRegistration.usesStableJob, GatewayRegistration.legacyService.status == .enabled {
            if let (code, output) = launchctl(["print",target(label)]), code == 0,
               output.split(separator:"\n").contains(where:{ $0.hasPrefix("\tpid = ") }) {
                throw Failure("旧网关仍在运行，等待原有调用完成")
            }
            try GatewayRegistration.legacyService.unregister()
        }
        try GatewayRegistration.service.register()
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
    @Published private(set) var availableVersion: String?
    @Published private(set) var checking = false
    @Published private(set) var installing = false
    @Published private(set) var message = ""
    @Published private(set) var automaticChecks = false
    @Published private(set) var enabled = false
    @Published private(set) var downloadFraction: Double?
    @Published private(set) var canCancelDownload = false
    @Published private(set) var showDownloadFeedback = false
    private(set) var terminatingForUpdate = false
    private var started = false
    private var foundNone = false
    private var resourceEditorFinished = true
    private var provisioningVisible = false
    private var editingFinished: Bool { resourceEditorFinished && !provisioningVisible }
    private var pendingRelaunch: (() -> Void)?
    private var readinessTask: Task<Void,Never>?
    private var downloadBytes: UInt64 = 0
    private var downloadTotal: UInt64 = 0
    private var cancelDownloadAction: (() -> Void)?
    private var cancelledDownload = false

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
        showDownloadFeedback = false
        cancelledDownload = false
        message = "正在检查更新"
        updater.checkForUpdateInformation()
        #endif
    }

    func install() {
        #if canImport(Sparkle)
        guard let updater, updater.canCheckForUpdates, availableVersion != nil, !checking, !installing else { return }
        installing = true
        foundNone = false
        cancelledDownload = false
        showDownloadFeedback = false
        downloadFraction = nil
        message = "正在下载更新"
        updater.checkForUpdates()
        #endif
    }

    fileprivate func beginDownload(_ cancellation: @escaping () -> Void) {
        downloadBytes = 0
        downloadTotal = 0
        downloadFraction = nil
        cancelDownloadAction = cancellation
        canCancelDownload = true
    }

    fileprivate func setDownloadLength(_ length: UInt64) {
        downloadTotal = length
        updateDownloadFraction()
    }

    fileprivate func downloadReceived(_ length: UInt64) {
        let (total, overflow) = downloadBytes.addingReportingOverflow(length)
        downloadBytes = overflow ? UInt64.max : total
        updateDownloadFraction()
    }

    private func updateDownloadFraction() {
        guard downloadTotal > 0 else { downloadFraction = nil; return }
        let fraction = min(0.99,Double(downloadBytes)/Double(downloadTotal))
        // 按百分比发布，合并网络分块带来的密集刷新。
        let displayed = floor(fraction*100)/100
        if downloadFraction != displayed { downloadFraction = displayed }
    }

    fileprivate func beginExtraction() {
        cancelDownloadAction = nil
        canCancelDownload = false
        downloadFraction = 1
        message = "正在验证并解包"
    }

    func cancelDownload() {
        guard let cancelDownloadAction else { return }
        cancelledDownload = true
        showUpdateFailure()
        cancelDownloadAction()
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
                    return
                }
                _ = try rpc(["action":"prepareForUpdate"],admin:true)
                do { try GatewayRegistration.service.unregister() }
                catch {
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
        if installing {
            message = cancelledDownload ? "下载已取消" : "更新未完成，可重试"
            showDownloadFeedback = true
            downloadFraction = nil
            canCancelDownload = false
            cancelDownloadAction = nil
        } else if !cancelledDownload {
            message = "暂时无法检查更新"
        }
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
    override func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {
        // 应用自己的更新控件已进入等待状态。
    }
    override func showUpdaterError(_ error: any Error, acknowledgement: @escaping () -> Void) {
        owner?.showUpdateFailure()
        acknowledgement()
    }
    override func showUpdateFound(with appcastItem: SUAppcastItem,state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        reply(owner?.installing == true && !appcastItem.isInformationOnlyUpdate ? .install : .dismiss)
    }
    override func showDownloadInitiated(cancellation: @escaping () -> Void) {
        owner?.beginDownload(cancellation)
    }
    override func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        owner?.setDownloadLength(expectedContentLength)
    }
    override func showDownloadDidReceiveData(ofLength length: UInt64) {
        owner?.downloadReceived(length)
    }
    override func showDownloadDidStartExtractingUpdate() {
        owner?.beginExtraction()
    }
    override func showExtractionReceivedProgress(_ progress: Double) {}
    @objc(showReadyToInstallAndRelaunch:)
    func readyToInstall(_ reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard let owner else { reply(.dismiss); return }
        owner.waitToRelaunch { reply(.install) }
    }
}
#endif

@MainActor struct UpdateDownloadControl: View {
    @ObservedObject var updates: KeyPortUpdates
    let accent: Color
    var compact = false
    @Environment(\.colorScheme) private var appearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showCompletion = false
    @State private var displayedPercent = 0

    private let height: CGFloat = 34
    private let inset: CGFloat = 3
    private let gap: CGFloat = 4
    private var keySize: CGFloat { height - 2*inset }
    private var trackColor: Color { .primary.opacity(appearance == .dark ? 0.11 : 0.07) }
    private var onAccent: Color { appearance == .dark ? .black : .white }
    private var downloadActive: Bool { updates.installing && !updates.showDownloadFeedback }
    private var downloaded: Bool { downloadActive && updates.downloadFraction == 1 }
    private var completionVisible: Bool { downloaded && showCompletion }
    private var cancelVisible: Bool { downloadActive && updates.canCancelDownload }
    private var trayWidth: CGFloat {
        if completionVisible { return compact ? 128 : 160 }
        if downloadActive { return compact ? 148 : 206 }
        return compact ? height : 116
    }

    var body: some View {
        HStack(spacing:0) {
            ZStack {
                if downloadActive {
                    downloadFace
                        .transition(.opacity.combined(with:.scale(scale:0.93)))
                } else {
                    downloadButton
                        .transition(.opacity.combined(with:.scale(scale:0.88)))
                }
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .clipShape(Capsule())
            cancelSlot
        }
        .padding(inset)
        .frame(width:trayWidth,height:height)
        .background {
            Capsule().fill(Color(nsColor:.controlBackgroundColor))
                .overlay { Capsule().strokeBorder(.primary.opacity(0.12)) }
        }
        .shadow(color:.black.opacity(appearance == .dark ? 0.30 : 0.10),radius:7,x:0,y:3)
        .animation(reduceMotion ? nil : KeyPortMotion.progress,value:downloadActive)
        .animation(reduceMotion ? nil : KeyPortMotion.progress,value:cancelVisible)
        .animation(reduceMotion ? nil : KeyPortMotion.progress,value:completionVisible)
        .font(.system(size:12,weight:.semibold))
        .task(id:downloaded) {
            showCompletion = false
            guard downloaded else { return }
            // 先让填充走完，再交给验证状态。验证和安装本身仍由 Sparkle 推进。
            if !reduceMotion { try? await Task.sleep(for:.milliseconds(260)) }
            if !Task.isCancelled { showCompletion = true }
        }
    }

    private var downloadButton: some View {
        Button(action:updates.install) {
            HStack(spacing:5) {
                Image(systemName:"arrow.down.to.line").font(.system(size:12,weight:.semibold))
                if !compact { Text("更新至 " + (updates.availableVersion ?? "")).lineLimit(1) }
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(accent,in:Capsule())
            .foregroundStyle(onAccent)
            .contentShape(Capsule())
        }
        .buttonStyle(CapsulePressStyle())
        .disabled(updates.checking || updates.installing)
        .accessibilityLabel("下载并安装更新")
        .help("下载并安装 " + (updates.availableVersion ?? "更新"))
    }

    private var cancelSlot: some View {
        Button(action:updates.cancelDownload) {
            Image(systemName:"xmark").font(.system(size:11,weight:.semibold))
                .frame(width:keySize,height:keySize)
                .background(trackColor,in:Circle()).contentShape(Circle())
        }
        .buttonStyle(CapsulePressStyle())
        .padding(.leading,gap)
        .opacity(cancelVisible ? 1 : 0)
        .scaleEffect(cancelVisible || reduceMotion ? 1 : 0.64,anchor:.leading)
        .frame(width:cancelVisible ? keySize+gap : 0,alignment:.leading)
        .clipped()
        .allowsHitTesting(cancelVisible)
        .accessibilityHidden(!cancelVisible)
        .accessibilityLabel("取消下载更新")
        .help("取消下载")
    }

    private var downloadFace: some View {
        ZStack {
            Capsule().fill(trackColor)
            if completionVisible {
                HStack(spacing:5) {
                    if updates.terminatingForUpdate { Image(systemName:"checkmark") }
                    else { KeyPortDotSpinner(size:12) }
                    Text(completionLabel).lineLimit(1)
                }
                .frame(maxWidth:.infinity,maxHeight:.infinity)
                .foregroundStyle(onAccent).background(accent,in:Capsule())
                .accessibilityLabel(updates.message)
                .help(updates.message)
                .transition(.opacity)
            } else if updates.downloadFraction != nil {
                downloadMeter
                    .transition(.opacity)
            } else {
                KeyPortWaitingLabel("准备下载")
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration:0.16),value:updates.downloadFraction != nil)
    }

    private var completionLabel: String {
        switch updates.message {
        case "更新已下载，调用完成后重启": return "等待调用完成"
        case "更新已下载，编辑结束后重启": return "等待编辑结束"
        case "正在重新启动": return "正在重启"
        default: return "正在验证"
        }
    }

    private var downloadMeter: some View {
        let fraction = updates.downloadFraction ?? 0
        return GeometryReader { geometry in
            let width = geometry.size.width
            let fill = Rectangle()
                .frame(width:width*fraction)
                .frame(width:width,alignment:.leading)
                .animation(reduceMotion ? nil : KeyPortMotion.progress,value:fraction)
            ZStack {
                fill.foregroundStyle(accent)
                Group {
                    percentage.foregroundStyle(.secondary)
                    percentage.foregroundStyle(onAccent)
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                        .mask { fill }
                }
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity)
        }
        .accessibilityRepresentation {
            ProgressView("下载进度",value:fraction)
                .accessibilityIdentifier("keyport.update.progress")
        }
        .task(id:downloaded || reduceMotion) {
            // 填充及时跟随字节进度，给滚动数字留出落定时间。
            while !Task.isCancelled && !reduceMotion {
                if let fraction = updates.downloadFraction {
                    displayedPercent = Int((fraction*100).rounded())
                }
                if downloaded { return }
                do { try await Task.sleep(for:.milliseconds(240)) } catch { return }
            }
        }
    }

    private var percentage: some View {
        let value = reduceMotion ? Int(((updates.downloadFraction ?? 0)*100).rounded()) : displayedPercent
        return HStack(spacing:0) {
            if #available(macOS 14, *), !reduceMotion {
                Text("\(value)").contentTransition(.numericText(value:Double(value)))
            } else {
                Text("\(value)")
            }
            Text("%")
        }
        .monospacedDigit().font(.system(size:13,weight:.semibold))
        .animation(reduceMotion ? nil : KeyPortMotion.press,value:value)
    }

    private struct CapsulePressStyle: ButtonStyle {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovered = false
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .overlay { Capsule().fill(.primary.opacity(hovered ? 0.07 : 0)).allowsHitTesting(false) }
                .opacity(configuration.isPressed ? 0.82 : 1)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
                .animation(reduceMotion ? nil : KeyPortMotion.press,value:configuration.isPressed)
                .animation(reduceMotion ? nil : .easeOut(duration:0.14),value:hovered)
                .onHover { hovered = $0 }
        }
    }
}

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
                row(updates.installing ? "应用更新" : updates.message.isEmpty ? "检查版本" : updates.message) {
                    if updates.installing || updates.availableVersion != nil {
                        UpdateDownloadControl(updates:updates,accent:accent)
                    } else {
                        Button(action:updates.check) {
                            KeyPortWaitingLabel(updates.checking ? "检查中…" : "检查更新",waiting:updates.checking)
                        }.disabled(!updates.enabled || updates.checking)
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
