import AppKit
import CoreServices
import ServiceManagement
import SwiftUI
#if canImport(Sparkle)
import Sparkle
#endif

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
                throw Failure(L("旧网关仍在运行，等待原有调用完成"))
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
        case .system: return L("跟随系统")
        case .light: return L("浅色")
        case .dark: return L("深色")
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
            if oldValue != appearance { KeyPortThemeFade.prepare() }
            NSApp.appearance = appearance.nativeAppearance
        }
    }
    /// 浅色外观下使用的配色。深色外观固定为机械主题。
    @Published var lightTheme: KeyPortLightTheme {
        didSet {
            UserDefaults.standard.set(lightTheme.rawValue,forKey:KeyPortLightTheme.defaultsKey)
            guard oldValue != lightTheme else { return }
            if !showsDarkRoom { KeyPortThemeFade.prepare() }
            KeyPortThemeStore.apply(lightTheme.spec)
        }
    }
    /// 当前窗口实际显示的是深色房间。
    var showsDarkRoom: Bool {
        (NSApp.appearance ?? NSApp.effectiveAppearance).bestMatch(from:[.aqua,.darkAqua]) == .darkAqua
    }
    /// 选一间房间并立刻看到它：浅色配色在深色外观下会切回浅色，机械主题会切到深色。
    func enter(_ room: KeyPortLightTheme?) {
        guard let room else {
            if !showsDarkRoom { appearance = .dark }
            return
        }
        if showsDarkRoom {
            // 先换数据，切回浅色外观时一次重画。
            KeyPortThemeStore.apply(room.spec,refresh:false)
            lightTheme = room
            appearance = .light
        } else {
            lightTheme = room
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
        lightTheme = KeyPortLightTheme.stored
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
    @ReducedMotion private var reduceMotion
    @State private var showCompletion = false
    @State private var displayedPercent = 0
    @State private var failures = 0

    private let height: CGFloat = 34
    private let inset: CGFloat = 3
    private let gap: CGFloat = 4
    private var keySize: CGFloat { height - 2*inset }
    // 填充用主按钮色，经过数字时数字由次墨翻成主按钮的文字色。
    private var trackColor: Color { KeyPortColor.sunken }
    private var fillColor: Color { KeyPortColor.primary }
    private var onAccent: Color { KeyPortColor.onPrimary }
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
                    // 完成、取消或失败时，填充向起点回落，再交还给下载键。
                    downloadFace
                        .transition(reduceMotion ? .opacity : .asymmetric(
                            insertion:.opacity.combined(with:.scale(scale:0.93)),
                            removal:.keyportDrain.combined(with:.opacity)))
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
            Capsule().fill(KeyPortColor.raised)
                .overlay { Capsule().strokeBorder(keyportEdge) }
        }
        .shadow(color:KeyPortColor.shadowContact,radius:1.5,x:0,y:1)
        .shadow(color:KeyPortColor.shadowKey,radius:10,x:2,y:5)
        .keyportShake(failures)
        .animation(reduceMotion ? nil : KeyPortMotion.panel,value:downloadActive)
        .animation(reduceMotion ? nil : KeyPortMotion.panel,value:cancelVisible)
        .animation(reduceMotion ? nil : KeyPortMotion.panel,value:completionVisible)
        .font(.system(size:12,weight:.semibold))
        .onChange(of:updates.showDownloadFeedback) { failed in
            // 下载失败时填充回落，托盘抖一次。取消不算失败。
            if failed && updates.message != "下载已取消" { failures += 1 }
        }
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
                if !compact { Text(L("更新至 %@",updates.availableVersion ?? "")).lineLimit(1) }
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .background(fillColor,in:Capsule())
            .foregroundStyle(onAccent)
            .contentShape(Capsule())
        }
        .buttonStyle(CapsulePressStyle())
        .disabled(updates.checking || updates.installing)
        .accessibilityLabel(L("下载并安装更新"))
        .help(L("下载并安装 %@",updates.availableVersion ?? L("更新")))
    }

    private var cancelSlot: some View {
        Button(action:updates.cancelDownload) {
            Image(systemName:"xmark").font(.system(size:11,weight:.semibold))
                .foregroundStyle(.ink)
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
        .accessibilityLabel(L("取消下载更新"))
        .help(L("取消下载"))
    }

    private var downloadFace: some View {
        ZStack {
            Capsule().fill(trackColor)
            if completionVisible {
                HStack(spacing:5) {
                    ZStack {
                        if updates.terminatingForUpdate {
                            Image(systemName:"checkmark").transition(.swap(reduced:reduceMotion,scale:0.4))
                        } else {
                            KeyPortDotSpinner(size:12,inverted:true).transition(.swap(reduced:reduceMotion,scale:0.5))
                        }
                    }
                    .frame(width:12,height:12)
                    .animation(KeyPortMotion.resolve(KeyPortMotion.settle,reduced:reduceMotion),value:updates.terminatingForUpdate)
                    Text(completionLabel).lineLimit(1).contentTransition(.opacity)
                        .animation(KeyPortMotion.resolve(KeyPortMotion.swap,reduced:reduceMotion),value:completionLabel)
                }
                .frame(maxWidth:.infinity,maxHeight:.infinity)
                .foregroundStyle(onAccent).background(fillColor,in:Capsule())
                .accessibilityLabel(L(updates.message))
                .help(L(updates.message))
                .transition(.opacity)
            } else if updates.downloadFraction != nil {
                downloadMeter
                    .transition(.opacity)
            } else {
                KeyPortWaitingLabel(L("准备下载"))
                    .foregroundStyle(.inkSoft)
                    .transition(.opacity)
            }
        }
        .animation(KeyPortMotion.resolve(KeyPortMotion.swap,reduced:reduceMotion),value:updates.downloadFraction != nil)
    }

    private var completionLabel: String {
        switch updates.message {
        case "更新已下载，调用完成后重启": return L("等待调用完成")
        case "更新已下载，编辑结束后重启": return L("等待编辑结束")
        case "正在重新启动": return L("正在重启")
        default: return L("正在验证")
        }
    }

    private var downloadMeter: some View {
        let fraction = updates.downloadFraction ?? 0
        return GeometryReader { geometry in
            let width = geometry.size.width
            let fill = Rectangle()
                .frame(width:width*fraction)
                .frame(width:width,alignment:.leading)
                .animation(reduceMotion ? nil : KeyPortMotion.follow,value:fraction)
            ZStack {
                fill.foregroundStyle(fillColor)
                // 填充前沿的门缝光。
                Rectangle().fill(LinearGradient(colors:[KeyPortColor.bevel.opacity(0),KeyPortColor.bevel.opacity(0.9)],
                                                startPoint:.leading,endPoint:.trailing))
                    .frame(width:10)
                    .offset(x:width*fraction - 10)
                    .frame(width:width,alignment:.leading)
                    .opacity(fraction > 0.02 && fraction < 1 ? 1 : 0)
                    .animation(reduceMotion ? nil : KeyPortMotion.follow,value:fraction)
                    .allowsHitTesting(false)
                Group {
                    percentage.foregroundStyle(.inkSoft)
                    percentage.foregroundStyle(onAccent)
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                        .mask { fill }
                }
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity)
        }
        .accessibilityRepresentation {
            ProgressView(L("下载进度"),value:fraction)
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
        .animation(reduceMotion ? nil : KeyPortMotion.swap,value:value)
    }

    private struct CapsulePressStyle: ButtonStyle {
        @ReducedMotion private var reduceMotion
        @State private var hovered = false
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .overlay { Capsule().fill(Color.white.opacity(hovered ? 0.16 : 0)).allowsHitTesting(false) }
                .opacity(configuration.isPressed ? 0.82 : 1)
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.94 : 1)
                .animation(reduceMotion ? nil : KeyPortMotion.tap,value:configuration.isPressed)
                .animation(reduceMotion ? nil : KeyPortMotion.hover,value:hovered)
                .onHover { hovered = $0 }
        }
    }
}

@MainActor struct ReleaseSettingsView: View {
    @ObservedObject var preferences: DesktopSettings
    @ObservedObject var updates: KeyPortUpdates
    let accent: Color
    let exportDiagnostics: () -> Void
    @ReducedMotion private var reduceMotion
    @ObservedObject private var locale = KeyPortLocale.shared

    var body: some View {
        VStack(alignment:.leading,spacing:24) {
            VStack(alignment:.leading,spacing:10) {
                Text(L("外观")).font(.keyportSection).foregroundStyle(.ink).accessibilityAddTraits(.isHeader)
                // 配色样张直接摆在桌面上：每间房三块瓷片，选中的那块被拿起来。
                LazyVGrid(columns:[GridItem(.adaptive(minimum:118),spacing:12)],spacing:14) {
                    ForEach(KeyPortLightTheme.allCases) { room in
                        RoomTile(spec:room.spec,title:room.title,mood:room.mood,
                                 selected:!preferences.showsDarkRoom && preferences.lightTheme == room) {
                            preferences.enter(room)
                        }
                        .accessibilityLabel(L("%@ 配色",room.title))
                    }
                    RoomTile(spec:.machine,title:L("机械"),mood:L("精密 · 克制 · 锋利"),
                             selected:preferences.showsDarkRoom) {
                        preferences.enter(nil)
                    }
                    .accessibilityLabel(L("机械 配色"))
                }
                HStack(spacing:16) {
                    VStack(alignment:.leading,spacing:4) {
                        Text(L("外观模式")).font(.subheadline).foregroundStyle(.ink)
                        Text("深色外观固定使用机械配色。").font(.caption).foregroundStyle(.inkSoft)
                    }
                    Spacer()
                    KeyPortChoiceRow(values:[DesktopAppearance.light,.dark,.system],selection:preferences.appearance,
                                     spacing:2,inset:EdgeInsets(top:5,leading:12,bottom:5,trailing:12)) { appearance in
                        preferences.appearance = appearance
                    } content: { appearance, _ in
                        Text(appearance.title).font(.system(size:12,weight:.medium))
                    }
                    .keyportTrack()
                    .accessibilityElement(children:.contain).accessibilityLabel(L("应用主题"))
                }.padding(.horizontal,14).padding(.vertical,12)
                    .keyportCard()
            }
            group(L("界面语言")) {
                row(L("界面语言")) {
                    KeyPortChoiceRow(values:KeyPortLanguage.allCases,selection:locale.language,
                                     spacing:2,inset:EdgeInsets(top:5,leading:12,bottom:5,trailing:12)) { language in
                        locale.select(language)
                    } content: { language, _ in
                        Text(language.title).font(.system(size:12,weight:.medium))
                    }
                    .keyportTrack()
                    .accessibilityElement(children:.contain).accessibilityLabel(L("界面语言"))
                }
            }
            group(L("窗口与启动")) {
                row(L("登录时启动"),detail:"打开 KeyPort 窗口。后台网关由独立的登录项管理。") {
                    Toggle(L("登录时启动"),isOn:Binding(get:{ preferences.startsAtLogin },set:preferences.setStartsAtLogin))
                        .labelsHidden().toggleStyle(.switch)
                }
                KeyPortDivider(inset:14)
                row(L("关闭窗口时最小化到菜单栏")) {
                    Toggle(L("关闭窗口时最小化到菜单栏"),isOn:$preferences.closeToMenuBar)
                        .labelsHidden().toggleStyle(.switch)
                }
                if preferences.loginStatus == .requiresApproval {
                    KeyPortDivider(inset:14)
                    row(L("等待系统允许")) {
                        Button(L("打开登录项设置")) { SMAppService.openSystemSettingsLoginItems() }
                            .buttonStyle(KeyPortButtonStyle())
                    }.transition(.reveal(reduced:reduceMotion))
                }
                if !preferences.loginMessage.isEmpty {
                    KeyPortDivider(inset:14)
                    row(L(preferences.loginMessage)) { EmptyView() }.transition(.reveal(reduced:reduceMotion))
                }
            }
            .animation(KeyPortMotion.resolve(KeyPortMotion.reveal,reduced:reduceMotion),value:preferences.loginStatus)
            .animation(KeyPortMotion.resolve(KeyPortMotion.reveal,reduced:reduceMotion),value:preferences.loginMessage)
            group(L("软件更新")) {
                row(L("启动时自动检查更新"),detail:"发现新版本后，可在窗口左下角下载并重启应用。") {
                    Toggle(L("启动时自动检查更新"),
                           isOn:Binding(get:{ updates.automaticChecks },set:updates.setAutomaticChecks))
                        .labelsHidden().toggleStyle(.switch).disabled(!updates.enabled)
                }
                KeyPortDivider(inset:14)
                row(updates.installing ? L("应用更新") : updates.message.isEmpty ? L("检查版本") : L(updates.message)) {
                    ZStack(alignment:.trailing) {
                        if updates.installing || updates.availableVersion != nil {
                            UpdateDownloadControl(updates:updates,accent:accent)
                                .transition(.swap(reduced:reduceMotion,scale:0.9))
                        } else {
                            Button(action:updates.check) {
                                KeyPortWaitingLabel(updates.checking ? L("检查中…") : L("检查更新"),waiting:updates.checking,
                                                    reserve:[L("检查中…"),L("检查更新")])
                            }
                            .buttonStyle(KeyPortButtonStyle())
                            .disabled(!updates.enabled || updates.checking)
                            .transition(.swap(reduced:reduceMotion,scale:0.9))
                        }
                    }
                    .animation(KeyPortMotion.resolve(KeyPortMotion.panel,reduced:reduceMotion),value:updates.availableVersion)
                }
            }
            group(L("关于")) {
                row("KeyPort",detail:L("版本 %@ · 构建 %@",ReleaseInfo.version,ReleaseInfo.build)) {
                    Link(L("GitHub 仓库"),destination:ReleaseInfo.repository).foregroundStyle(.signalText)
                }
                KeyPortDivider(inset:14)
                row(L("更新日志")) {
                    Link(L("查看更新日志"),destination:ReleaseInfo.changelog).foregroundStyle(.signalText)
                }
                KeyPortDivider(inset:14)
                row(L("连接与调用故障"),detail:"包含版本、出错环节和脱敏回执。") {
                    Button(L("导出诊断…"),action:exportDiagnostics).buttonStyle(KeyPortButtonStyle())
                }
            }
            group(L("本机历史")) {
                row(L("调用明细保留 %d 天",detailedHistoryDays),detail:"到期后保留额度汇总与调用去重记录。待确认请求可继续核对。") {
                    EmptyView()
                }
                KeyPortDivider(inset:14)
                row(L("审批有效期"),detail:"资源接入申请 15 分钟，单次调用申请 24 小时。") {
                    EmptyView()
                }
            }
        }.tint(accent).frame(maxWidth:640,alignment:.leading)
            .task { preferences.refreshLogin() }
    }

    /// 一间房的样张：固定色值，不随当前外观变化。三块瓷片带着右下方的影子和上沿的高光。
    private struct RoomTile: View {
        let spec: KeyPortThemeSpec
        let title: String
        let mood: String
        let selected: Bool
        let action: () -> Void
        @State private var hovered = false
        @ReducedMotion private var reduceMotion

        var body: some View {
            let shape = RoundedRectangle(cornerRadius:KeyPortShape.large,style:.continuous)
            let shadow = Color(nsColor:spec.shadow)
            Button(action:action) {
                VStack(alignment:.leading,spacing:0) {
                    HStack(spacing:8) {
                        ForEach(Array(spec.swatches.enumerated()),id:\.offset) { _, swatch in
                            VStack(spacing:6) {
                                let tile = RoundedRectangle(cornerRadius:8,style:.continuous)
                                tile.fill(KeyPortThemeSpec.tone(swatch.hex))
                                    .overlay(tile.fill(LinearGradient(colors:[Color.white.opacity(0.45),Color.white.opacity(0)],
                                                                       startPoint:.top,endPoint:.center)))
                                    .overlay(tile.strokeBorder(LinearGradient(colors:[Color.white.opacity(0.75),Color.white.opacity(0.05)],
                                                                                startPoint:.topLeading,endPoint:.bottomTrailing)))
                                    .shadow(color:shadow.opacity(spec.dark ? 0.7 : 0.30),radius:6,x:2.5,y:4.5)
                                    .aspectRatio(1,contentMode:.fit)
                                Text(String(format:"#%06X",swatch.hex))
                                    .font(.system(size:8,weight:.medium,design:.monospaced))
                                    .foregroundStyle(Color(nsColor:spec.inkSoft))
                                    .lineLimit(1).minimumScaleFactor(0.75)
                            }
                        }
                    }
                    Text(title).font(.keyportSection).foregroundStyle(Color(nsColor:spec.ink))
                        .padding(.top,13)
                    Text(mood).font(.caption).foregroundStyle(Color(nsColor:spec.inkSoft))
                        .lineLimit(1).minimumScaleFactor(0.8)
                        .padding(.top,2)
                }
                .padding(13)
                .frame(maxWidth:.infinity,alignment:.leading)
                .background {
                    ZStack {
                        shape.fill(Color(nsColor:spec.canvas))
                        shape.fill(LinearGradient(colors:[Color(nsColor:spec.keyLight),Color(nsColor:spec.keyLight).opacity(0)],
                                                  startPoint:.topLeading,endPoint:.bottom))
                    }
                    .shadow(color:shadow.opacity(selected ? 0.30 : 0.17),radius:selected ? 20 : 9,x:selected ? 5 : 2,y:selected ? 12 : 5)
                    .shadow(color:shadow.opacity(0.12),radius:1.5,x:0,y:1)
                }
                .overlay(shape.strokeBorder(selected ? Color(nsColor:spec.signal) : Color(nsColor:spec.ink).opacity(0.10),
                                            lineWidth:selected ? 1.5 : 1))
                .scaleEffect(hovered && !reduceMotion ? 1.012 : 1)
            }
            .buttonStyle(RoomTilePressStyle())
            .animation(reduceMotion ? KeyPortMotion.fade : KeyPortMotion.lift,value:selected)
            .animation(reduceMotion ? nil : KeyPortMotion.hover,value:hovered)
            .onHover { hovered = $0 }
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    private struct RoomTilePressStyle: ButtonStyle {
        @ReducedMotion private var reduceMotion
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
                .animation(reduceMotion ? nil : KeyPortMotion.tap,value:configuration.isPressed)
        }
    }

    private func group<V:View>(_ title: String,@ViewBuilder content: () -> V) -> some View {
        VStack(alignment:.leading,spacing:10) {
            Text(title).font(.keyportSection).foregroundStyle(.ink).accessibilityAddTraits(.isHeader)
            VStack(spacing:0,content:content)
                .keyportCard()
        }
    }

    private func row<V:View>(_ label: String,detail: String? = nil,@ViewBuilder action: () -> V) -> some View {
        HStack(spacing:16) {
            VStack(alignment:.leading,spacing:4) {
                Text(label).font(.subheadline).foregroundStyle(.ink)
                    .contentTransition(.opacity)
                    .animation(KeyPortMotion.resolve(KeyPortMotion.swap,reduced:reduceMotion),value:label)
                if let detail { Text(detail).font(.caption).foregroundStyle(.inkSoft) }
            }
            Spacer()
            action()
        }.padding(.horizontal,14).padding(.vertical,12)
    }
}
