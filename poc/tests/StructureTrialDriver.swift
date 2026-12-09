// 试验包专用入口：启动隔离的 KeyPort 应用，并在本机套接字上接受 JSON 脚本，
// 用进程内辅助功能树真实点击界面（与用户点击走同一条路径）。只注入到复制出来的源码副本，不进仓库。
//
// 线程模型：脚本在后台线程执行；每个界面操作单独派发到主线程，等待期间让出主线程。
// 不能在主队列回调里嵌套泵运行循环来等待——那样会饿住应用自己的主队列回调（实测 2 秒内 0 个）。
import SwiftUI
import AppKit
import ApplicationServices

enum AXScriptError: Error { case message(String) }

struct AXStep: Decodable {
    var op: String
    var role: String?
    var title: String?
    var exact: Bool?
    var rows: [Int]?
    var wait: Double?
    var path: String?
    var value: String?
    var tab: String?
    var columns: Double?
    var height: Double?
    var region: [Double]?
    var only: [String]?
    var language: String?
}

enum AXProbe {
    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success ? result : nil
    }
    static func role(_ element: AXUIElement) -> String { value(element, kAXRoleAttribute) as? String ?? "" }
    static func title(_ element: AXUIElement) -> String {
        (value(element, kAXTitleAttribute) as? String) ?? (value(element, kAXDescriptionAttribute) as? String) ?? ""
    }
    /// 元素的可见文字。SwiftUI 的 Text 和 TextField 把文字放在「值」里，按钮和勾选框放在标题或描述里。
    static func text(_ element: AXUIElement) -> String {
        let role = Self.role(element)
        if role == "AXTextField" || role == "AXTextArea" || role == "AXStaticText" {
            return (value(element, kAXValueAttribute) as? String) ?? title(element)
        }
        let label = title(element)
        if !label.isEmpty { return label }
        return (value(element, kAXValueAttribute) as? String) ?? ""
    }
    static func children(_ element: AXUIElement) -> [AXUIElement] { (value(element, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
    static func parent(_ element: AXUIElement) -> AXUIElement? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &result) == .success else { return nil }
        return (result as! AXUIElement)
    }
    static func frame(_ element: AXUIElement) -> CGRect {
        var origin = CGPoint.zero, size = CGSize.zero
        if let position = value(element, kAXPositionAttribute) { AXValueGetValue(position as! AXValue, .cgPoint, &origin) }
        if let dimension = value(element, kAXSizeAttribute) { AXValueGetValue(dimension as! AXValue, .cgSize, &size) }
        return CGRect(origin: origin, size: size)
    }
    static func actions(_ element: AXUIElement) -> [String] {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success else { return [] }
        return (names as? [String]) ?? []
    }
    /// 应用的全部窗口，按窗口编号排序。弹出菜单是独立窗口，所以控件要在全部窗口里找。
    static func windows() -> [AXUIElement] {
        let list = (value(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute) as? [AXUIElement]) ?? []
        return list.sorted {
            let left = (value($0, "AXWindowNumber") as? Int) ?? 0, right = (value($1, "AXWindowNumber") as? Int) ?? 0
            return left < right
        }
    }
    static func mainWindow() -> AXUIElement? {
        windows().max { frame($0).width * frame($0).height < frame($1).width * frame($1).height }
    }
    static func find(_ element: AXUIElement, role: String?, title: String?, exact: Bool, depth: Int = 0) -> AXUIElement? {
        guard depth <= 80 else { return nil }
        let matchesRole = role == nil || role == Self.role(element)
        if matchesRole, let title {
            let text = Self.text(element)
            if exact ? text == title : text.contains(title) { return element }
        }
        for child in children(element) {
            if let hit = find(child, role: role, title: title, exact: exact, depth: depth + 1) { return hit }
        }
        return matchesRole && title == nil ? element : nil
    }
    static func search(role: String?, title: String?, exact: Bool, windows: [AXUIElement]? = nil) -> AXUIElement? {
        for window in windows ?? Self.windows() {
            if let hit = find(window, role: role, title: title, exact: exact) { return hit }
        }
        return nil
    }
    /// 窗口里所有带文字的元素。用来核对某个区域实际显示的文字。
    static func labels(_ element: AXUIElement, depth: Int = 0) -> [(role: String, title: String, frame: CGRect)] {
        guard depth <= 80 else { return [] }
        var result = [(role: String, title: String, frame: CGRect)]()
        let text = Self.text(element)
        if !text.isEmpty, !["AXWindow", "AXGroup", "AXScrollArea", "AXSplitter", "AXImage", "AXList", "AXTable", "AXUnknown", "AXOpaqueProviderGroup", "AXValueIndicator"].contains(role(element)) {
            result.append((role(element), text, frame(element)))
        }
        for child in children(element) { result += labels(child, depth: depth + 1) }
        return result
    }
    static func all(_ element: AXUIElement, role wanted: String, depth: Int = 0) -> [AXUIElement] {
        guard depth <= 80 else { return [] }
        var result = role(element) == wanted ? [element] : []
        for child in children(element) { result += all(child, role: wanted, depth: depth + 1) }
        return result
    }
    /// 视图树里所有可纵向滚动的视图（SwiftUI ScrollView 底层的 NSScrollView）。
    static func scrollViews(under view: NSView) -> [NSScrollView] {
        var result = view is NSScrollView && (view as! NSScrollView).documentView?.bounds.height ?? 0 > (view as! NSScrollView).contentView.bounds.height ? [view as! NSScrollView] : []
        for subview in view.subviews { result += scrollViews(under: subview) }
        return result
    }
}

/// 在主线程上执行单步界面操作。
final class AXDriver {
    static weak var shared: Model?

    private func target(_ step: AXStep) throws -> AXUIElement {
        guard let hit = AXProbe.search(role: step.role, title: step.title, exact: step.exact ?? true) else {
            throw AXScriptError.message("找不到 \(step.role ?? "任意") “\(step.title ?? "")”")
        }
        return hit
    }
    /// 按下控件。纯样式的按钮本身不支持「按下」，向上找支持它的祖先（最多 5 层）。
    private func press(_ element: AXUIElement, _ name: String) throws {
        var current: AXUIElement? = element
        for _ in 0..<5 {
            guard let candidate = current else { break }
            if AXProbe.actions(candidate).contains(kAXPressAction as String),
               AXUIElementPerformAction(candidate, kAXPressAction as CFString) == .success { return }
            current = AXProbe.parent(candidate)
        }
        throw AXScriptError.message("“\(name)”及其祖先都不支持按下")
    }
    private func checkboxes(_ step: AXStep) throws -> [(String, AXUIElement)] {
        guard let main = AXProbe.mainWindow() else { throw AXScriptError.message("主窗口不存在") }
        var elements = AXProbe.all(main, role: "AXCheckBox")
        if let limit = step.region, limit.count == 4 {
            let origin = AXProbe.frame(main)
            let region = CGRect(x: limit[0], y: limit[1], width: limit[2], height: limit[3])
            elements = elements.filter {
                let frame = AXProbe.frame($0)
                return region.contains(CGPoint(x: origin.minX + frame.midX, y: origin.minY + frame.midY))
            }
        }
        if let rows = step.rows {
            let wanted = Set(rows)
            elements = elements.enumerated().filter { wanted.contains($0.offset) }.map(\.element)
        }
        if let title = step.title { elements = elements.filter { AXProbe.text($0) == title } }
        guard !elements.isEmpty else { throw AXScriptError.message("没有符合条件的勾选框") }
        return elements.map { (AXProbe.text($0), $0) }
    }
    private func value(_ element: AXUIElement) -> Int {
        (AXProbe.value(element, kAXValueAttribute) as? NSNumber)?.intValue ?? 0
    }

    /// 当前界面是否出现等待的目标。只做一次检查，不等待。
    func present(_ step: AXStep) -> Bool {
        if let title = step.title { return AXProbe.search(role: step.role, title: title, exact: step.exact ?? true) != nil }
        if let role = step.role { return AXProbe.search(role: role, title: nil, exact: true) != nil }
        return true
    }
    func visibleText() -> String {
        AXProbe.mainWindow().map { AXProbe.labels($0).map(\.title).joined(separator: " | ") } ?? ""
    }

    @MainActor func run(_ step: AXStep) throws -> [String: Any] {
        switch step.op {
        case "click", "clicktext":
            // clicktext 用于展开行这类没有按钮角色的文字控件。
            try press(try target(step), step.title ?? "")
            return ["ok": true]
        case "exists":
            return ["ok": true, "exists": AXProbe.search(role: step.role, title: step.title, exact: step.exact ?? true) != nil]
        case "enabled":
            let element = try target(step)
            return ["ok": true, "enabled": (AXProbe.value(element, kAXEnabledAttribute) as? Bool) ?? true]
        case "check":
            // 勾选框按目标值设置：当前值与目标不同才点击。
            var changed: [String] = []
            for (name, element) in try checkboxes(step) {
                let wants = step.value == "on" ? 1 : 0
                if value(element) != wants {
                    try press(element, name)
                    changed.append(name)
                }
            }
            return ["ok": true, "changed": changed]
        case "checkboxes":
            return ["ok": true, "items": try checkboxes(step).map { ["name": $0.0, "value": value($0.1)] }]
        case "value":
            let element = try target(step)
            return ["ok": true, "value": AXProbe.text(element)]
        case "labels":
            guard let main = AXProbe.mainWindow() else { throw AXScriptError.message("主窗口不存在") }
            let origin = AXProbe.frame(main)
            var rows = AXProbe.labels(main)
            if let role = step.role { rows = rows.filter { role == $0.role } }
            if let limit = step.region, limit.count == 4 {
                let region = CGRect(x: limit[0], y: limit[1], width: limit[2], height: limit[3])
                rows = rows.filter {
                    let frame = $0.frame
                    return region.intersects(CGRect(x: origin.minX + frame.minX, y: origin.minY + frame.minY, width: frame.width, height: frame.height))
                }
            }
            if let only = step.only { rows = rows.filter { only.contains($0.title) } }
            return ["ok": true, "labels": rows.map { ["role": $0.role, "title": $0.title, "x": Int(origin.minX + $0.frame.minX), "y": Int(origin.minY + $0.frame.minY), "w": Int($0.frame.width), "h": Int($0.frame.height)] }]
        case "windows":
            return ["ok": true, "windows": AXProbe.windows().map {
                let frame = AXProbe.frame($0)
                return ["role": AXProbe.role($0), "title": AXProbe.title($0), "x": Int(frame.minX), "y": Int(frame.minY),
                        "w": Int(frame.width), "h": Int(frame.height)] }]
        case "scroll":
            // 把目标滚进它所在滚动视图的可见区域。合成滚轮事件和 AXScrollToVisible 都滚不动 SwiftUI 的滚动视图，
            // 这里直接移动底层 NSScrollView 的裁剪区域（等同于用户滚动后的结果）。
            let element = try target(step)
            let targetFrame = AXProbe.frame(element)
            guard let window = NSApp.windows.first(where: { $0.isVisible }), let content = window.contentView else {
                throw AXScriptError.message("没有可见窗口")
            }
            let screenHeight = NSScreen.screens[0].frame.height
            // 辅助功能坐标以屏幕左上角为原点；窗口坐标以左下角为原点。
            let point = content.convert(NSPoint(x: targetFrame.midX, y: screenHeight - targetFrame.midY), from: nil)
            let candidates = AXProbe.scrollViews(under: content)
            guard let scrollView = candidates.first(where: { $0.convert($0.bounds, to: content).contains(point) }) ?? candidates.first else {
                throw AXScriptError.message("找不到可滚动的视图")
            }
            let clip = scrollView.contentView
            let clipFrame = clip.convert(clip.bounds, to: nil)
            let clipTop = screenHeight - clipFrame.maxY
            let documentY = targetFrame.midY - clipTop + clip.bounds.origin.y
            let visible = clip.bounds.height
            let top = max(0, min(documentY - visible / 2, max(0, clip.documentRect.height - visible)))
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: top))
            scrollView.reflectScrolledClipView(clip)
            return ["ok": true, "y": clip.bounds.origin.y, "documentHeight": clip.documentRect.height, "candidates": candidates.count]
        case "shot":
            // 当前 SDK 已不再提供 CGWindowListCreateImage，这里把窗口内容渲染成位图。
            guard let window = NSApp.windows.first(where: { $0.isVisible }),
                  let view = window.contentView else { throw AXScriptError.message("没有可见窗口") }
            let bounds = view.bounds
            guard let bitmap = view.bitmapImageRepForCachingDisplay(in: bounds) else { throw AXScriptError.message("无法创建位图") }
            view.cacheDisplay(in: bounds, to: bitmap)
            guard let data = bitmap.representation(using: .png, properties: [:]) else { throw AXScriptError.message("无法编码截图") }
            try data.write(to: URL(fileURLWithPath: step.path ?? "/tmp/keyport-ax-shot.png"))
            return ["ok": true, "bytes": data.count, "width": bitmap.pixelsWide, "height": bitmap.pixelsHigh]
        case "resize":
            guard let window = NSApp.windows.first(where: { $0.isVisible }) else { throw AXScriptError.message("没有可见窗口") }
            window.setContentSize(NSSize(width: step.columns ?? 990, height: step.height ?? 625))
            window.setFrameOrigin(NSPoint(x: 40, y: 80))
            return ["ok": true]
        case "language":
            KeyPortLocale.shared.select(KeyPortLanguage(rawValue: step.language ?? "zh-Hans") ?? .simplified)
            return ["ok": true]
        case "model":
            // 应用内模型的状态：是否在线、目录里有哪些资源，以及刷新循环的内部状态。
            guard let model = AXDriver.shared else { throw AXScriptError.message("没有模型") }
            var state: Object = ["online": model.online, "configuring": model.configuringGateway,
                                 "registration": model.gatewayRegistration?.rawValue ?? "nil", "note": model.note,
                                 "catalog": model.catalog.compactMap { $0["uri"] as? String }]
            state["probe"] = model.trialProbe
            return ["ok": true, "state": state]
        case "refresh":
            AXDriver.shared?.refresh()
            return ["ok": true]
        case "quit":
            return ["ok": true, "quit": true]
        default:
            throw AXScriptError.message("未知操作 \(step.op)")
        }
    }
}

/// 本机 TCP 端口上的脚本服务：一次连接执行一份脚本，逐条返回 JSON 结果。脚本在后台线程执行。
final class AXScriptService {
    static let shared = AXScriptService()
    var onQuit: (() -> Void)?
    private let driver = AXDriver()

    func start(port: UInt16) {
        let socket = socket(AF_INET, SOCK_STREAM, 0)
        var reuse: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) { pointer in
            Darwin.bind(socket, UnsafeRawPointer(pointer).assumingMemoryBound(to: sockaddr.self), socklen_t(MemoryLayout<sockaddr_in>.size))
        }
        guard bound == 0, listen(socket, 4) == 0 else { close(socket); return }
        DispatchQueue.global().async {
            while true {
                let client = accept(socket, nil, nil)
                guard client >= 0 else { break }
                var buffer = Data()
                var chunk = [UInt8](repeating: 0, count: 65536)
                while true {
                    let count = read(client, &chunk, chunk.count)
                    if count <= 0 { break }
                    buffer.append(contentsOf: chunk.prefix(count))
                    if let text = String(data: buffer, encoding: .utf8), text.contains("\n") { break }
                }
                guard let request = try? decode(buffer) else { close(client); continue }
                DispatchQueue.global().async { Self.shared.handle(request, client: client) }
            }
        }
    }

    /// 把一段操作派发到主线程并等它返回。调用方是后台线程，所以不会挡住主线程。
    private func onMain<T>(_ body: @escaping @MainActor () throws -> T) throws -> T {
        let done = DispatchSemaphore(value: 0)
        var result: Result<T, Error>?
        DispatchQueue.main.async {
            result = Result {
                if #available(macOS 14.0, *) { return try MainActor.assumeIsolated(body) }
                return try body()
            }
            done.signal()
        }
        done.wait()
        return try result!.get()
    }

    private func perform(_ step: AXStep) throws -> Object {
        switch step.op {
        case "wait":
            let deadline = Date().addingTimeInterval(step.wait ?? 20)
            while Date() < deadline {
                if try onMain({ self.driver.present(step) }) { return ["ok": true] }
                Thread.sleep(forTimeInterval: 0.2)
            }
            let visible = try onMain { self.driver.visibleText() }
            throw AXScriptError.message("等待 \(step.title ?? step.role ?? "") 超时。当前可见：\(visible.prefix(1800))")
        case "sleep":
            Thread.sleep(forTimeInterval: step.wait ?? 1)
            return ["ok": true]
        case "overview":
            // 从应用进程发一次目录请求（与应用刷新走同一个函数），失败时带回原因。
            do {
                let value = try rpc(["action": "overview", "omitAudit": true], admin: true)
                let rows = ((value["catalog"] as? Object)?["resources"] as? [Object]) ?? []
                return ["ok": true, "resources": rows.compactMap { $0["uri"] as? String }]
            } catch {
                let detail = failure(error)
                return ["ok": true, "error": detail["error"] as? String ?? "\(error)", "code": detail["code"] as? String ?? ""]
            }
        default:
            let answer = try onMain { try self.driver.run(step) }
            // 点击和勾选后给界面一点时间完成动画和重新布局。
            if ["click", "clicktext", "check", "scroll", "resize", "language"].contains(step.op) {
                Thread.sleep(forTimeInterval: step.op == "check" ? 0.5 : 0.4)
            }
            return answer
        }
    }

    private func handle(_ request: Object, client: Int32) {
        var results = [Object](), failureText: String?
        for raw in (request["steps"] as? [Object]) ?? [] {
            let step = (try? JSONDecoder().decode(AXStep.self, from: (try? bytes(raw)) ?? Data())) ?? AXStep(op: "invalid")
            do { results.append(try perform(step)) }
            catch { failureText = "\(step.op) \(step.title ?? ""): \(error)"; break }
        }
        var answer: Object = ["results": results]
        if let failureText { answer["error"] = failureText }
        if let data = try? bytes(answer) {
            var payload = [UInt8](data)
            payload.append(10)
            _ = payload.withUnsafeBufferPointer { write(client, $0.baseAddress, $0.count) }
        }
        close(client)
        if results.contains(where: { $0["quit"] as? Bool == true }) {
            DispatchQueue.main.async { self.onQuit?() }
        }
    }
}

@main enum StructureTrialEntry {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--seed-test-resource") {
            // 管理入口：从标准输入读一条管理请求，经签名的管理通道交给隔离网关。网关不可用时退出码非零并输出原因。
            do {
                let request = try decode(FileHandle.standardInput.readDataToEndOfFile())
                try FileHandle.standardOutput.write(contentsOf: bytes(rpc(request, admin: true)))
            } catch {
                try? FileHandle.standardError.write(contentsOf: bytes(failure(error)))
                exit(1)
            }
            exit(0)
        }
        if let index = CommandLine.arguments.firstIndex(of: "--ax-port"), index + 1 < CommandLine.arguments.count,
           let port = UInt16(CommandLine.arguments[index + 1]) {
            AXScriptService.shared.start(port: port)
            AXScriptService.shared.onQuit = { NSApp.terminate(nil) }
        }
        KeyPortApp.main()
    }
}
