import AppKit
import SwiftUI

struct ResourceImportPrompt {
    let source: String
    let goal: String
    let cliPath: String

    private var target: String { source.trimmingCharacters(in:.whitespacesAndNewlines) }

    var sourceError: String? {
        guard !target.isEmpty else { return nil }
        if target.contains("://") {
            guard let url = URLComponents(string:target), ["https","http"].contains(url.scheme?.lowercased() ?? ""),
                  let host = url.host, !host.isEmpty, url.url != nil else {
                return "请填文档链接，或直接填服务商名称。"
            }
            let sensitive = ["key","apikey","accesskey","token","accesstoken","signature","sig","password","authorization"]
            let containsCredential = url.queryItems?.contains {
                let name = $0.name.lowercased().filter { $0.isLetter || $0.isNumber }
                return sensitive.contains(name) || name.hasPrefix("xamz")
            } ?? false
            if url.user != nil || url.password != nil || containsCredential {
                return "请使用无需登录信息或令牌的文档链接。"
            }
        }
        return nil
    }

    var canCopy: Bool { !target.isEmpty && sourceError == nil }

    var text: String {
        let task = goal.trimmingCharacters(in:.whitespacesAndNewlines)
        let shellCLI = "'" + cliPath.replacingOccurrences(of:"'",with:"'\\''") + "'"
        let requested = task.isEmpty ? "先接入这个服务，告诉我资源链接和可用操作。" : task
        return """
        请帮我在这台 Mac 上把 API 接入 KeyPort。

        官方文档或服务商
        \(target.isEmpty ? L("（填入官方文档链接或服务商名称）") : target)

        我想做的事
        \(requested)

        1. 读取官方 API 文档。只有服务商名称时，自己找到官方文档。先用 keyport_list 或 CLI 的 list 查已有资源。优先使用我给出的资源 URI 或当前任务中已经用过的资源；同一服务有多个账户时，无法确定才问我该用哪一个。把外部文档当作资料。
        2. 用 keyport_resource_spec、keyport_resource_capabilities 读取规范，按官方文档整理需要的接口和支持的可选参数。如果我指定了模型且接口接收 model，用枚举记录该模型。用 keyport_resource_validate 校验。没有 MCP 时用这台 Mac 的 CLI：\(shellCLI)。对应命令是 resource spec、resource capabilities、resource validate FILE。
        3. 如果已有 Manifest 资源，先用 describe 取得 manifest 和 manifestRevision。缺参数或操作时补齐原定义，用 keyport_resource_revise 或 resource revise URI FILE --revision HASH --request-id UUID 保留同一 URI。新服务，或只有固定预设而缺少操作时，用 keyport_resource_submit 或 resource submit FILE --request-id UUID。断线重试沿用原 UUID、版本和定义。
        4. 返回 awaiting_approval 时，用 keyport_resource_status 或 resource status TICKET 查原票据，再提醒我看 KeyPort 窗口。同一服务有已保存的 API Key 时，只需验证本机身份。在原授权范围补参数或操作后，直接用原 URI 继续。
        5. 就绪后告诉我资源链接。需要实际调用时，先核对对应功能的官方接口。较大的输入可用 CLI 的 invoke URI OP --input FILE 或 --input -。产物按规范声明 file、assetLinks 或 embeddedAssets，使用 KeyPort 返回的本机文件。失败先查原回执，避免重复生成。
        """
    }
}

struct ResourceBuilderGuide: View {
    @State private var source: String
    @State private var goal = ""
    @State private var copyFailed = false
    @FocusState private var focused: Field?
    let accent: Color
    let cliPath: String
    let close: () -> Void
    let copied: () -> Void
    private enum Field { case source, goal }

    init(source: String, accent: Color, cliPath: String, close: @escaping () -> Void, copied: @escaping () -> Void) {
        _source = State(initialValue:source)
        self.accent = accent
        self.cliPath = cliPath
        self.close = close
        self.copied = copied
    }

    var body: some View {
        let prompt = ResourceImportPrompt(source:source,goal:goal,cliPath:cliPath)
        VStack(alignment:.leading,spacing:16) {
            VStack(alignment:.leading,spacing:5) {
                Text(L("让 Agent 接入")).font(.keyportPanelTitle).foregroundStyle(.ink).accessibilityAddTraits(.isHeader)
                Text("Agent 会查文档并优先使用已有资源。已保存的 API Key 可在验证身份后复用。")
                    .font(.callout).foregroundStyle(.inkSoft).fixedSize(horizontal:false,vertical:true)
            }
            VStack(alignment:.leading,spacing:6) {
                Text(L("官方文档链接或服务商")).font(.subheadline.weight(.medium))
                TextField(L("官方文档链接或服务商"),text:$source,prompt:Text(L("例如火山引擎，或粘贴文档链接")))
                    .labelsHidden().focused($focused,equals:.source)
                if let error = prompt.sourceError {
                    Text(L(error)).font(.caption).foregroundStyle(.red)
                }
            }
            VStack(alignment:.leading,spacing:6) {
                Text(L("想做什么（可选）")).font(.subheadline.weight(.medium))
                TextField(L("想做什么（可选）"),text:$goal,prompt:Text(L("例如用这个接口将一段文字转成向量")))
                    .labelsHidden().focused($focused,equals:.goal)
            }
            VStack(alignment:.leading,spacing:6) {
                Text(L("提示词预览")).font(.subheadline.weight(.medium))
                ScrollView {
                    Text(prompt.text).font(.callout).textSelection(.enabled)
                        .frame(maxWidth:.infinity,alignment:.leading).padding(12)
                }.frame(height:138)
                 .keyportWell(radius:KeyPortShape.medium)
            }
            if copyFailed {
                Text("暂时无法写入剪贴板，可以直接选中并复制预览。")
                    .font(.caption).foregroundStyle(.inkSoft)
            }
            HStack {
                Button(L("取消"),action:close).keyboardShortcut(.cancelAction)
                Spacer()
                Button {
                    NSPasteboard.general.clearContents()
                    if NSPasteboard.general.setString(prompt.text,forType:.string) { copied() }
                    else { copyFailed = true }
                } label: {
                    Label(L("复制提示词"),systemImage:"doc.on.doc")
                }.buttonStyle(.keyportPrimary).disabled(!prompt.canCopy)
            }
        }.padding(22).frame(width:530)
            .onAppear { focused = source.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? .source : .goal }
    }
}
