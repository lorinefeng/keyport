import SwiftUI
import AppKit
import ServiceManagement

private let brandMark = NSImage(contentsOf:assets.appendingPathComponent("Logo.png"))

final class Model: ObservableObject {
    @Published var catalog = [Object]()
    @Published var pending = [Object]()
    @Published var grants = [Object]()
    @Published var audit = [Object]()
    @Published var status = "正在连接"
    @Published var online = false
    @Published var note = ""
    @Published var detected = ""
    private var fetching = false
    func refresh() {
        guard !fetching else { return }
        fetching = true
        DispatchQueue.global().async {
            let value = try? rpc(["action":"overview"],admin:true)
            DispatchQueue.main.async {
                self.fetching = false
                self.online = value != nil
                self.status = value == nil ? "后台未连接" : "网关已连接"
                guard let value else { return }
                self.catalog = (value["catalog"] as? Object)?["resources"] as? [Object] ?? []
                self.pending = value["pending"] as? [Object] ?? []
                self.grants = value["grants"] as? [Object] ?? []
                self.audit = value["audit"] as? [Object] ?? []
            }
        }
    }
    func send(_ message: Object, done: @escaping (Bool) -> Void = { _ in }) {
        DispatchQueue.global().async {
            do {
                let result = try rpc(message,admin:true)
                DispatchQueue.main.async {
                    self.note = result["message"] as? String ?? (message["action"] as? String == "recover" ? "已查询原任务" : "已保存")
                    done(true)
                    self.refresh()
                }
            } catch {
                DispatchQueue.main.async { self.note = failure(error)["error"] as? String ?? "操作失败"; done(false) }
            }
        }
    }
    func register() {
        do {
            let service = SMAppService.agent(plistName:label + ".plist")
            if service.status == .requiresApproval { note = "请在系统设置的登录项中允许 KeyPort"; return }
            if service.status == .enabled { try service.unregister() }
            try service.register()
            note = "已请求启用后台服务"
            refresh()
        }
        catch { note = "请在系统设置的登录项中检查 KeyPort 后台权限" }
    }
    func integration(_ verb: String,_ agent: String,_ mcp: Bool) {
        DispatchQueue.global().async {
            let p = Process(), output = Pipe()
            p.executableURL = URL(fileURLWithPath:"/usr/bin/python3")
            p.arguments = [assets.appendingPathComponent("integrate.py").path,verb,agent] + (mcp ? ["--mcp"] : [])
            p.standardOutput = output; p.standardError = output
            do {
                try p.run()
                let value = output.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                DispatchQueue.main.async {
                    let data = try? decode(value)
                    if verb == "detect" {
                        self.detected += agent + ((data?["detected"] as? Bool == true) ? " 已检测到　" : " 未检测到　")
                    } else { self.note = p.terminationStatus == 0 ? "已更新 " + agent : String(decoding:value,as:UTF8.self) }
                }
            } catch { DispatchQueue.main.async { self.note = "客户端同步程序启动失败" } }
        }
    }
}
struct Content: View {
    @ObservedObject var model: Model
    @State var tab = "资源"
    @State var provider = "vidu"
    @State var slug = "vidu"
    @State var secret = ""
    @State var origin = ""
    @State var path = ""
    @State var docs = ""
    @State var header = "Authorization"
    @State var bearer = true
    @State var advanced = false
    @State var saving = false
    @State var testing = false
    @State var editing = false
    @State var localAccess = false
    @State var region = "global"
    @State var quote = false
    @State var includeMCP = false
    let timer = Timer.publish(every:3,on:.main,in:.common).autoconnect()
    let accent = Color(red:0.10,green:0.40,blue:0.36)
    var body: some View {
        HStack(spacing:0) {
            VStack(alignment:.leading,spacing:15) {
                VStack(spacing:9) {
                    if let brandMark {
                        Image(nsImage:brandMark).resizable().scaledToFit().frame(width:42,height:34)
                            .frame(width:64,height:64)
                            .background(.white,in:RoundedRectangle(cornerRadius:14))
                            .accessibilityHidden(true)
                    }
                    Text("KeyPort").font(.system(size:24,weight:.semibold,design:.rounded))
                }.frame(maxWidth:.infinity)
                Divider()
                ForEach(["资源","添加资源","授权","调用记录","Agent 接入"],id:\.self) { name in
                    Button { navigate(name) } label: {
                        HStack { Text(name); Spacer() }.padding(8).background(tab == name ? accent.opacity(0.14) : .clear).cornerRadius(6)
                    }.buttonStyle(.plain)
                }
                Spacer()
                Label(model.status,systemImage:model.online ? "circle.fill" : "circle").font(.caption).foregroundStyle(accent)
                if !model.online { Button("启用后台服务") { model.register() } }
            }.padding(20).frame(width:170).background(.regularMaterial)
            Divider()
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    HStack {
                        Text(tab).font(.system(size:30,weight:.medium))
                        Spacer()
                        if tab == "资源" {
                            Button { navigate("添加资源") } label: { Label("新建 API 资源",systemImage:"plus") }
                        }
                    }
                    if !model.note.isEmpty { Text(model.note).foregroundStyle(accent).textSelection(.enabled) }
                    switch tab {
                    case "资源":
                        ForEach(model.catalog.indices,id:\.self) { i in
                            let r = model.catalog[i], uri = r["uri"] as? String ?? ""
                            GroupBox {
                                VStack(alignment:.leading,spacing:8) {
                                    Text(uri).font(.title3.monospaced()).textSelection(.enabled)
                                    let origin = r["origin"] as? String ?? ""
                                    let operations = r["operations"] as? [Object] ?? []
                                    let path = r["basePath"] as? String ?? ""
                                    Text(origin + path).foregroundStyle(.secondary)
                                    Text(operations.compactMap { $0["name"] as? String }.joined(separator:" · "))
                                    if uri != demoURI {
                                        let enabled = r["access"] as? String == "localAgents"
                                        Text(enabled ? "已授权本机 Agent · 可直接调用" : "按请求授权").font(.caption)
                                        HStack {
                                            Button(enabled ? "撤销本机 Agent 授权" : "授权本机 Agent 使用全部操作") {
                                                model.send(["action":"access","uri":uri,"enabled":!enabled])
                                            }
                                            if r["provider"] as? String != "quickchart" {
                                                Button("更新凭证") {
                                                    editing = true; secret = ""; slug = String(uri.dropFirst("keyport://api/".count))
                                                    provider = r["provider"] as? String ?? ""; localAccess = enabled
                                                    region = r["origin"] as? String == "https://api.vidu.cn" ? "cn" : "global"
                                                    tab = "添加资源"
                                                }
                                            }
                                        }
                                    }
                                    Button("复制资源引用") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(uri,forType:.string); model.note = "已复制 " + uri }
                                }.frame(maxWidth:.infinity,alignment:.leading).padding(6)
                            }
                        }
                    case "添加资源":
                        Picker("服务商",selection:Binding(get:{provider},set:selectProvider)) {
                            Text("Vidu").tag("vidu")
                            Text("DeepSeek").tag("deepseek")
                            Text("QuickChart 二维码").tag("quickchart")
                            Text("自定义 API").tag("custom")
                            Text("自部署模型（OpenAI 兼容）").tag(modelProvider)
                        }
                        .disabled(editing || saving || testing)
                        if !usesCustomURL(provider) || editing { TextField("资源标识",text:$slug).disabled(editing) }
                        if provider == "vidu" {
                            Picker("密钥签发平台",selection:$region) { Text("国际站 · api.vidu.com").tag("global"); Text("中国站 · api.vidu.cn").tag("cn") }.disabled(editing)
                        }
                        if usesCustomURL(provider) && !editing {
                            customFields.disabled(saving || testing)
                        } else {
                            if let r = try? loadTemplate(provider) {
                                Text(provider == "vidu" && region == "cn" ? "https://api.vidu.cn · Authorization Token" : ["origin","header","prefix"].compactMap { r[$0] as? String }.joined(separator:"  "))
                                Text(provider == "vidu" && region == "cn" ? "https://platform.vidu.cn/docs/api-reference/video-models/vidu-q1/text-to-video" : (r["docs"] as? String ?? "")).font(.caption).textSelection(.enabled)
                            }
                            if provider != "quickchart" { SecureField("上游 API 密钥",text:$secret) }
                        }
                        Toggle("最大授权范围 · 允许本机 Agent 直接调用此资源",isOn:$localAccess)
                        Text(importScope).font(.callout).foregroundStyle(.secondary)
                        HStack {
                            Button(saving ? "正在保存…" : (localAccess ? "保存并授权" : "保存资源")) {
                                saving = true
                                model.send(formMessage(editing ? "replace" : "add")) { ok in
                                    saving = false
                                    if ok { secret = ""; editing = false; tab = "资源" }
                                }
                            }.buttonStyle(.borderedProminent).disabled(!canSave)
                            if usesCustomURL(provider) && !editing {
                                Button(testing ? "正在测试…" : "测试连接") {
                                    testing = true
                                    model.send(formMessage("testConnection")) { _ in testing = false }
                                }.disabled(!canSave)
                            }
                        }
                        if !model.online { Text("后台服务未连接，请先启用。").font(.caption).foregroundStyle(.secondary) }
                    case "授权":
                        if model.pending.isEmpty && model.grants.isEmpty { Text("暂无请求。Agent 提交的程序与操作会在这里等待批准。").foregroundStyle(.secondary) }
                        ForEach(model.pending.indices,id:\.self) { i in
                            let p = model.pending[i], id = p["id"] as? String ?? ""
                            GroupBox("等待批准") {
                                VStack(alignment:.leading,spacing:7) {
                                    grantInfo(p)
                                    if p["operation"] as? String == "createVideo" {
                                        Text("Vidu Q1 · 5 秒 · 1080p · 静音 · 最多一次。提交结果未知时保留预算。")
                                        Toggle("已核实本账户价格、余额和区域，本次含税不超过 1 美元",isOn:$quote)
                                    }
                                    HStack {
                                        Button("批准此请求") { model.send(["action":"approve","id":id,"quoteConfirmed":quote]); quote = false }
                                        Button("拒绝") { model.send(["action":"reject","id":id]) }
                                    }
                                }.frame(maxWidth:.infinity,alignment:.leading)
                            }
                        }
                        ForEach(model.grants.indices,id:\.self) { i in
                            let g = model.grants[i], id = g["id"] as? String ?? ""
                            GroupBox("已批准的固定版本") {
                                VStack(alignment:.leading) { grantInfo(g)
                                    if let outcome = g["outcome"] as? Object { videoOutcome(outcome) }
                                    HStack { if g["operation"] as? String == "createVideo" { Button("仅查询原任务") { model.send(["action":"recover","id":id]) } } else { Button("执行此版本") { model.send(["action":"run","id":id]) } }; Button("撤销授权") { model.send(["action":"revoke","id":id]) } }
                                }.frame(maxWidth:.infinity,alignment:.leading)
                            }
                        }
                    case "调用记录":
                        if model.audit.isEmpty { Text("暂无调用").foregroundStyle(.secondary) }
                        ForEach(model.audit.indices,id:\.self) { i in
                            let a = model.audit[i]
                            Text([a["uri"],a["operation"],a["status"],a["reason"]].compactMap { $0 as? String }.joined(separator:"   ")); Divider()
                        }
                    default:
                        Text(model.detected)
                        Toggle("同时同步本机 MCP 配置",isOn:$includeMCP)
                        ForEach(["codex","claude"],id:\.self) { agent in
                            HStack { Text(agent).font(.headline); Spacer(); Button("安装或更新") { model.integration("install",agent,includeMCP) }; Button("卸载") { model.integration("remove",agent,includeMCP) } }
                        }
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(28)
            }
        }.frame(minWidth:720,minHeight:490).onReceive(timer) { _ in model.refresh() }.onAppear {
            model.refresh(); model.detected = ""; for agent in ["codex","claude"] { model.integration("detect",agent,false) }
        }
    }
    func selectProvider(_ selection: String) {
        guard selection != provider else { return }
        if !usesCustomURL(provider) || !usesCustomURL(selection) { secret = "" }
        provider = selection
        slug = usesCustomURL(selection) ? "" : selection
        model.note = ""
    }
    var canSave: Bool {
        guard model.online && !saving && !testing else { return false }
        if usesCustomURL(provider) && !editing { return !trimmed(origin).isEmpty && !trimmed(secret).isEmpty }
        return !trimmed(slug).isEmpty && (provider == "quickchart" || !trimmed(secret).isEmpty)
    }
    func formMessage(_ action: String) -> Object {
        ["action":action,"localAccess":localAccess,"region":region,"provider":provider,"slug":slug,
         "secret":secret,"origin":origin,"path":path,"header":bearer ? "Authorization" : header,"docs":docs,"bearer":bearer]
    }
    var customFields: some View {
        VStack(alignment:.leading,spacing:12) {
            TextField("API URL",text:$origin,prompt:Text(provider == modelProvider ? "https://api.example.com/v1" : "https://api.example.com/status"))
                .accessibilityIdentifier("custom-url")
            SecureField("API Token",text:$secret)
            DisclosureGroup("高级设置（可选）",isExpanded:$advanced) {
                VStack(alignment:.leading,spacing:10) {
                    TextField("资源标识（留空自动生成）",text:$slug)
                    if provider == "custom" { TextField("附加 GET 路径（可选）",text:$path) }
                    TextField("API 文档链接（可选）",text:$docs)
                    Picker("鉴权方式",selection:$bearer) {
                        Text("Bearer Token").tag(true)
                        Text("自定义请求头").tag(false)
                    }
                    if !bearer {
                        TextField("请求头名称",text:$header,prompt:Text("X-Api-Key"))
                        Text("将密钥原样放进指定的请求头。").font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(.top,8)
            }
        }
    }
    var importScope: String {
        guard localAccess else { return "首次真实调用会在授权页等待批准。" }
        let limits: [String:String] = ["vidu":"允许提交和查询视频。Q1 静音 5 秒，整个验证阶段最多提交一次、上限 1 美元；已占用的预算继续有效。","quickchart":"允许将公开文本发送给 QuickChart 生成二维码 PNG。","deepseek":"允许读取此账号的模型目录。","custom":"允许发送此地址的 GET 请求。",modelProvider:"允许读取模型列表并调用文本对话。"]
        return (limits[provider] ?? "") + " 同一登录用户下的程序均可调用，随时可撤销。"
    }
    func navigate(_ page: String) {
        if page == "添加资源" && (tab != page || editing) {
            editing = false
            secret = ""
            localAccess = false
        }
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
@main struct KeyPortApp: App {
    @StateObject var model = Model()
    private var menuLogo: Image {
        guard let brandMark, let image = brandMark.copy() as? NSImage else { return Image(systemName:"key") }
        image.size = NSSize(width:17,height:13)
        image.isTemplate = true
        return Image(nsImage:image)
    }
    var body: some Scene {
        Window("KeyPort",id:"catalog") { Content(model:model) }
        MenuBarExtra { Tray(model:model) } label: { menuLogo.accessibilityLabel("KeyPort") }
    }
}
struct Tray: View {
    @ObservedObject var model: Model
    @Environment(\.openWindow) var openWindow
    var body: some View {
        Text(model.status)
        Button("打开资源面板") { openWindow(id:"catalog") }
        Button("退出前台") { NSApplication.shared.terminate(nil) }
    }
}
