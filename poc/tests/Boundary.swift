import Foundation
import Darwin

func denied(_ body: () throws -> Void) throws {
    do { try body() } catch { return }
    throw Failure("预期拒绝，实际放行")
}
@main struct Boundary {
    static func main() {
        do { try run() }
        catch { print("FAIL",failure(error)); exit(1) }
    }
    static func run() throws {
        let args = CommandLine.arguments
        if args.count == 4 && args[1] == "probe" {
            let canRead = (try? Vault(service:args[2]).read(args[3])) != nil
            print(canRead ? "其他签名可读" : "其他签名被拒绝")
            exit(canRead ? 1 : 0)
        }
        if args.count == 2 && args[1] == "xpc" {
            try require(try rpc(["action":"list"])["resources"] != nil,"测试进程无法连接公共 XPC")
            try denied { _ = try rpc(["action":"overview"]) }
            try denied { _ = try rpc(["action":"overview"],admin:true) }
            print("PASS 公共 XPC 拒绝管理操作，管理 XPC 拒绝其他签名")
            return
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kp-" + UUID().uuidString.prefix(10))
        let service = "org.keyport.test." + UUID().uuidString, vault = Vault(service:service)
        var cleanup = ["phase-one-paid-reservation"]
        defer { for id in cleanup { vault.remove(id) }; try? FileManager.default.removeItem(at:root) }
        let secret = UUID().uuidString + UUID().uuidString
        var submissions = 0
        let engine = try Engine(root:root, service:service) { url, header, body, socket, limit in
            if socket != nil { return try request(url,header:header,body:body,socket:socket,limit:limit) }
            try require(header == "Authorization: Token " + secret,"注入失败")
            if url.contains("/ent/v2/tasks?pager.pagesz=1") { return try bytes(["tasks":[]]) }
            submissions += 1
            throw Failure("模拟上游在接收后超时")
        }
        defer { try? engine.control?.fileHandleForWriting.close() }
        let r = try engine.handle(["action":"invoke","uri":demoURI,"operation":"inspect","input":Object()],admin:false)
        try require(r["studio"] as? String == "青禾","独立上游未收到合成凭证")
        try require(try bytes(r).range(of:Data(engine.fixtureSecret.utf8)) == nil,"公开响应包含凭证")
        print("PASS HTTP 受控上游验证临出站注入")
        try denied { _ = try engine.handle(["action":"add"],admin:false) }
        try denied { _ = try engine.handle(["action":"invoke","uri":demoURI,"operation":"inspect","input":["url":"https://example.com"]],admin:false) }
        try denied { _ = try verifiedJSON(bytes(["nested":[secret]]),secret:secret) }
        try denied { _ = try verifiedJSON(bytes(["encoded":Data(secret.utf8).base64EncodedString()]),secret:secret) }
        try denied { _ = try mediaURL("http://example.com/asset") }
        try denied { _ = try request("https://127.0.0.1/") }
        for ip: UInt32 in [0,0x7f000001,0x0a000001,0xa9fea9fe,0xc0a80101,0x64400001,0xcb00710a] {
            try require(kp_public_ipv4(ip)==0,"私有地址被接受")
        }
        try require(kp_public_ipv4(0x01010101)==1,"公网地址错误")
        print("PASS 公共管理面、操作参数、响应回显、实际连接地址和下载协议检查")
        let added = try engine.handle(["action":"add","provider":"vidu","slug":"controlled","secret":secret],admin:true)
        let uri = try field(added,"uri"), resource = try engine.resource(uri), account = try field(resource,"credentialRef")
        cleanup.append(account)
        let probe = Process()
        probe.executableURL = macDir.appendingPathComponent("other-identity")
        probe.arguments = ["probe",service,account]
        try probe.run(); probe.waitUntilExit()
        try require(probe.terminationStatus == 0,"同用户其他二进制可读钥匙串")
        print("PASS 合成凭证钥匙串隔离")
        let proposal = try engine.handle(["action":"propose","uri":demoURI,"operation":"inspect","input":Object(),"source":"if (Object.keys(process.env).some(k => /KEY|TOKEN|SECRET|PASSWORD/.test(k))) process.exit(2);\n" + (try String(contentsOf:assets.appendingPathComponent("examples/read-studio.mjs"),encoding:.utf8))],admin:false)
        let id = try field(proposal,"ticket"); cleanup.append("grant-" + id)
        _ = try engine.approve(["id":id])
        try denied { _ = try engine.handle(["action":"run","id":id],admin:false) }
        _ = try engine.runGrant(id)
        var tampered = try engine.db.get("grant",id)!
        tampered["source"] = "process.exit(0)"
        try engine.db.put("grant",id,tampered)
        try denied { _ = try engine.runGrant(id) }
        _ = try engine.handle(["action":"revoke","id":id],admin:true)
        try denied { _ = try engine.runGrant(id) }
        print("PASS 固定程序管道、越权启动拒绝、快照修改与撤销")
        let videoInput: Object = ["prompt":"一只白色纸船"]
        try denied { _ = try engine.execute(resource,"createVideo",videoInput,paid:false) }
        try denied { _ = try engine.execute(resource,"createVideo",videoInput,paid:true) }
        try require(submissions == 1,"超时案例未进入传输层")
        let restarted = try Engine(root:root,service:service) { _,_,_,_,_ in submissions += 1; return Data() }
        try denied { _ = try restarted.execute(resource,"createVideo",videoInput,paid:true) }
        try require(submissions == 1,"预算占位未能阻止重试")
        var changed = resource; changed["origin"] = "https://example.com"
        try denied { _ = try engine.execute(changed,"getVideo",[:],paid:false) }
        print("PASS 结果未知、跨实例预算占位、目标主机绑定")
        let receiptTime = try decode(vault.read("phase-one-paid-reservation"))["time"] as! Int
        var matchesCount = 0, downloads = 0
        let reconciler = try Engine(root:root,service:service) { url,header,body,_,_ in
            try require(body == nil,"只读恢复出现 POST")
            if url.hasPrefix("https://api.vidu.com/ent/v2/tasks?") {
                try require(url.contains("created_at.from") && header == "Authorization: Token " + secret,"核对窗口或鉴权错误")
                let task: Object = ["id":"test-only","model":"viduq1","prompt":videoInput["prompt"]!,"created_at":ISO8601DateFormatter().string(from:Date(timeIntervalSince1970:Double(receiptTime)))]
                return try bytes(["tasks":Array(repeating:task,count:matchesCount)])
            }
            if url == "https://api.vidu.com/ent/v2/tasks/test-only/creations" {
                return try bytes(["state":"success","credits":80,"creations":[["url":"https://example.com/video.mp4?signature=test"]]])
            }
            try require(url.hasPrefix("https://example.com/video.mp4") && header == nil,"媒体请求错误地携带凭证")
            downloads += 1
            return Data([0,0,0,20]) + Data("ftypisom00000000".utf8)
        }
        try denied { _ = try reconciler.execute(resource,"getVideo",[:],paid:false) }
        matchesCount = 2
        try denied { _ = try reconciler.execute(resource,"getVideo",[:],paid:false) }
        matchesCount = 1
        let recovered = try reconciler.execute(resource,"getVideo",[:],paid:false)
        try require(downloads == 1 && recovered["sha256"] != nil && submissions == 1, "恢复过程中出现重复提交或文件未保存")
        print("PASS 仅 GET 核对原任务、零匹配与多匹配拒绝、媒体下载不带凭证")
        let free = try Engine(root:root,service:service) { url,header,body,_,_ in
            try require(url == "https://example.com/read" && body==nil && header=="X-Api-Key: " + secret,"自定义端点或鉴权发生变化")
            return try bytes(["data":"ready","access_token":"hidden","asset":"https://example.com/a?signature=private"])
        }
        let config: Object = ["action":"add","provider":"custom","slug":"single","secret":secret,"origin":"https://example.com","path":"/read","header":"X-Api-Key","docs":"https://example.com/docs","localAccess":true]
        let once = try free.handle(config,admin:true)
        let freeURI = try field(once,"uri")
        cleanup.append(try field(free.resource(freeURI),"credentialRef"))
        let invoke: Object = ["action":"invoke","uri":freeURI,"operation":"read","input":Object()]
        let freeResult = try free.handle(invoke,admin:false)
        try require(freeResult["data"] as? String=="ready" && freeResult["access_token"]==nil && freeResult["asset"] as? String=="https://example.com/a","导入授权或响应投影失败")
        let next = try Engine(root:root,service:service,transport:free.transport)
        try require(try next.handle(invoke,admin:false)["data"] as? String=="ready","导入授权未跨实例持久化")
        try denied { _ = try next.handle(["action":"access","enabled":true,"uri":freeURI],admin:false) }
        _ = try next.handle(["action":"access","enabled":false,"uri":freeURI],admin:true)
        try require(try next.handle(invoke,admin:false)["state"] as? String=="awaiting_approval","撤销后仍然直通")
        print("PASS 导入时一次授权、普通调用直接返回、重启可用、响应投影与桌面撤销")
        let invalid = try Engine(root:root,service:service) { _,_,_,_,_ in throw Failure("上游 HTTP 401") }
        try denied { _ = try invalid.handle(["action":"add","provider":"vidu","slug":"invalid","secret":secret,"localAccess":true],admin:true) }
        try require(try invalid.db.get("resource","keyport://api/invalid") == nil,"无效凭证仍被保存")
        print("PASS Vidu 导入验权失败时不保存、不生成")
        let dump = try Data(contentsOf:root.appendingPathComponent("catalog.sqlite"))
        try require(dump.range(of:Data(secret.utf8)) == nil && dump.range(of:Data(engine.fixtureSecret.utf8)) == nil,"数据库出现凭证")
        print("PASS SQLite 与审计未出现两枚合成凭证")
    }
}
