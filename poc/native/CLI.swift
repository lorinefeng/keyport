import Foundation

let verbSchemas: [(String,String,[String],Object)] = [
    ("list","发现本机 API 资源",[],[:]),
    ("describe","读取资源操作、输入与计价",["uri"],["uri":["type":"string"]]),
    ("invoke","调用指定操作。沿用本会话项目，或设 projectID=unassigned 作为临时调用；requestID 保证幂等",["uri","operation","input"],["uri":["type":"string"],"operation":["type":"string"],"input":["type":"object"],"requestID":["type":"string","format":"uuid"],"projectID":["type":"string"]]),
    ("result","读取该提案或调用的结果",["ticket"],["ticket":["type":"string"]]),
    ("calls","查看本机 KeyPort 实时调用及最近回执",[],["uri":["type":"string"]]),
    ("call_status","按 receiptID 查询调用结果和本机产物",["receiptID"],["receiptID":["type":"string","format":"uuid"]]),
    ("call_refresh","重新读取已有上游任务。只查询原任务，不会重新提交。",["receiptID"],["receiptID":["type":"string","format":"uuid"]]),
    ("doctor","免费调用本机示例。传入资源 URI 时只读取连接和钥匙串状态。",[],["uri":["type":"string"]])
]
private let manifestArgument: Object = ["type":"object"]
private let identifierArgument: Object = ["type":"string","format":"uuid"]
private let projectSchemas: [(String,String,String,[String],Object)] = [
    ("list","projectList","列出本机项目及已关联的资源",[],[:]),
    ("resolve","projectResolve","按绝对工作目录识别项目；发现后可设置本会话项目",["directory"],["directory":["type":"string"]]),
    ("create","projectCreate","优先复用已有项目。没有相关项目时立即创建，返回可用 ID",["directory","name"],["directory":["type":"string"],"name":["type":"string"]]),
    ("bind","projectBind","立即关联资源。带项目 ID 调用时自动关联，资源原授权照常检查",["projectID","uri"],["projectID":identifierArgument,"uri":["type":"string"]]),
    ("assign","projectAssign","用确切回执 ID 将未归类的已完成产物归入已有项目",["projectID","receiptID"],["projectID":identifierArgument,"receiptID":identifierArgument]),
    ("describe","projectDescribe","查看项目与资源绑定",["projectID"],["projectID":identifierArgument]),
    ("status","projectStatus","查询项目 ID 或旧版项目申请票据",["id"],["id":identifierArgument]),
    ("use","projectUse","设置本 MCP 会话的项目。用 unassigned 清除项目归属",["projectID"],["projectID":["type":"string"]])
]
private let provisionSchemas: [(String,String,String,[String],Object)] = [
    ("spec","provisionSpec","读取 Resource Manifest 规范、示例和运行规则",[],[:]),
    ("capabilities","provisionCapabilities","查询 Manifest 支持的协议、格式和限制",[],[:]),
    ("validate","provisionValidate","离线校验 Resource Manifest 并返回字段诊断",["manifest"],["manifest":manifestArgument]),
    ("submit","provisionSubmit","提交待用户确认的 Manifest。请勿提供凭证。重试时沿用 requestID",
     ["manifest","requestID"],["manifest":manifestArgument,"requestID":identifierArgument]),
    ("revise","provisionRevise","按 describe 中的 manifestRevision 原地修订指定资源。沿用已保存的凭证。重试时沿用 requestID。",
     ["uri","revision","manifest","requestID"],["uri":["type":"string"],"revision":["type":"string"],
                                              "manifest":manifestArgument,"requestID":identifierArgument]),
    ("status","provisionStatus","按票据查询资源申请状态",["ticket"],["ticket":identifierArgument]),
    ("cancel","provisionCancel","取消尚未批准的资源申请",["ticket"],["ticket":identifierArgument])
]
func serveMCP() {
    var client = "MCP"
    var selectedProject: String?
    while let line = readLine() {
        var id: Any = NSNull()
        var reply: Object
        do {
            let msg = try decode(Data(line.utf8))
            guard let rpcID = msg["id"] else { continue }
            id = rpcID
            let method = try fieldCLI(msg,"method")
            var result: Object
            switch method {
            case "initialize":
                let params = msg["params"] as? Object
                let name = ((params?["clientInfo"] as? Object)?["name"] as? String ?? "").lowercased()
                let supported = [("codex","Codex"),("claude","Claude Code"),("opencode","OpenCode"),
                                 ("workbuddy","WorkBuddy"),("deepseek","DeepSeek Harness")]
                client = supported.first { name.contains($0.0) }?.1 ?? "MCP"
                let requested = params?["protocolVersion"] as? String ?? ""
                let versions = ["2025-11-25","2025-06-18","2025-03-26","2024-11-05"]
                result = ["protocolVersion":versions.contains(requested) ? requested : versions[0],"capabilities":["tools":Object()],"serverInfo":["name":"keyport","version":"0.1"]]
            case "ping": result = [:]
            case "tools/list":
                let tools = verbSchemas + provisionSchemas.map { ("resource_" + $0.0,$0.2,$0.3,$0.4) } +
                    projectSchemas.map { ("project_" + $0.0,$0.2,$0.3,$0.4) }
                result = ["tools":tools.map { name, desc, required, props -> Object in
                    ["name":"keyport_" + name,"description":desc,"inputSchema":["type":"object","properties":props,"required":required,"additionalProperties":false] as Object]
                }]
            case "tools/call":
                let params = msg["params"] as? Object ?? [:]
                let name = try fieldCLI(params,"name")
                guard let action = verbSchemas.first(where:{ "keyport_" + $0.0 == name })?.0 ??
                        provisionSchemas.first(where:{ "keyport_resource_" + $0.0 == name })?.1 ??
                        projectSchemas.first(where:{ "keyport_project_" + $0.0 == name })?.1 else { throw Failure("未知工具") }
                var args = params["arguments"] as? Object ?? [:]
                args["action"] = ["call_status":"callStatus","call_refresh":"refreshCall"][action] ?? action
                if action == "invoke" {
                    args["client"] = client
                    if args["projectID"] == nil { args["projectID"] = selectedProject }
                }
                do {
                    var progress: ((Object) -> Void)?
                    if args["operation"] as? String == "chatStream",
                       let token = (params["_meta"] as? Object)?["progressToken"], token is String || token is Int {
                        var seq = 0
                        progress = { chunk in
                            seq += 1
                            let event: Object = ["jsonrpc":"2.0","method":"notifications/progress",
                                                 "params":["progressToken":token,"progress":seq,"message":chunk["text"] ?? ""]]
                            printJSON(event)
                        }
                    }
                    let value: Object
                    if action == "projectUse" {
                        let id = try fieldCLI(args,"projectID")
                        if id != "unassigned" { _ = try rpc(["action":"projectDescribe","projectID":id]) }
                        selectedProject = id
                        value = ["projectID":id]
                    } else {
                        value = try rpc(args,progress:progress)
                    }
                    result = ["content":[["type":"text","text":String(decoding:try bytes(value),as:UTF8.self)]],
                              "structuredContent":value]
                } catch {
                    let details = failure(error)
                    result = ["isError":true,"content":[["type":"text","text":String(decoding:try bytes(details),as:UTF8.self)]],
                              "structuredContent":details]
                }
            default:
                reply = ["jsonrpc":"2.0","id":id,"error":["code":-32601,"message":"未知方法"]]
                print(String(decoding:try bytes(reply),as:UTF8.self)); fflush(stdout); continue
            }
            reply = ["jsonrpc":"2.0","id":id,"result":result]
        } catch { reply = ["jsonrpc":"2.0","id":id,"error":["code":-32602,"message":"无效请求"]] }
        if let data = try? bytes(reply) { print(String(decoding:data,as:UTF8.self)); fflush(stdout) }
    }
}
func printJSON(_ value: Object) {
    if let payload = try? bytes(value) { print(String(decoding:payload,as:UTF8.self)); fflush(stdout) }
}
func fieldCLI(_ object: Object,_ key: String) throws -> String {
    guard let value = object[key] as? String else { throw Failure("缺少字段") }
    return value
}
private func readJSONObject(_ source: String,limit: Int,tooLarge: String) throws -> Object {
    let file = source == "-" ? FileHandle.standardInput : try FileHandle(forReadingFrom:URL(fileURLWithPath:source))
    defer { if source != "-" { try? file.close() } }
    var buffer = Data()
    while let chunk = try file.read(upToCount:limit - buffer.count + 1), !chunk.isEmpty {
        buffer.append(chunk)
        try require(buffer.count <= limit,tooLarge)
    }
    return try decode(buffer)
}
private func readManifest(_ source: String) throws -> Object {
    try readJSONObject(source,limit:24 * 1024,tooLarge:"Manifest 超出 24 KiB")
}
private func resourceCommand(_ args: [String]) throws -> Object {
    guard args.count >= 2, let command = provisionSchemas.first(where:{ $0.0 == args[1] }) else {
        throw Failure("用法：keyport resource spec | capabilities | validate FILE|- | submit FILE|- --request-id UUID | revise URI FILE|- --revision HASH --request-id UUID | status TICKET | cancel TICKET")
    }
    var message: Object = ["action":command.1]
    switch (command.0,args.count) {
    case ("spec",2),("capabilities",2): break
    case ("validate",3): message["manifest"] = try readManifest(args[2])
    case ("submit",5) where args[3] == "--request-id":
        message["manifest"] = try readManifest(args[2])
        message["requestID"] = args[4]
    case ("revise",8) where args[4] == "--revision" && args[6] == "--request-id":
        message["uri"] = args[2]
        message["manifest"] = try readManifest(args[3])
        message["revision"] = args[5]
        message["requestID"] = args[7]
    case ("status",3),("cancel",3): message["ticket"] = args[2]
    default: throw Failure("Resource Builder 参数不完整。运行 keyport resource 查看用法。")
    }
    return message
}
private func projectCLI(_ args: [String]) throws -> Object {
    let cwd = FileManager.default.currentDirectoryPath
    switch (args.dropFirst().first ?? "",args.count) {
    case ("list",2): return ["action":"projectList"]
    case ("resolve",2),("resolve",3): return ["action":"projectResolve","directory":args.count == 3 ? args[2] : cwd]
    case ("create",3),("create",4): return ["action":"projectCreate","name":args[2],"directory":args.count == 4 ? args[3] : cwd]
    case ("bind",4): return ["action":"projectBind","projectID":args[2],"uri":args[3]]
    case ("assign",4): return ["action":"projectAssign","projectID":args[2],"receiptID":args[3]]
    case ("describe",3): return ["action":"projectDescribe","projectID":args[2]]
    case ("status",3): return ["action":"projectStatus","id":args[2]]
    default: throw Failure("用法：keyport project list | resolve [DIR] | create NAME [DIR] | bind ID URI | assign ID RECEIPT | describe ID | status ID")
    }
}
@main struct CLI {
    static func main() {
        do {
            var args = Array(CommandLine.arguments.dropFirst())
            var requestID: String?
            var projectID: String?
            while ["invoke","stream","propose"].contains(args.first ?? ""),args.count >= 5,
                  ["--request-id","--project"].contains(args[args.count - 2]) {
                if args[args.count - 2] == "--project" {
                    try require(projectID == nil,"项目参数重复")
                    projectID = args.last
                } else {
                    try require(args.first != "propose","固定程序提案不接受请求 ID 参数")
                    try require(requestID == nil,"请求 ID 参数重复")
                    requestID = args.last
                }
                args.removeLast(2)
            }
            var msg: Object
            switch (args.first ?? "",args.count) {
            case ("mcp",1): serveMCP(); return
            case ("resource",_): msg = try resourceCommand(args)
            case ("project",_): msg = try projectCLI(args)
            case ("stream",3):
                msg = ["action":"invoke","uri":args[1],"operation":"chatStream","input":try decode(Data(args[2].utf8)),"client":"CLI"]
                msg["directory"] = FileManager.default.currentDirectoryPath
                msg["projectID"] = projectID
                msg["requestID"] = requestID
                let result = try rpc(msg,progress:printJSON)
                printJSON(["event":"result","result":result])
                return
            case ("list",1): msg = ["action":"list"]
            case ("describe",2): msg = ["action":"describe","uri":args[1]]
            case ("result",2): msg = ["action":"result","ticket":args[1]]
            case ("calls",1): msg = ["action":"calls"]
            case ("calls",2): msg = ["action":"calls","uri":args[1]]
            case ("call-status",2): msg = ["action":"callStatus","receiptID":args[1]]
            case ("call-refresh",2): msg = ["action":"refreshCall","receiptID":args[1]]
            case ("doctor",1): msg = ["action":"doctor"]
            case ("doctor",2): msg = ["action":"doctor","uri":args[1]]
            case ("invoke",3),("invoke",4):
                msg = ["action":"invoke","uri":args[1],"operation":args[2],"input":try decode(Data((args.count == 4 ? args[3] : "{}").utf8))]
            case ("invoke",5) where args[3] == "--input":
                msg = ["action":"invoke","uri":args[1],"operation":args[2],
                       "input":try readJSONObject(args[4],limit:invokeMessageLimit,tooLarge:"调用输入超出 1 MiB")]
            case ("propose",5):
                let url = URL(fileURLWithPath:args[4])
                let source = try String(contentsOf:url,encoding:.utf8)
                msg = ["action":"propose","uri":args[1],"operation":args[2],"input":try decode(Data(args[3].utf8)),"source":source]
                msg["directory"] = FileManager.default.currentDirectoryPath
                msg["projectID"] = projectID
            default: throw Failure("用法：keyport doctor [URI] | list | describe URI | invoke URI OP [JSON | --input FILE|-] [--request-id UUID] [--project ID] | calls [URI] | call-status ID | call-refresh ID | stream URI JSON | propose URI OP JSON FILE.mjs | result TICKET | resource | project | mcp")
            }
            if msg["action"] as? String == "invoke" {
                msg["client"] = "CLI"
                msg["requestID"] = requestID
                msg["directory"] = FileManager.default.currentDirectoryPath
                msg["projectID"] = projectID
            }
            print(String(decoding:try bytes(rpc(msg)),as:UTF8.self))
        } catch {
            FileHandle.standardError.write((try? bytes(failure(error))) ?? Data())
            FileHandle.standardError.write(Data([10]))
            exit(1)
        }
    }
}
