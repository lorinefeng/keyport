import Foundation

let verbSchemas: [(String,String,[String],Object)] = [
    ("list","发现本机 API 资源",[],[:]),
    ("describe","读取资源操作、输入与计价",["uri"],["uri":["type":"string"]]),
    ("invoke","调用指定操作；需要批准时返回 ticket",["uri","operation","input"],["uri":["type":"string"],"operation":["type":"string"],"input":["type":"object"]]),
    ("result","读取该提案或调用的结果",["ticket"],["ticket":["type":"string"]])
]
func serveMCP() {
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
                let requested = (msg["params"] as? Object)?["protocolVersion"] as? String ?? ""
                let versions = ["2025-11-25","2025-06-18","2025-03-26","2024-11-05"]
                result = ["protocolVersion":versions.contains(requested) ? requested : versions[0],"capabilities":["tools":Object()],"serverInfo":["name":"keyport","version":"0.1"]]
            case "ping": result = [:]
            case "tools/list":
                result = ["tools":verbSchemas.map { name, desc, required, props -> Object in
                    ["name":"keyport_" + name,"description":desc,"inputSchema":["type":"object","properties":props,"required":required,"additionalProperties":false] as Object]
                }]
            case "tools/call":
                let params = msg["params"] as? Object ?? [:]
                let name = try fieldCLI(params,"name")
                guard let schema = verbSchemas.first(where:{ "keyport_" + $0.0 == name }) else { throw Failure("未知工具") }
                var args = params["arguments"] as? Object ?? [:]
                args["action"] = schema.0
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
                    let value = try rpc(args,progress:progress)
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
@main struct CLI {
    static func main() {
        do {
            let args = Array(CommandLine.arguments.dropFirst())
            var msg: Object
            switch (args.first ?? "",args.count) {
            case ("mcp",1): serveMCP(); return
            case ("stream",3):
                msg = ["action":"invoke","uri":args[1],"operation":"chatStream","input":try decode(Data(args[2].utf8))]
                let result = try rpc(msg,progress:printJSON)
                printJSON(["event":"result","result":result])
                return
            case ("list",1): msg = ["action":"list"]
            case ("describe",2): msg = ["action":"describe","uri":args[1]]
            case ("result",2): msg = ["action":"result","ticket":args[1]]
            case ("invoke",3),("invoke",4):
                msg = ["action":"invoke","uri":args[1],"operation":args[2],"input":try decode(Data((args.count == 4 ? args[3] : "{}").utf8))]
            case ("propose",5):
                let url = URL(fileURLWithPath:args[4])
                let source = try String(contentsOf:url,encoding:.utf8)
                msg = ["action":"propose","uri":args[1],"operation":args[2],"input":try decode(Data(args[3].utf8)),"source":source]
            default: throw Failure("用法：keyport list | describe URI | invoke URI OP [JSON] | stream URI JSON | propose URI OP JSON FILE.mjs | result TICKET | mcp")
            }
            print(String(decoding:try bytes(rpc(msg)),as:UTF8.self))
        } catch {
            FileHandle.standardError.write((try? bytes(failure(error))) ?? Data())
            FileHandle.standardError.write(Data([10]))
            exit(1)
        }
    }
}
