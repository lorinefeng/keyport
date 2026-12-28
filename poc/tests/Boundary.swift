import Foundation
import Darwin
import ServiceManagement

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
        if args.dropFirst() == ["--live-station"] {
            try liveStation()
            return
        }
        if args.dropFirst() == ["--catalog"] {
            try catalogContract()
            return
        }
        if args.dropFirst() == ["--legacy-access"] {
            try legacyAccess()
            return
        }
        if args.dropFirst() == ["--local-access"] {
            try localAccess()
            return
        }
        if args.dropFirst() == ["--token-usage"] {
            try tokenUsage()
            return
        }
        if args.dropFirst() == ["--keychain-recovery"] {
            try keychainRecovery()
            return
        }
        if args.dropFirst() == ["--resource-editor"] {
            try resourceEditor()
            return
        }
        if args.dropFirst() == ["--resource-workflow"] {
            try resourceWorkflow()
            return
        }
        if args.dropFirst() == ["--gateway-registration"] {
            let statuses: [(SMAppService.Status,String)] = [
                (.notRegistered,"not_registered"), (.requiresApproval,"approval_required"),
                (.enabled,"registered"), (.notFound,"not_discovered")
            ]
            for (state, code) in statuses {
                let registration = GatewayRegistration(state)
                let details = failure(registration.connectionFailure)
                try require(details["code"] as? String == "gateway_unavailable" &&
                            details["registration"] as? String == code &&
                            (details["error"] as? String)?.hasPrefix(registration.summary) == true,
                            "后台注册状态转换失败")
            }
            try require(failure(Failure("一般操作失败"))["registration"] == nil,"普通错误增加了无关的后台状态")
            print("PASS macOS 后台注册状态与 CLI、MCP 共用的诊断码")
            return
        }
        if args.dropFirst() == ["--queued-revocation"] {
            try queuedRevocation()
            try responsiveDuringConnectionTest()
            try fixedProgramRevocation()
            return
        }
        if args.dropFirst() == ["--resource-archive"] {
            try resourceArchive()
            return
        }
        if args.dropFirst() == ["--generation-properties"] {
            try generationProperties()
            return
        }
        if args.count == 3 && args[1] == "--media-transfer" {
            try mediaTransferContract(args[2])
            return
        }
        if args.dropFirst() == ["--multipart"] {
            try multipartContract()
            return
        }
        if args.dropFirst() == ["--tailscale-egress"] {
            try require(kp_tailscale_ipv4(0x6466d401) == 1 && kp_tailscale_ipv4(0x0a000001) == 0,
                        "Tailscale IPv4 网段判定错误")
            let tailscale = [UInt8](arrayLiteral:0xfd,0x7a,0x11,0x5c,0xa1,0xe0,0,0,0,0,0,0,0,0,0,1)
            let lan = [UInt8](arrayLiteral:0xfd,0x00,0,0,0,0,0,0,0,0,0,0,0,0,0,1)
            try tailscale.withUnsafeBufferPointer { try require(kp_tailscale_ipv6($0.baseAddress) == 1,"Tailscale IPv6 前缀未放行") }
            try lan.withUnsafeBufferPointer { try require(kp_tailscale_ipv6($0.baseAddress) == 0,"其他 ULA 被错误放行") }
            print("PASS Tailscale CGNAT 与专用 ULA 出站策略")
            return
        }
        if args.count == 3 && args[1] == "--provisioning" {
            try provisioningContract(args[2])
            return
        }
        if args.count == 3 && args[1] == "--private-api" {
            try privateAPI(args[2])
            return
        }
        if args.count == 3 && args[1] == "--manifest-probe" {
            try manifestProbe(args[2])
            return
        }
        if args.count == 3 && args[1] == "--model-access" {
            try modelAccess(args[2])
            return
        }
        if args.count == 4 && args[1] == "probe" {
            let result = Result { try Vault(service:args[2]).read(args[3]) }
            guard case .failure(let error) = result, (error as? Failure)?.code == "keychain_access_denied" else {
                throw Failure("其他签名读取未得到预期的系统访问拒绝")
            }
            print("其他签名被无交互拒绝")
            return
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
        let engine = try Engine(root:root, service:service) { url, header, body, socket, limit, _ in
            if socket != nil { return try request(url,header:header,body:body,socket:socket,limit:limit) }
            try require(header == "Authorization: Token " + secret,"注入失败")
            if url.contains("/ent/v2/tasks?pager.pagesz=1") { return try bytes(["tasks":[]]) }
            submissions += 1
            throw Failure("模拟上游在接收后超时")
        }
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
        let restarted = try Engine(root:root,service:service) { _,_,_,_,_,_ in submissions += 1; return Data() }
        try denied { _ = try restarted.execute(resource,"createVideo",videoInput,paid:true) }
        try require(submissions == 1,"预算占位未能阻止重试")
        var changed = resource; changed["origin"] = "https://example.com"
        try denied { _ = try engine.execute(changed,"getVideo",[:],paid:false) }
        print("PASS 结果未知、跨实例预算占位、目标主机绑定")
        let receiptTime = try decode(vault.read("phase-one-paid-reservation"))["time"] as! Int
        let media = try Data(contentsOf:URL(fileURLWithPath:args[1]))
        var matchesCount = 0, downloads = 0, detailQueries = 0
        var taskDetails: Object = ["id":"test-only","state":"success","credits":80]
        var responseVideo = Data([0,0,0,20]) + Data("ftypisom00000000".utf8)
        let reconciler = try Engine(root:root,service:service,videoDownload:videoFixture { url in
            try require(url.hasPrefix("https://example.com/video.mp4"),"恢复使用了非预期的下载地址")
            downloads += 1
            return responseVideo
        }) { url,header,body,_,_,_ in
            try require(body == nil,"只读恢复出现 POST")
            if url.hasPrefix("https://api.vidu.com/ent/v2/tasks?") {
                try require(url.contains("created_at.from") && header == "Authorization: Token " + secret,"核对窗口或鉴权错误")
                let task: Object = ["id":"test-only","model":"viduq1","prompt":videoInput["prompt"]!,"created_at":ISO8601DateFormatter().string(from:Date(timeIntervalSince1970:Double(receiptTime)))]
                return try bytes(["tasks":Array(repeating:task,count:matchesCount)])
            }
            if url == "https://api.vidu.com/ent/v2/tasks/test-only/creations" {
                detailQueries += 1
                return try bytes(taskDetails)
            }
            throw Failure("原任务恢复发出了意外请求")
        }
        try denied { _ = try reconciler.execute(resource,"getVideo",[:],paid:false) }
        matchesCount = 2
        try denied { _ = try reconciler.execute(resource,"getVideo",[:],paid:false) }
        matchesCount = 1
        try denied { _ = try reconciler.execute(resource,"getVideo",[:],paid:false) }
        taskDetails["creations"] = [["url":"https://example.com/video.mp4?signature=test"]]
        taskDetails["id"] = "another-task"
        try denied { _ = try reconciler.execute(resource,"getVideo",[:],paid:false) }
        try require(downloads == 0,"任务不匹配或无媒体仍访问下载地址")
        taskDetails["id"] = "test-only"
        try denied { _ = try reconciler.execute(resource,"getVideo",[:],paid:false) }
        try require(try FileManager.default.contentsOfDirectory(atPath:root.appendingPathComponent("assets").path).isEmpty,"无效视频落盘")
        responseVideo = media
        let recovered = try reconciler.execute(resource,"getVideo",[:],paid:false)
        try require(downloads == 2 && recovered["sha256"] as? String == digest(media) && submissions == 1, "恢复过程中出现重复提交或文件未保存")
        try require(recovered["decodedFrames"] as? Int == 60 && recovered["width"] as? Int == 1920 &&
                    recovered["height"] as? Int == 1080 && recovered["seconds"] as? Double == 5,"视频未完整解码")
        print("PASS 仅 GET 核对原任务、零匹配与多匹配拒绝、媒体下载不带凭证")
        print("PASS 任务号不符、空产物、伪 MP4 拒绝；受控 H.264 视频 1920×1080、5 秒、60 帧完整解码")
        // 重现付费程序已经执行、此后用户只查询原任务的状态。
        let proposed = try reconciler.handle(["action":"propose","uri":uri,"operation":"createVideo","input":videoInput,"source":"// 测试中不启动创建程序"],admin:false)
        let paidID = try field(proposed,"ticket")
        cleanup.append("grant-" + paidID)
        _ = try reconciler.approve(["id":paidID,"quoteConfirmed":true])
        try reconciler.db.remove("schedule",paidID)
        try reconciler.db.put("result",paidID,["state":"failed"])
        taskDetails["state"] = "processing"
        let pendingVideo = try reconciler.handle(["action":"recover","id":paidID],admin:true)
        try require((pendingVideo["result"] as? Object)?["state"] as? String == "processing","已知任务未查询进度")
        var poll = try reconciler.db.get("reconciliation",paidID)!
        try require(poll["nextQuery"] as? Int != nil,"查询没有安排只读轮询")
        let beforeDue = detailQueries
        try reconciler.tick()
        try require(detailQueries == beforeDue,"未到轮询时间即重复访问上游")
        poll["nextQuery"] = now() - 1
        try reconciler.db.put("reconciliation",paidID,poll)
        taskDetails["state"] = "success"
        let resumed = try Engine(root:root,service:service,videoDownload:reconciler.videoDownload,transport:reconciler.transport)
        try resumed.tick()
        try resumed.tick()
        let final = try resumed.handle(["action":"result","ticket":paidID],admin:false)
        try require((final["result"] as? Object)?["sha256"] as? String == digest(media) &&
                    detailQueries == beforeDue + 1 && submissions == 1,"重启恢复未结束或出现额外请求")
        print("PASS 桌面原任务 GET、重启继续轮询、返回可播放产物、终态停止")
        try acceptedVideo(in:root.appendingPathComponent("accepted"),media:media)
        let free = try Engine(root:root,service:service) { url,header,body,_,_,_ in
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
        try denied { _ = try next.handle(["action":"rename","displayName":"更名","uri":freeURI],admin:false) }
        let renamed = try next.handle(["action":"rename","displayName":"日常查询","uri":freeURI],admin:true)
        try require(renamed["uri"] as? String == freeURI && renamed["displayName"] as? String == "日常查询","显示名称变更影响寻址")
        let stillReady = try next.handle(invoke,admin:false)
        try require(stillReady["data"] as? String == "ready","更名破坏凭证绑定")
        let authorizedResource = try next.resource(freeURI)
        try denied { try next.changeResource(authorizedResource,policy:next.localAccessPolicy(authorizedResource)) { throw Failure("中断事务") } }
        try require(try next.preauthorized(authorizedResource,"read") != nil,"失败的资源事务破坏旧授权")
        // 不设每日总次数就是不限：已经记了 120 次的调用记录不再被拦截。
        try next.db.put("direct-usage",freeURI+"/read",["day":now()/86400,"used":120])
        let auditedCount = try next.db.all("audit").count
        try require(try next.handle(invoke,admin:false)["data"] as? String == "ready","未设上限时仍被写死的每日上限拦截")
        try require(try next.db.all("audit").count == auditedCount + 1,"不限次数的调用未记录")
        // 用户自己填的每日总次数照常生效，并计入此前已发生的调用；重新授权不能清零。
        _ = try next.handle(["action":"access","enabled":true,"uri":freeURI,
                             "options":["operations":["read"],"dailyLimit":121]],admin:true)
        try denied { _ = try next.handle(invoke,admin:false) }
        try denied { _ = try next.handle(["action":"access","enabled":true,"uri":freeURI],admin:false) }
        _ = try next.handle(["action":"access","enabled":false,"uri":freeURI],admin:true)
        try require(try next.handle(invoke,admin:false)["state"] as? String=="awaiting_approval","撤销后仍然直通")
        var share = config
        share["slug"] = "shared"
        share["secret"] = nil
        share["shareCredentialFrom"] = freeURI
        try denied { _ = try next.handle(share,admin:false) }
        var wrongOrigin = share
        wrongOrigin["origin"] = "https://different.example.com"
        try denied { _ = try next.handle(wrongOrigin,admin:true) }
        let second = try next.handle(share,admin:true)
        let secondURI = try field(second,"uri")
        let secondReference = try field(next.resource(secondURI),"credentialRef")
        let ownReference = try field(authorizedResource,"credentialRef")
        let stored = try decode(vault.read(secondReference))
        try require(stored["shared"] as? String == ownReference && stored["secret"] == nil,"重复保存了共享凭证")
        _ = try next.handle(["action":"retire","uri":freeURI],admin:true)
        let recoveredShared = try next.handle(["action":"restoreCredentialAccess","uri":secondURI],admin:true)
        try require(recoveredShared.keys.sorted() == ["message"] && bytes(decode(vault.read(secondReference))) == bytes(stored),
                    "恢复更改了共享凭证绑定")
        let sharedCall = try next.handle(["action":"invoke","uri":secondURI,"operation":"read"],admin:false)
        try require(sharedCall["data"] as? String == "ready","原资源退役时丢失仍被引用的凭证")
        _ = try next.handle(["action":"retire","uri":secondURI],admin:true)
        try denied { _ = try vault.read(ownReference) }
        try denied { _ = try next.handle(config,admin:true) }
        print("PASS 同端点共享凭证、跨主机阻断和最后一个引用退役清理")
        print("PASS 名称可改、旧 URI 不可复用、用户设定的每日总次数不可通过重新授权重置、中断事务保留旧授权")
        print("PASS 导入时一次授权、普通调用直接返回、重启可用、响应投影与桌面撤销")
        let invalid = try Engine(root:root,service:service) { _,_,_,_,_,_ in throw Failure("上游 HTTP 401") }
        try denied { _ = try invalid.handle(["action":"add","provider":"vidu","slug":"invalid","secret":secret,"localAccess":true],admin:true) }
        try require(try invalid.db.get("resource","keyport://api/invalid") == nil,"无效凭证仍被保存")
        print("PASS Vidu 导入验权失败时不保存、不生成")
        let dump = try Data(contentsOf:root.appendingPathComponent("catalog.sqlite"))
        try require(dump.range(of:Data(secret.utf8)) == nil && dump.range(of:Data(engine.fixtureSecret.utf8)) == nil,"数据库出现凭证")
        print("PASS SQLite 与审计未出现两枚合成凭证")
    }

    static func queuedRevocation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let service = "org.keyport.test.revoke." + UUID().uuidString
        let secret = UUID().uuidString
        let resource = "keyport://api/main-model", unrelated = "keyport://api/other-model"
        let started = DispatchSemaphore(value:0), release = DispatchSemaphore(value:0)
        let sentLock = NSLock()
        var sent = [String]()
        let engine = try Engine(root:root,service:service) { _,header,body,_,_,_ in
            try require(header == "Authorization: Bearer " + secret,"排队调用未使用绑定凭证")
            guard let prompt = (body?["messages"] as? [Object])?.first?["content"] as? String else { throw Failure("无有效输入") }
            sentLock.lock()
            sent.append(prompt)
            sentLock.unlock()
            if prompt == "阻塞中的请求" {
                started.signal()
                try require(release.wait(timeout:.now() + .seconds(6)) == .success,"测试未释放上游")
            }
            return try bytes(["choices":[["message":["content":prompt]]]])
        }
        let gateway = try GatewayDispatch(engine,resourceLimit:1)
        defer {
            release.signal()
            try? engine.queue.sync {
                for uri in [resource,unrelated] { _ = try engine.handle(["action":"retire","uri":uri],admin:true) }
            }
            try? FileManager.default.removeItem(at:root)
        }
        for slug in ["main-model","other-model"] {
            _ = try engine.handle(["action":"add","provider":"openai-compatible","origin":"https://example.com/v1",
                                   "slug":slug,"secret":secret,"localAccess":true],admin:true)
        }
        func call(_ uri: String,_ prompt: String) -> Object {
            ["action":"invoke","uri":uri,"operation":"chat","input":["model":"fixture","prompt":prompt]]
        }
        let live = DispatchSemaphore(value:0), cancelled = DispatchSemaphore(value:0), outside = DispatchSemaphore(value:0)
        var runningResult: Result<Object,Error>?, deniedResult: Result<Object,Error>?, otherResult: Result<Object,Error>?
        gateway.submit(call(resource,"阻塞中的请求"),admin:false) { runningResult = $0; live.signal() }
        try require(started.wait(timeout:.now() + .seconds(2)) == .success,"请求未到达上游")
        func control(_ message: Object, admin: Bool) throws -> Result<Object,Error> {
            let signal = DispatchSemaphore(value:0)
            var result: Result<Object,Error>?
            gateway.submit(message,admin:admin) { result = $0; signal.signal() }
            try require(signal.wait(timeout:.now() + .seconds(2)) == .success,"更新测试控制请求超时")
            guard let result else { throw Failure("缺少更新测试回执") }
            return result
        }
        let prepare: Object = ["action":"prepareForUpdate"]
        guard case .failure(let busy) = try control(prepare,admin:true),
              (busy as? Failure)?.code == "gateway_busy" else { throw Failure("安装准备中断了活动调用") }
        gateway.submit(call(resource,"应被撤销的排队请求"),admin:false) { deniedResult = $0; cancelled.signal() }
        gateway.submit(call(unrelated,"另一资源的排队请求"),admin:false) { otherResult = $0; outside.signal() }
        engine.queue.sync {}
        let revoked = DispatchSemaphore(value:0)
        var revokedResult: Result<Object,Error>?
        gateway.submit(["action":"access","uri":resource,"enabled":false],admin:true) { revokedResult = $0; revoked.signal() }
        try require(revoked.wait(timeout:.now() + .seconds(2)) == .success,"进行中的上游请求阻塞了撤销")
        try require(try revokedResult?.get()["access"] as? String == "approval","撤销未更新资源授权")
        try require(cancelled.wait(timeout:.now() + .seconds(1)) == .success,"撤销未清除待执行请求")
        guard case .failure(let error) = deniedResult else { throw Failure("撤销后仍向排队请求返回成功") }
        try require((error as? Failure)?.code == "authorization_revoked","没有返回明确的撤销状态")
        try require(live.wait(timeout:.now()) == .timedOut && outside.wait(timeout:.now() + .seconds(2)) == .success,
                    "慢请求阻塞了其他资源")
        release.signal()
        try require(live.wait(timeout:.now() + .seconds(2)) == .success,"释放上游后原请求未完成")
        try require(try runningResult?.get()["text"] as? String == "阻塞中的请求" &&
                    otherResult?.get()["text"] as? String == "另一资源的排队请求","撤销错误影响了其他调用")
        try engine.queue.sync {
            let postRevoke = try engine.handle(call(resource,"撤销后的新请求"),admin:false)
            try require(postRevoke["state"] as? String == "awaiting_approval","撤销后新请求仍然直通")
            try require(try engine.db.get("direct-usage",resource + "/chat")?["used"] as? Int == 1,"排队取消消耗了调用额度")
        }
        try require(sent == ["阻塞中的请求","另一资源的排队请求"],"撤销后的请求到达了上游")
        try denied { _ = try control(prepare,admin:false).get() }
        try require(try control(prepare,admin:true).get()["state"] as? String == "ready_for_update","空闲网关无法准备更新")
        guard case .failure(let updating) = try control(call(unrelated,"更新期间不应出站"),admin:false),
              (updating as? Failure)?.code == "gateway_updating" else { throw Failure("准备更新后仍然接受上游调用") }
        try require(try control(["action":"list"],admin:false).get()["resources"] != nil,"更新准备阻塞了只读列表")
        try require(try control(["action":"cancelUpdatePreparation"],admin:true).get()["state"] as? String == "resumed",
                    "取消更新无法恢复网关")
        try require(sent.count == 2,"更新准备期间有新请求出站")
        print("PASS 更新准备等待活跃调用、阻止新出站并支持取消恢复")
        print("PASS 上游仍在等待时已撤销；排队请求未出站、未占用额度，其他资源正常")
    }

    static func responsiveDuringConnectionTest() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let uri = "keyport://api/slow-probe"
        let secret = UUID().uuidString
        let upstreamStarted = DispatchSemaphore(value:0), releaseUpstream = DispatchSemaphore(value:0)
        let probeFinished = DispatchSemaphore(value:0)
        let decisionBlocked = DispatchSemaphore(value:0), releaseDecision = DispatchSemaphore(value:0)
        let engine = try Engine(root:root,service:"org.keyport.test.probe." + UUID().uuidString) { url,header,_,_,_,_ in
            try require(url == "https://example.com/v1/models" && header == "Authorization: Bearer " + secret,
                        "连接测试未使用已保存的端点与凭证")
            upstreamStarted.signal()
            try require(releaseUpstream.wait(timeout:.now() + .seconds(10)) == .success,"复验未释放上游")
            throw Failure("上游响应超时",code:"upstream_transport")
        }
        defer {
            releaseDecision.signal()
            releaseUpstream.signal()
            try? engine.queue.sync { _ = try engine.handle(["action":"retire","uri":uri],admin:true) }
            try? FileManager.default.removeItem(at:root)
        }
        _ = try engine.handle(["action":"add","provider":"openai-compatible","origin":"https://example.com/v1",
                               "slug":"slow-probe","secret":secret],admin:true)
        let id = UUID().uuidString
        try engine.db.put(callReceiptKind,id,["receiptID":id,"uri":uri,"state":"succeeded","fingerprint":"internal"])
        let gateway = try GatewayDispatch(engine)
        func read(_ action: String,admin: Bool = false,additional: Object = [:]) throws -> Object {
            let done = DispatchSemaphore(value:0)
            var answer: Result<Object,Error>?
            gateway.submit(additional.merging(["action":action]) { _,new in new },admin:admin) {
                answer = $0
                done.signal()
            }
            try require(done.wait(timeout:.now() + .seconds(1)) == .success,"本地请求被上游阻塞")
            guard let answer else { throw Failure("缺少本地回执") }
            return try answer.get()
        }
        var probeResult: Result<Object,Error>?
        gateway.submit(["action":"testConnection","uri":uri],admin:true) {
            probeResult = $0
            probeFinished.signal()
        }
        try require(upstreamStarted.wait(timeout:.now() + .seconds(2)) == .success,"探测未抵达上游")
        try require(try read("list")["resources"] != nil && read("overview",admin:true)["catalog"] != nil,
                    "慢探测期间无法读取资源")
        engine.queue.async {
            decisionBlocked.signal()
            _ = releaseDecision.wait(timeout:.now() + .seconds(5))
        }
        try require(decisionBlocked.wait(timeout:.now() + .seconds(1)) == .success,"未进入串行队列阻塞场景")
        try require(try read("gatewayHealth",admin:true)["connected"] as? Bool == true,"忙碌时健康探针不可用")
        let rows = try read("calls")["calls"] as? [Object]
        let one = try read("callStatus",additional:["receiptID":id])
        try require(rows?.map { $0["receiptID"] as? String } == [id] && one["fingerprint"] == nil &&
                    one["state"] as? String == "succeeded","后台忙碌时原调用回执不可读")
        for filter in ["all","active","failed","assets","archived","all"] {
            let dashboard = try read("generationDashboard",admin:true,additional:["filter":filter])
            let ids = (dashboard["calls"] as? [Object])?.compactMap { $0["receiptID"] as? String }
            try require(ids == (filter == "all" ? [id] : []),"慢探测期间，资产筛选返回了过期或错误的快照")
        }
        try require(probeFinished.wait(timeout:.now()) == .timedOut,"探测过早结束，未覆盖请求并发")
        releaseDecision.signal()
        releaseUpstream.signal()
        try require(probeFinished.wait(timeout:.now() + .seconds(1)) == .success,"探测未正常完成")
        guard case .failure(let error) = probeResult, (error as? Failure)?.code == "upstream_transport" else {
            throw Failure("慢探测的连接错误未独立返回")
        }
        print("PASS 慢探测与资源读取隔离，决策队列阻塞时健康探针及历史回执仍可读")
    }

    static func resourceArchive() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let key = "Synthetic-" + UUID().uuidString
        let first = try Engine(root:root.appendingPathComponent("one"),service:"org.keyport.archive." + UUID().uuidString)
        let second = try Engine(root:root.appendingPathComponent("two"),service:"org.keyport.archive." + UUID().uuidString)
        defer {
            for engine in [first,second] {
                for row in (try? engine.db.all("access")) ?? [] {
                    if let seal = row["seal"] as? String { engine.vault.remove(seal) }
                }
                for row in (try? engine.db.all("resource") + engine.db.all(manifestResourceKind)) ?? [] {
                    if let ref = row["credentialRef"] as? String { engine.vault.remove(ref) }
                }
            }
            try? FileManager.default.removeItem(at:root)
        }
        let custom = "keyport://api/custom-saved"
        let manifestURI = "keyport://api/api-example-com"
        _ = try first.handle(["action":"add","provider":"custom","slug":"custom-saved","displayName":"我的接口",
                              "origin":"https://custom.example.com/v1","secret":key,"localAccess":true,
                              "operations":[["name":"find","method":"GET","path":"/items","fields":["q":"string"]]]],admin:true)
        _ = try first.handle(["action":"access","uri":custom,"enabled":true,"options":["operations":["find"],"dailyLimit":3]],admin:true)
        let spec = ResourceManifest.specification
        let manifest = spec["example"] as? Object ?? [:]
        let created = try first.handle(["action":"provisionSubmit","manifest":manifest,"requestID":UUID().uuidString],admin:false)
        let pending = try first.nextProvision()["draft"] as? Object ?? [:]
        _ = try first.approveProvision(["ticket":try field(created,"ticket"),"revision":try field(pending,"hash"),
                                        "operations":["readTask"],"secret":key])
        let command: Object = ["action":"exportResourceArchive"]
        try denied { _ = try first.handle(command,admin:false) }
        let exported = try first.handle(command,admin:true)["archive"] as? Object ?? [:]
        let serialized = try bytes(exported)
        for value in [key,"credentialRef","resourceHash"] {
            try require(serialized.range(of:Data(value.utf8)) == nil,"资源导出包含凭证或托管引用")
        }
        let importCommand: Object = ["action":"importResourceArchive","archive":exported]
        try denied { _ = try second.handle(importCommand,admin:false) }
        let preview = try second.handle(["action":"inspectResourceArchive","archive":exported],admin:true)
        try require(preview["importable"] as? Int == 2 && second.db.get("resource",custom) == nil,
                    "预览丢失资源或写入数据")
        try require(try second.handle(importCommand,admin:true)["importable"] as? Int == 2,"批量导入未保留资源")
        try require(try second.handle(importCommand,admin:true)["importable"] as? Int == 0,"重复导入覆盖了已有资源")
        let restored = try second.resource(custom)
        let ops = restored["customOperations"] as? [Object]
        try require(ops?.first?["path"] as? String == "/v1/items" && restored["credentialRef"] == nil &&
                    second.db.get("access",custom) == nil,"导入改变了操作路径或自动获取了授权")
        try require(try second.info(restored,includeConfiguration:true)["credentialRequired"] as? Bool == true &&
                    second.db.get("imported-access",custom)?["dailyLimit"] as? Int == 3,"缺少本机绑定状态或原授权设置")
        _ = try second.handle(["action":"editResource","provider":manifestProvider,"uri":manifestURI,"secret":key],admin:true)
        try require(try second.credential(second.resource(manifestURI)).secret == key,"导入的 Manifest 无法绑定本机钥匙串")
        print("PASS 资源跨库导出导入、原链接、操作与授权设置迁移、重复保护和本机凭证重绑")
    }

    static func fixedProgramRevocation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let service = "org.keyport.test.grant-revoke." + UUID().uuidString
        let uri = "keyport://api/fixed-revocation"
        var sent = 0
        let engine = try Engine(root:root,service:service) { _,_,_,_,_,_ in
            sent += 1
            return try bytes(["result":true])
        }
        let gateway = try GatewayDispatch(engine)
        defer {
            try? engine.queue.sync { _ = try engine.handle(["action":"retire","uri":uri],admin:true) }
            try? FileManager.default.removeItem(at:root)
        }
        _ = try engine.handle(["action":"add","provider":"custom","slug":"fixed-revocation",
                               "origin":"https://example.com/status","secret":UUID().uuidString],admin:true)
        let output = try engine.handle(["action":"propose","uri":uri,"operation":"read","input":Object(),
                                        "source":"setTimeout(() => console.log(JSON.stringify({operation:'read',input:{}})), 8000)"],admin:false)
        let id = try field(output,"ticket")
        _ = try engine.handle(["action":"approve","id":id],admin:true)
        let runFinished = DispatchSemaphore(value:0), revokeFinished = DispatchSemaphore(value:0)
        var runResult: Result<Object,Error>?, revokeResult: Result<Object,Error>?
        gateway.submit(["action":"run","id":id],admin:true) { runResult = $0; runFinished.signal() }
        let deadline = DispatchTime.now() + .seconds(3)
        while !engine.grantCancellation.isPreparing(id) && DispatchTime.now() < deadline {
            Thread.sleep(forTimeInterval:0.01)
        }
        try require(engine.grantCancellation.isPreparing(id),"固定程序尚未实际启动")
        gateway.submit(["action":"revoke","id":id],admin:true) { revokeResult = $0; revokeFinished.signal() }
        try require(revokeFinished.wait(timeout:.now() + .seconds(2)) == .success &&
                    runFinished.wait(timeout:.now() + .seconds(1)) == .success,"固定程序阻塞了撤销")
        try require(try revokeResult?.get()["state"] as? String == "revoked","固定授权未撤销")
        guard case .failure(let error) = runResult else { throw Failure("已撤销的固定程序返回成功") }
        try require((error as? Failure)?.code == "authorization_revoked" && sent == 0,"固定程序撤销后出站")
        try engine.queue.sync {
            try require(try engine.db.get("grant",id) == nil && engine.db.get("schedule",id) == nil &&
                        engine.db.get("usage",id) == nil,"固定授权撤销留下定时任务或占用了额度")
        }
        print("PASS 固定程序已经启动但尚未出站时可撤销；未发送上游、未占用额度")
    }

    static func legacyAccess() throws {
        // 来自构建 4（db6eaf8）的 Resource 与 Keychain 授权格式。
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let service = "org.keyport.test.legacy." + UUID().uuidString
        let uri = "keyport://api/legacy-model", credentialID = UUID().uuidString, seal = "access-" + UUID().uuidString
        let shortLabelSeal = "access-" + UUID().uuidString
        let secret = UUID().uuidString, rotated = UUID().uuidString
        let r: Object = ["version":1,"uri":uri,"provider":"openai-compatible","origin":"http://127.0.0.1:18081",
                         "path":"/v1","operation":"read","header":"Authorization","prefix":"Bearer ","docs":"",
                         "credentialRef":credentialID]
        let ops: [Object] = [
            ["name":"models","method":"GET","path":"/v1/models","input":Object(),"cost":"读取模型列表"],
            ["name":"chat","method":"POST","path":"/v1/chat/completions",
             "input":["model":"模型列表中的 ID","prompt":"用户消息，最长 8000 字节"],
             "cost":"由已配置服务处理，输出上限 512 Token"],
        ]
        let oldHash = digest(try bytes(r))
        let vault = Vault(service:service)
        defer {
            vault.remove(credentialID); vault.remove(seal); vault.remove(shortLabelSeal)
            try? FileManager.default.removeItem(at:root)
        }
        try vault.add(credentialID,bytes(["secret":secret,"binding":oldHash]))
        try vault.add(seal,bytes(["resourceHash":oldHash,"operations":ops,"scope":"localAgents"]))
        let legacy = try Store(root)
        try legacy.put("resource",uri,r)
        try legacy.put("access",uri,["seal":seal])
        var injected = [String]()
        let upgraded = try Engine(root:root,service:service) { url,header,body,_,_,_ in
            guard let header else { throw Failure("缺少鉴权") }
            injected.append(header)
            if url.hasSuffix("/models") && body == nil { return try bytes(["data":[["id":"legacy-model"]]]) }
            try require(url.hasSuffix("/chat/completions") && body?["stream"] as? Bool == false,"迁移改变了已授权的上游操作")
            return try bytes(["choices":[["message":["content":"合成升级回执"]]]])
        }
        let chat: Object = ["action":"invoke","uri":uri,"operation":"chat","input":["model":"legacy-model","prompt":"合成升级检查"]]
        let recovery: Object = ["action":"restoreCredentialAccess","uri":uri]
        try denied { _ = try upgraded.handle(recovery,admin:false) }
        let receipt = try upgraded.handle(recovery,admin:true)
        try require(receipt.keys.sorted() == ["message"],"恢复接口返回了额外字段")
        try require(try legacy.get("access",uri)?["seal"] as? String == seal &&
                    bytes(upgraded.resource(uri)) == bytes(r) && injected.isEmpty,"恢复修改了旧绑定或发起了上游调用")
        let info = try upgraded.handle(["action":"describe","uri":uri],admin:false)
        try require(info["uri"] as? String == uri && info["access"] as? String == "localAgents","旧引用或资源授权丢失")
        try require(try upgraded.handle(chat,admin:false)["text"] as? String == "合成升级回执","旧版普通对话未延续")
        try require(try upgraded.handle(["action":"invoke","uri":uri,"operation":"models"],admin:false)["models"] as? [String] == ["legacy-model"],
                    "旧版模型列表授权未延续")
        var stream = chat
        stream["operation"] = "chatStream"
        try require(try upgraded.handle(stream,admin:false)["state"] as? String == "awaiting_approval","旧授权静默扩大到流式请求")
        try require(injected == ["Authorization: Bearer " + secret,"Authorization: Bearer " + secret],"旧凭证绑定有误")
        var shippedOps = ops
        shippedOps[1]["input"] = ["model":"模型 ID","prompt":"用户消息，最长 8000 字节"]
        try vault.add(shortLabelSeal,bytes(["version":2,"resourceHash":oldHash,"operations":shippedOps,"scope":"localAgents"]))
        try upgraded.db.put("access",uri,["seal":shortLabelSeal])
        try require(try upgraded.handle(chat,admin:false)["text"] as? String == "合成升级回执","构建 6 的兼容授权丢失")
        let replacement: Object = ["action":"replace","slug":"legacy-model","provider":"openai-compatible","secret":rotated,"localAccess":true]
        try require(try upgraded.handle(replacement,admin:true)["uri"] as? String == uri,"换密钥影响旧 URI")
        try require(try upgraded.handle(chat,admin:false)["text"] as? String == "合成升级回执" &&
                    injected.last == "Authorization: Bearer " + rotated,"轮换后仍走旧凭证")
        try require(try upgraded.handle(stream,admin:false)["state"] as? String == "awaiting_approval","轮换凭证扩大了旧版授权")
        _ = try upgraded.handle(["action":"retire","uri":uri],admin:true)
        try require(try upgraded.db.get("direct-usage",uri + "/chat")?["used"] as? Int == 3,"兼容授权或轮换重置了当天额度")
        print("PASS 构建 4 与初版构建 6 的授权兼容、旧引用和额度保留、新操作需审批、凭证可轮换")
    }

    static func keychainRecovery() throws {
        let vault = Vault(service:"org.keyport.test.recovery." + UUID().uuidString)
        let value = Data(UUID().uuidString.utf8)
        try vault.add("original",value)
        defer { vault.remove("original") }
        try require(try vault.read("original") == value,"原凭证无法读取")
        do {
            _ = try vault.read("missing")
            throw Failure("缺失的钥匙串条目被视为可用")
        } catch let error as Failure {
            try require(error.code == "keychain_item_missing","缺失的钥匙串条目没有返回正确状态")
        }
        try require(try vault.read("original") == value,"检查缺失条目时改变了已保存凭证")
        print("PASS 钥匙串静默读取与缺失条目的诊断")
    }

    static func resourceEditor() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let uri = "keyport://api/editor-model"
        let geminiURI = "keyport://api/editor-gemini"
        let oldToken = UUID().uuidString, newToken = UUID().uuidString
        var requests = [String]()
        let engine = try Engine(root:root,service:"org.keyport.test.editor." + UUID().uuidString) { url,header,body,_,_,_ in
            if url.hasPrefix("https://generativelanguage.googleapis.com/") {
                try require(body == nil && header == "x-goog-api-key: " + oldToken,"分页预览改变了鉴权或方法")
                if url == "https://generativelanguage.googleapis.com/v1beta/models" {
                    return try bytes(["models":[["name":"models/first"]],"nextPageToken":"page-two"])
                }
                try require(url == "https://generativelanguage.googleapis.com/v1beta/models?pageToken=page-two","分页未沿用原地址")
                return try bytes(["models":[["name":"models/second"]]])
            }
            try require(body == nil && url.hasSuffix("/v1/models"),"编辑预览发送了非模型列表请求")
            let expected = url.hasPrefix("https://example.com/") ? oldToken : newToken
            try require(header == "Authorization: Bearer " + expected,"预览使用了错误地址的凭证")
            requests.append(url)
            return try bytes(["data":[["id":"model-a"],["id":"model-b"],["id":"model-a"]]])
        }
        defer {
            _ = try? engine.handle(["action":"retire","uri":uri],admin:true)
            _ = try? engine.handle(["action":"retire","uri":geminiURI],admin:true)
            try? FileManager.default.removeItem(at:root)
        }
        _ = try engine.handle(["action":"add","provider":modelProvider,"slug":"editor-model",
                               "origin":"https://example.com/v1","secret":oldToken,"localAccess":true],admin:true)
        let prior = try engine.resource(uri)
        let icons = ResourceIconChoice.brands + ResourceIconChoice.symbols
        try require(ResourceIconChoice.brands.count == 12 && ResourceIconChoice.symbols.count == 8 &&
                    Set(icons.map(\.id)).count == icons.count,"资源图标候选缺失或重复")
        let chooseIcon = ["action":"setResourceIcon","uri":uri,"resourceIcon":"image"]
        try denied { _ = try engine.handle(chooseIcon,admin:false) }
        try denied { _ = try engine.handle(["action":"setResourceIcon","uri":uri,"resourceIcon":"unknown"],admin:true) }
        _ = try engine.handle(chooseIcon,admin:true)
        func icon() throws -> String? {
            try engine.info(engine.resource(uri),includeConfiguration:true)["resourceIcon"] as? String
        }
        try require(try icon() == "image" && bytes(engine.resource(uri)) == bytes(prior) &&
                    engine.info(engine.resource(uri))["resourceIcon"] == nil && requests.isEmpty,
                    "更换图标应只写桌面展示配置")
        let test: Object = ["action":"testConnection","uri":uri]
        try denied { _ = try engine.handle(test,admin:false) }
        let discovered = try engine.handle(test,admin:true)
        try require(discovered["models"] as? [String] == ["model-a","model-b"],"已保存的模型列表不完整")
        var edit: Object = ["action":"editResource","provider":modelProvider,"slug":"editor-model",
                            "origin":"https://example.com/v1","displayName":"编辑后的模型",
                            "configurationRevision":digest(try bytes(prior))]
        try denied { _ = try engine.handle(edit,admin:false) }
        let renamed = try engine.handle(edit,admin:true)
        try require(renamed["displayName"] as? String == "编辑后的模型" &&
                    renamed["access"] as? String == "localAgents" &&
                    bytes(engine.resource(uri)) == bytes(prior),"仅改显示名时修改了连接或授权")
        try require(try icon() == "image","编辑资源名称清除了自定义图标")
        let presentation = try Store(root,readOnly:true).get("presentation",uri)
        try require(presentation?["resourceIcon"] as? String == "image","重新读取时丢失自定义图标")
        _ = try engine.handle(["action":"setResourceIcon","uri":uri,"resourceIcon":""],admin:true)
        try require(try icon() == nil && engine.info(engine.resource(uri))["displayName"] as? String == "编辑后的模型",
                    "恢复自动图标改变了显示名称")
        var draft = test
        draft["origin"] = "https://example.net/v1"
        try denied { _ = try engine.handle(draft,admin:true) }
        edit["origin"] = draft["origin"]
        try denied { _ = try engine.handle(edit,admin:true) }
        try require(requests.count == 1,"为空的凭证向新地址发送了请求")
        draft["secret"] = newToken
        _ = try engine.handle(draft,admin:true)
        try require(try bytes(engine.resource(uri)) == bytes(prior),"预览修改了已保存的连接")
        edit["secret"] = newToken
        let updated = try engine.handle(edit,admin:true)
        try require(updated["uri"] as? String == uri && updated["access"] as? String == "approval",
                    "换地址后资源链接变化或自动放行了旧授权")
        try denied { _ = try engine.handle(edit,admin:true) }
        _ = try engine.handle(["action":"access","uri":uri,"enabled":true],admin:true)
        _ = try engine.handle(["action":"invoke","uri":uri,"operation":"models"],admin:false)
        let summary = try engine.handle(["action":"resourceUsage","uri":uri],admin:true)
        try require((summary["summary"] as? [Object])?.first?["count"] as? Int == 1 &&
                    (summary["audit"] as? [Object])?.count == 1,"预览被计为业务用量或用量未按资源过滤")
        _ = try engine.handle(["action":"add","provider":"gemini","slug":"editor-gemini","secret":oldToken],admin:true)
        let paged = try engine.handle(["action":"testConnection","uri":geminiURI],admin:true)
        try require(paged["models"] as? [String] == ["models/first","models/second"],"编辑栏遗漏了后续页面的模型")
        print("PASS 已保存凭证预览、模型去重与分页、换地址需要 Token、URI 保留、授权失效和用量过滤")
    }

    static func resourceWorkflow() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let service = "org.keyport.test.workflow." + UUID().uuidString
        let uri = "keyport://api/workflow", publicURI = "keyport://api/workflow-public"
        let token = UUID().uuidString
        var requests = [String]()
        let engine = try Engine(root:root,service:service) { url,header,body,_,_,_ in
            requests.append(url)
            if url == "http://127.0.0.1:18080/status" {
                try require(header == nil && body == nil,"无鉴权服务收到请求头")
                return try bytes(["available":true])
            }
            try require(header == "Authorization: Bearer " + token,"未使用注册端点的凭证")
            if url == "http://127.0.0.1:18080/v1/models" {
                try require(body == nil,"模型发现应为只读")
                return try bytes(["data":[["id":"workflow-model"]]])
            }
            try require(url == "http://127.0.0.1:18080/v1/chat/completions" && body != nil,"意外的上游请求")
            return try bytes(["choices":[["message":["content":"workflow-ok"]]]])
        }
        defer {
            for id in [uri,publicURI] { _ = try? engine.handle(["action":"retire","uri":id],admin:true) }
            try? engine.finalizeRetiredResources()
            try? FileManager.default.removeItem(at:root)
        }
        let add: Object = ["action":"add","provider":"custom","slug":"workflow","discoverModels":true,
                           "origin":"http://127.0.0.1:18080/v1","secret":token,"localAccess":true]
        let configuration = try engine.handle(add,admin:true)
        try require(configuration["discoveryStatus"] as? String == "pending" && requests.isEmpty,"保存依赖上游测试")
        let chat: Object = ["action":"invoke","uri":uri,"operation":"chat","input":["model":"workflow-model","prompt":"hello"]]
        try denied { _ = try engine.handle(chat,admin:false) }
        try require(requests.isEmpty,"未发现模型便发送了生成请求")
        _ = try engine.handle(["action":"invoke","uri":uri,"operation":"models"],admin:false)
        try require(try engine.handle(chat,admin:false)["text"] as? String == "workflow-ok","首次发现后未按已有授权调用")
        let credential = try field(engine.resource(uri),"credentialRef")
        let removal: Object = ["action":"retire","uri":uri,"undoable":true]
        _ = try engine.handle(removal,admin:true)
        try denied { _ = try engine.handle(chat,admin:false) }
        try denied { _ = try engine.handle(["action":"restoreRetiredResource","uri":uri],admin:false) }
        let restored = try engine.handle(["action":"restoreRetiredResource","uri":uri],admin:true)
        try require(restored["state"] as? String == "restored" && engine.info(engine.resource(uri))["access"] as? String == "localAgents","撤销未保存原授权")
        _ = try engine.handle(removal,admin:true)
        try engine.db.put("retired-undo",uri,["uri":uri,"until":now() - 1])
        let restarted = try Engine(root:root,service:service)
        try restarted.finalizeRetiredResources()
        try denied { _ = try restarted.handle(["action":"restoreRetiredResource","uri":uri],admin:true) }
        try denied { _ = try restarted.vault.read(credential) }
        try denied { _ = try restarted.handle(add,admin:true) }

        let spec: Object = ["openapi":"3.1.0","servers":[["url":"http://127.0.0.1:18080"]],
                            "paths":["/status":["get":["operationId":"getStatus"]],"/outside":["post":["$ref":"https://example.com/operation"]]]]
        let imported = try ImportedOperationList(bytes(spec),address:"http://127.0.0.1:18080")
        try require(imported.operations.count == 1 && imported.skipped.count == 1,"OpenAPI 导入未隔离外部引用")
        try denied { _ = try ImportedOperationList(bytes(spec),address:"https://example.com") }
        _ = try engine.handle(["action":"add","provider":"custom","slug":"workflow-public",
                               "origin":"http://127.0.0.1:18080","noAuthentication":true,
                               "operations":imported.operations,"localAccess":true],admin:true)
        try require(try engine.handle(["action":"invoke","uri":publicURI,"operation":"getStatus"],admin:false)["available"] as? Bool == true,
                    "导入后不能调用无鉴权 API")
        print("PASS URL 与 Key 可独立保存、首调发现、批后拒绝未知模型、删除撤销、重启清理及 OpenAPI 导入")
    }

    static func localAccess() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let service = "org.keyport.test.local-access." + UUID().uuidString
        let uri = "keyport://api/scoped-model", secret = UUID().uuidString, rotated = UUID().uuidString
        var outbounds = [String]()
        let transport: Engine.Transport = { url, header, _, _, _, _ in
            outbounds.append(url)
            try require(header == "Authorization: Bearer " + secret || header == "Authorization: Bearer " + rotated,"读取了错误的凭证")
            if url.hasSuffix("/models") { return try bytes(["data":[["id":"fixture"]]]) }
            return try bytes(["choices":[["message":["content":"范围检查成功"]]]])
        }
        let engine = try Engine(root:root,service:service,transport:transport)
        defer {
            _ = try? engine.handle(["action":"retire","uri":uri],admin:true)
            try? FileManager.default.removeItem(at:root)
        }
        let expiry = now() + 3600
        let add: Object = ["action":"add","provider":"openai-compatible","origin":"https://example.com/v1",
                           "slug":"scoped-model","secret":secret,"localAccess":true]
        let models: Object = ["action":"invoke","uri":uri,"operation":"models"]
        let chat: Object = ["action":"invoke","uri":uri,"operation":"chat","input":["model":"fixture","prompt":"测试范围"]]
        var stream = chat
        stream["operation"] = "chatStream"
        _ = try engine.handle(add,admin:true)
        _ = try engine.handle(models,admin:false)
        func edit(_ options: Object) -> Object { ["action":"access","uri":uri,"enabled":true,"options":options] }
        let options: Object = ["operations":["chat"],"dailyLimit":2,"expiresAt":expiry]
        for invalid: Object in [
            ["operations":["chat","chat"]], ["operations":["createVideo"]],
            ["operations":["chat"],"dailyLimit":true], ["operations":["chat"],"dailyLimit":0],
            ["operations":["chat"],"dailyLimit":dailyLimitCeiling + 1],
            ["operations":["chat"],"expiresAt":now() - 1],
        ] { try denied { _ = try engine.handle(edit(invalid),admin:true) } }
        try denied { _ = try engine.handle(edit(options),admin:false) }
        _ = try engine.handle(edit(options),admin:true)
        let policyBefore = try engine.preauthorized(engine.resource(uri),"chat") ?? [:]
        try require(policyBefore["operations"] == nil && policyBefore["version"] as? Int == 3,"旧网关可能跳过新版授权约束")
        try require(try engine.handle(models,admin:false)["state"] as? String == "awaiting_approval","新范围仍放行模型列表")
        try require(try engine.handle(stream,admin:false)["state"] as? String == "awaiting_approval","新范围仍放行流式操作")
        try require(try engine.handle(chat,admin:false)["text"] as? String == "范围检查成功","限定对话调用失败")
        let restarted = try Engine(root:root,service:service,transport:transport)
        let overview = try restarted.handle(["action":"overview"],admin:true)
        let entries = (overview["catalog"] as? Object)?["resources"] as? [Object] ?? []
        let settings = entries.first { $0["uri"] as? String == uri }?["localAccessSettings"] as? Object ?? [:]
        try require(try bytes(options) == bytes(settings),"重启或桌面回显丢失授权范围")
        try require(try restarted.handle(["action":"describe","uri":uri],admin:false)["localAccessSettings"] == nil,"公开描述返回了管理配置")
        let update: Object = ["action":"replace","provider":"openai-compatible","slug":"scoped-model","secret":rotated]
        _ = try restarted.handle(update,admin:true)
        let resource = try restarted.resource(uri)
        let policyAfter = try restarted.preauthorized(resource,"chat") ?? [:]
        try require(policyAfter["expiresAt"] as? Int == expiry && policyAfter["dailyLimit"] as? Int == 2 &&
                    policyAfter["resourceHash"] as? String != policyBefore["resourceHash"] as? String,
                    "轮换未保持原授权约束或绑定")
        do {
            _ = try restarted.handle(chat,admin:false)
            throw Failure("此前的模型列表调用未计入当日总次数")
        } catch let error as Failure where error.code == "quota_exceeded" {}
        try require(outbounds.count == 2,"超额或未授权请求到达上游")
        var expired = policyAfter
        expired["expiresAt"] = now() - 1
        try restarted.changeResource(resource,policy:expired)
        try require(try restarted.handle(chat,admin:false)["state"] as? String == "awaiting_approval",
                    "过期授权仍可直接调用")
        try require(try restarted.handle(["action":"describe","uri":uri],admin:false)["access"] as? String == "approval" &&
                    outbounds.count == 2,"过期授权仍显示生效或到达上游")
        // 不填每日总次数就是不限：连续调用超过旧的写死上限也不再拦截。
        _ = try restarted.handle(edit(["operations":["chat"]]),admin:true)
        for _ in 0..<31 {
            try require(try restarted.handle(chat,admin:false)["text"] as? String == "范围检查成功","未设上限的调用被拦截")
        }
        try require(outbounds.count == 2 + 31,"不限次数的调用未到达上游")
        print("PASS 直接授权范围、有效期、含历史调用的每日总额度、默认不限次数、重启和轮换保留约束、回滚拒绝默认放行")
    }

    static func privateAPI(_ url: String) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let service = "org.keyport.test.private." + UUID().uuidString
        let engine = try Engine(root:root,service:service)
        var resources: [String] = []
        defer {
            for uri in resources { _ = try? engine.handle(["action":"retire","uri":uri],admin:true) }
            try? FileManager.default.removeItem(at:root)
        }
        let entry: Object = ["action":"add","provider":"custom","origin":url,"secret":" Bearer synthetic-private-test \n","localAccess":true]
        for expected in ["keyport://api/api-127-0-0-1","keyport://api/api-127-0-0-1-2"] {
            let resource = try engine.handle(entry,admin:true)
            let uri = try field(resource,"uri")
            resources.append(uri)
            try require(uri == expected && resource["docs"] as? String == "","自动资源标识或可选文档错误")
        }
        let reply = try engine.handle(["action":"invoke","uri":resources[0],"operation":"read"],admin:false)
        try require(reply["verified"] as? Bool == true && engine.db.all("pending").isEmpty,"一次授权后未正常调用私网 GET")
        var modelEntry = entry
        modelEntry["provider"] = modelProvider
        modelEntry["slug"] = "self-hosted"
        var test = modelEntry
        test["action"] = "testConnection"
        try denied { _ = try engine.handle(test,admin:false) }
        let checked = try engine.handle(test,admin:true)
        try require(checked["message"] as? String == "连接成功，查询到 1 个模型" &&
                    engine.db.get("resource","keyport://api/self-hosted") == nil,"测试未获取列表或错误写入资源")
        let modelResource = try engine.handle(modelEntry,admin:true)
        let modelURI = try field(modelResource,"uri")
        resources.append(modelURI)
        let models = try engine.handle(["action":"invoke","uri":modelURI,"operation":"models"],admin:false)
        try require(models["models"] as? [String] == ["local-test"],"未返回自部署模型")
        let chat = try engine.handle(["action":"invoke","uri":modelURI,"operation":"chat","input":["model":"local-test","prompt":"你好"]],admin:false)
        try require(chat["text"] as? String == "测试回复","未返回模型回复")
        var segments = [String]()
        var streamCall: Object = ["action":"invoke","uri":modelURI,"operation":"chatStream","input":["model":"local-test","prompt":"你好"]]
        let output = try engine.handle(streamCall,admin:false) { segments.append($0["text"] as? String ?? "") }
        try require(segments.count >= 2 && segments.joined() == output["text"] as? String &&
                    output["text"] as? String == "表格数据已通过受控上游传输。这是第二段回复。","流式响应缺帧或数据顺序错误")
        segments.removeAll()
        streamCall["input"] = ["model":"local-test","prompt":"安全检查"]
        try denied { _ = try engine.handle(streamCall,admin:false) { segments.append($0["text"] as? String ?? "") } }
        try require(segments.isEmpty,"分块响应泄露了合成凭证")
        print("PASS 实际回环 SSE 分块、增量输出和跨事件凭证回显拒绝")
        try denied { _ = try engine.handle(["action":"invoke","uri":modelURI,"operation":"chat",
                                           "input":["model":"local-test","prompt":"你好","url":"http://example.com"]],admin:false) }
        let redirect = try CustomEndpoint(url + "/redirect")
        do {
            _ = try request(redirect.origin + redirect.path,endpoint:redirect)
            throw Failure("私网重定向未拒绝")
        } catch let error as Failure where error.message == "上游 HTTP 302" { }
        let endpoint = try CustomEndpoint("http://100.64.0.42:18080/v1")
        try require(endpoint.port == 18080 && endpoint.path == "/v1","私网端口或 URL 路径未保留")
        let publicEndpoint = try CustomEndpoint("https://example.com/info",pathSuffix:"/status")
        try require(publicEndpoint.literalIP == nil && publicEndpoint.port == 443 &&
                    publicEndpoint.path == "/info/status","公网端点或附加路径错误")
        let publicHTTP = try CustomEndpoint("http://1.1.1.1:18081/v1")
        try require(publicHTTP.literalIP == "1.1.1.1" && publicHTTP.port == 18081 &&
                    publicHTTP.path == "/v1","公网 HTTP 端口或 URL 路径未保留")
        try denied { _ = try request(url) }
        try denied { _ = try request(url + "/other",endpoint:CustomEndpoint(url)) }
        for address in ["http://169.254.169.254/","http://100.100.100.100/",
                        "http://127.0.0.1:99999/","http://127.0.0.1/v1?token=abc","http://127.0.0.1/a/../b"] {
            try denied { _ = try CustomEndpoint(address) }
        }
        print("PASS URL 与 Token 导入、标识去重、Bearer 规范化、私网固定 GET 与重定向拒绝")
        print("PASS 自部署模型连接测试仅查询且不保存，导入后可读取模型并执行限定 POST")
    }

    // 手动联网验收。单独的目录、钥匙串服务和公开测试凭证与正常用户资源隔离。
    static func liveStation() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let service = "org.keyport.test.station." + UUID().uuidString
        let e = try Engine(root:root,service:service)
        let uri = "keyport://api/fuel-station", origin = "https://developer.nlr.gov"
        let path = "/api/alt-fuel-stations/v1/17"
        defer {
            _ = try? e.handle(["action":"retire","uri":uri],admin:true)
            try? FileManager.default.removeItem(at:root)
        }
        for header in [nil,"X-Api-Key: KEYPORT_INVALID_TEST_KEY"] as [String?] {
            do {
                _ = try e.fetch(origin + path,header:header)
                throw Failure("上游接受了缺失或无效的凭证")
            } catch let error as Failure where error.code == "upstream_auth" { }
        }
        _ = try e.handle(["action":"add","provider":"custom","slug":"fuel-station",
                          "origin":origin + path,"header":"X-Api-Key","bearer":false,
                          "secret":"DEMO_KEY","localAccess":true],admin:true)
        let query: Object = ["action":"invoke","uri":uri,"operation":"read","input":Object()]
        let caller = try Engine(root:root,service:service)
        let response = try caller.handle(query,admin:false)
        guard let station = response["alt_fuel_station"] as? Object, station["id"] as? Int == 17 else { throw Failure("上游站点未匹配") }
        let safeFields = ["id","station_name","city","state","fuel_type_code"]
        try require(safeFields.allSatisfy { station[$0] != nil },"上游未返回所需业务字段")
        let entries = try e.db.all("audit")
        try require(try e.db.all("pending").isEmpty && entries.count == 1 && entries[0]["status"] as? String == "成功","业务调用未能复用导入授权")
        try require(try bytes(response).range(of:Data("DEMO_KEY".utf8)) == nil,"演示凭证出现在调用结果中")
        let report: Object = ["resource":uri,"origin":origin,"credentialType":"服务商公开演示密钥",
                              "missingKeyHTTP":403,"incorrectKeyHTTP":403,"publicInvokeSucceeded":true,
                              "mode":"独立目录中运行原生 Gateway，真实 HTTPS 上游","pendingAfterInvoke":0,
                              "station":station.filter { safeFields.contains($0.key) }]
        print(String(decoding:try bytes(report),as:UTF8.self))
    }

    static func catalogContract() throws {
        guard let providers = ProviderCatalog.bundled?.providers else { throw Failure("应用未打包生成的 Provider Registry") }
        try require(providers.count >= 12 && providers.flatMap(\.endpoints).count >= 17,"应用目录未覆盖已核准的选项")
        try require(Set(providers.map(\.id)).isDisjoint(with:["quickchart","vidu","nlr"]),"候选目录仍包含内部验收服务")
        let currentPresets = [
            ("volcengine","cn","https://ark.cn-beijing.volces.com/api/v3","/chat/completions"),
            ("tencent-cloud","cn","https://tokenhub.tencentmaas.com/v1","/chat/completions"),
            ("tencent-cloud","global","https://tokenhub-intl.tencentmaas.com/v1","/chat/completions"),
            ("xai","global","https://api.x.ai/v1","/responses"),
        ]
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let service = "org.keyport.test.catalog." + UUID().uuidString
        let secret = UUID().uuidString + UUID().uuidString
        var paths: [String] = []
        let e = try Engine(root:root,service:service) { url,header,body,_,_,_ in
            paths.append(url)
            switch url {
            case "https://api.openai.com/v1/chat/completions":
                try require(header == "Authorization: Bearer " + secret && body?["max_completion_tokens"] as? Int == 512,"OpenAI 原生聊天请求不正确")
                return try bytes(["choices":[["message":["content":"openai-ok"]]]])
            case "https://api.anthropic.com/v1/messages":
                try require(header?.contains("x-api-key: " + secret) == true && header?.contains("anthropic-version:") == true &&
                            body?["max_tokens"] as? Int == 512,"Anthropic 请求未保留原生鉴权和字段")
                return try bytes(["content":[["type":"text","text":"anthropic-ok"]]])
            case "https://generativelanguage.googleapis.com/v1beta/models/gemini-test:generateContent":
                try require(header == "x-goog-api-key: " + secret && body?["contents"] != nil,"Gemini 请求未适配")
                return try bytes(["candidates":[["content":["parts":[["text":"gemini-ok"]]]]]])
            case "https://api.z.ai/api/v1/responses":
                try require(header == "Authorization: Bearer " + secret && body?["max_output_tokens"] as? Int == 512,"Responses 请求未适配")
                return try bytes(["output":[["type":"message","content":[["type":"output_text","text":"zhipu-ok"]]]]])
            case "https://example.com/records?access_key=" + secret:
                try require(header == nil && body == nil,"查询参数鉴权错误地附加了其他凭证")
                return try bytes(["count":1,"refresh_token":"other-token"])
            case "https://example.com/v2/write":
                try require(header == "Authorization: Bearer " + secret && body?["enabled"] as? Bool == true && body?["count"] as? Int == 2,
                            "自定义 POST 路径、鉴权或字段不正确")
                return try bytes(["accepted":true])
            case "https://example.com/v2/status":
                try require(body == nil,"只读连接测试意外携带请求体")
                return try bytes(["accepted":true])
            default:
                if currentPresets.contains(where:{ url == $0.2 + "/models" }) {
                    try require(body == nil && header == "Authorization: Bearer " + secret,"新增预设的只读发现使用了错误的鉴权")
                    return try bytes(["data":[["id":"controlled-model"]]])
                }
                guard let preset = currentPresets.first(where:{ url == $0.2 + $0.3 }) else {
                    throw Failure("目录请求未绑定预期端点")
                }
                try require(header == "Authorization: Bearer " + secret && body?["model"] as? String == "controlled-model",
                            "新增预设的模型请求格式错误")
                if preset.3 == "/responses" {
                    return try bytes(["output":[["type":"message","content":[["type":"output_text","text":"provider-ok"]]]]])
                }
                return try bytes(["choices":[["message":["content":"provider-ok"]]]])
            }
        }
        var uris: [String] = []
        defer {
            for uri in uris { _ = try? e.handle(["action":"retire","uri":uri],admin:true) }
            try? FileManager.default.removeItem(at:root)
        }
        for (provider,endpoint) in [("openai","global"),("anthropic","global"),("gemini","global"),("zhipu","global")] {
            let created = try e.handle(["action":"add","provider":provider,"endpoint":endpoint,"secret":secret,"localAccess":true],admin:true)
            let uri = try field(created,"uri")
            uris.append(uri)
            let result = try e.handle(["action":"invoke","uri":uri,"operation":"chat",
                                       "input":["model":"gemini-test","prompt":"目录契约测试"]],admin:false)
            try require(result["text"] as? String == provider + "-ok","操作响应未按协议提取")
        }
        let created = try e.handle(["action":"add","provider":"custom","slug":"query-test","authLocation":"query",
                                    "origin":"https://example.com/records","header":"access_key","secret":secret,"localAccess":true],admin:true)
        let uri = try field(created,"uri")
        uris.append(uri)
        let result = try e.handle(["action":"invoke","uri":uri,"operation":"read"],admin:false)
        try require(result["count"] as? Int == 1 && result["refresh_token"] == nil && paths.count == 5,"查询注入或脱敏实际链路未通过")
        print("PASS 生成目录与四种模型协议真实网关入口，合成凭证按请求注入与响应脱敏")
        var config: Object = ["action":"add","provider":"custom","origin":"https://example.com/v2","secret":secret,"localAccess":true,
                              "operations":[["name":"writeCount","method":"POST","path":"/write","fields":["count":"integer","enabled":"boolean"]],
                                            ["name":"readStatus","method":"GET","path":"/status"]] as [Object]]
        var test = config
        test["action"] = "testConnection"
        _ = try e.handle(test,admin:true)
        let multi = try e.handle(config,admin:true)
        let ref = try field(multi,"uri")
        uris.append(ref)
        try require((multi["operations"] as? [Object])?.first?["inputSchema"] != nil,"操作描述缺少 Schema")
        let flags: Object = ["enabled":true,"count":2]
        let call: Object = ["action":"invoke","uri":ref,"operation":"writeCount","input":flags]
        try require(try e.handle(call,admin:false)["accepted"] as? Bool == true,"自定义 POST 调用未成功")
        var disallowed = call
        disallowed["input"] = ["enabled":true,"count":true]
        try denied { _ = try e.handle(disallowed,admin:false) }
        config["operations"] = [["name":"escape","method":"GET","path":"/../outside"]]
        try denied { _ = try e.handle(config,admin:true) }
        try require(paths.count == 7,"未批准的请求或测试连接触发了额外出站")
        print("PASS 自定义资源同时声明 GET 与 POST，类型、路径和只读测试均由网关检查")
        for (provider,region,origin,_) in currentPresets {
            let saved = try e.handle(["action":"add","provider":provider,"endpoint":region,"secret":secret,"localAccess":true],admin:true)
            let ref = try field(saved,"uri")
            uris.append(ref)
            try require(try e.handle(["action":"testConnection","uri":ref],admin:true)["models"] as? [String] == ["controlled-model"]
                        && paths.last == origin + "/models","新增预设没有向正确站点读取模型")
            let reply = try e.handle(["action":"invoke","uri":ref,"operation":"chat","input":["model":"controlled-model","prompt":"测试"]],admin:false)
            try require(reply["text"] as? String == "provider-ok","新增预设返回格式未适配")
        }
        print("PASS 火山引擎、腾讯云两站点与 xAI 的地址、Bearer 鉴权、模型列表和文本协议")
    }

    static func videoFixture(_ load: @escaping (String) throws -> Data) -> Engine.VideoDownload {
        { url,secret,root,progress in
            let staged = try StagedMedia(mediaType:"video/mp4",secret:secret,root:root,progress:progress)
            try require(try staged.writer.receive(load(url)),"无法保存测试样片")
            return try staged.publish(validate:inspectRecoveredVideo)
        }
    }

    static func acceptedVideo(in root: URL, media: Data) throws {
        let service = "org.keyport.test." + UUID().uuidString
        let secret = UUID().uuidString
        var creates = 0, details = 0, downloads = 0
        let e = try Engine(root:root,service:service,videoDownload:videoFixture { url in
            try require(url == "https://example.com/output","视频下载地址不符")
            downloads += 1
            return media
        }) { url,header,body,_,_,_ in
            try require(header == "Authorization: Token " + secret,"缺少受控凭证")
            if url == "https://api.vidu.com/ent/v2/tasks?pager.pagesz=1" && body == nil { return try bytes(["tasks":[]]) }
            if url == "https://api.vidu.com/ent/v2/text2video", body?["model"] as? String == "viduq1" {
                creates += 1
                return try bytes(["task_id":"accepted-test"])
            }
            try require(url == "https://api.vidu.com/ent/v2/tasks/accepted-test/creations" && body == nil,"只读请求不符")
            details += 1
            return try bytes(["id":"accepted-test","state":"success","creations":[["url":"https://example.com/output"]]])
        }
        var items = ["phase-one-paid-reservation"]
        defer { for item in items { e.vault.remove(item) } }
        let added = try e.handle(["action":"add","provider":"vidu","slug":"accepted","secret":secret],admin:true)
        let uri = try field(added,"uri")
        items.append(try field(e.resource(uri),"credentialRef"))
        let source = try String(contentsOf:assets.appendingPathComponent("examples/create-video.mjs"),encoding:.utf8)
        let p = try e.handle(["action":"propose","uri":uri,"operation":"createVideo","input":["prompt":"清晨，一只白色纸船缓慢漂过平静的水面，固定镜头。"],"source":source],admin:false)
        let id = try field(p,"ticket")
        items.append("grant-" + id)
        _ = try e.approve(["id":id,"quoteConfirmed":true])
        try e.db.put("schedule",id,["due":now()])
        try e.tick()
        var followup = try e.db.get("reconciliation",id) ?? [:]
        try require(followup["nextQuery"] as? Int != nil,"提交成功后没有自动查询")
        followup["nextQuery"] = now()
        try e.db.put("reconciliation",id,followup)
        try e.tick()
        try e.tick()
        let result = try e.handle(["action":"result","ticket":id],admin:false)["result"] as? Object
        try require(creates == 1 && details == 1 && downloads == 1 && result?["sha256"] as? String == digest(media),"受控完整链路未通过")
        print("PASS 受控上游正常路径：一次程序授权、一次创建、自动查询、下载和解码，无第二次批准")
    }
}

extension Boundary {
    static func tokenUsage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("keyport-meter-" + UUID().uuidString)
        let service = "org.keyport.test.meter." + UUID().uuidString
        var outbound = 0
        var includeUsage = true
        let engine = try Engine(root:root,service:service) { _, header, body, _, _, _ in
            try require(header == "Authorization: Bearer test-meter-token","鉴权未走网关")
            if body == nil { return try bytes(["data":[["id":"deepseek-flash"]]]) }
            outbound += 1
            try require(body?["max_tokens"] as? Int == 40,"输出限额未传给上游")
            var response: Object = ["model":"deepseek-flash","choices":[["message":["content":"合成模型结果"]]]]
            if includeUsage {
                response["usage"] = ["prompt_tokens":30,"completion_tokens":12,"prompt_cache_hit_tokens":8]
            }
            return try bytes(response)
        }
        defer {
            for row in (try? engine.db.all("access")) ?? [] {
                if let seal = row["seal"] as? String { engine.vault.remove(seal) }
            }
            for row in (try? engine.db.all("resource")) ?? [] {
                if let id = row["credentialRef"] as? String { engine.vault.remove(id) }
            }
            try? FileManager.default.removeItem(at:root)
        }
        func resource(_ slug: String) throws -> String {
            let created = try engine.handle(["action":"add","provider":"deepseek","slug":slug,
                                             "secret":"test-meter-token"],admin:true)
            let uri = try field(created,"uri")
            _ = try engine.handle(["action":"access","uri":uri,"enabled":true,
                                   "options":["operations":["models","chat"],"tokenLimit":40]],admin:true)
            return uri
        }
        let input: Object = ["model":"deepseek-flash","prompt":"受控请求"]
        let uri = try resource("metered")
        let call: Object = ["action":"invoke","uri":uri,"operation":"chat","input":input]
        try require(try engine.handle(call,admin:false)["text"] as? String == "合成模型结果","模型输出不符")
        let restart = try Engine(root:root,service:service,transport:engine.transport)
        func reject(_ engine: Engine,_ request: Object,_ code: String) throws {
            do { _ = try engine.handle(request,admin:false); throw Failure("超过额度后仍有调用") }
            catch let error as Failure { try require(error.code == code,"返回了错误的额度状态") }
        }
        try reject(restart,call,"token_quota_exceeded")
        try require(outbound == 1,"额度拦截时有出站请求")
        let historical = try resource("historical")
        try restart.db.put("audit","last-week",["uri":historical,"operation":"chatStream","model":"earlier-model",
                           "status":"成功","at":now()-7*86400,"inputTokens":35,"outputTokens":5])
        let historicCall: Object = ["action":"invoke","uri":historical,"operation":"chat","input":input]
        try reject(restart,historicCall,"token_quota_exceeded")
        try require(outbound == 1,"上周另一模型的用量没有计入累计额度")
        _ = try restart.handle(["action":"invoke","uri":uri,"operation":"models"],admin:false)
        let aggregate = try restart.handle(["action":"usageDashboard","uri":uri,"model":"deepseek-flash"],admin:true)
        let group = (aggregate["groups"] as? [Object])?.first
        try require(group?["inputTokens"] as? Int == 30 && group?["outputTokens"] as? Int == 12 &&
                    group?["cacheReadTokens"] as? Int == 8 && (group?["estimatedUSD"] as? Double ?? 0) > 0,
                    "模型用量、缓存或官方单价汇总错误")
        let calls = try restart.handle(["action":"usageDashboard","uri":uri,"operation":"chat","withoutModel":true,"details":true],admin:true)
        let rows = calls["calls"] as? [Object] ?? []
        try require(rows.count == 1 && rows.first?["code"] as? String == "token_quota_exceeded","未记录额度拦截或混入其他模型")
        let past = try restart.handle(["action":"usageDashboard","end":now()-86400],admin:true)
        let earlier = past["groups"] as? [Object] ?? []
        try require(earlier.count == 1 && earlier.first?["model"] as? String == "earlier-model","日期筛选没有生效")
        let audit = try bytes(aggregate)
        try require(audit.range(of:Data("test-meter-token".utf8)) == nil && audit.range(of:Data("受控请求".utf8)) == nil,"计量保留了密钥或提示词")
        includeUsage = false
        let unreported = try resource("unreported")
        let noUsage: Object = ["action":"invoke","uri":unreported,"operation":"chat","input":input]
        _ = try restart.handle(noUsage,admin:false)
        try reject(restart,noUsage,"token_usage_unconfirmed")
        try require(outbound == 2,"未确认的受限请求被再次发送")
        let held = try restart.db.resourceModelTokens(unreported)
        try require(held.used == 0 && held.reserved == 40,"未确认的请求没有保留剩余额度")
        _ = try restart.handle(["action":"access","uri":unreported,"enabled":true,
                                "options":["operations":["models","chat"],"tokenLimit":80]],admin:true)
        includeUsage = true
        _ = try restart.handle(noUsage,admin:false)
        try reject(restart,noUsage,"token_usage_unconfirmed")
        try require(outbound == 3,"调整累计额度后没有保留原预留或未放行新增额度")
        let cutoff = now() - detailedHistoryDays * 86400
        let aged = try resource("retention")
        try restart.db.put("audit","aged-meter",["at":cutoff - 2,"uri":aged,"operation":"chat","status":"成功",
                                               "inputTokens":21,"outputTokens":4,"tokenReservation":5])
        try restart.db.put("audit","current-meter",["at":cutoff + 2,"uri":aged,"operation":"chat","status":"成功",
                                                  "inputTokens":3,"outputTokens":2])
        let id = UUID().uuidString
        let replay: Object = ["action":"invoke","uri":aged,"operation":"chat","input":input,"requestID":id]
        _ = try restart.beginReceipt(replay)
        var receipt = try restart.db.get(callReceiptKind,id) ?? [:]
        receipt["state"] = "succeeded"
        receipt["updatedAt"] = cutoff - 2
        receipt["assets"] = [["file":"本机试验路径"]]
        try restart.db.put(callReceiptKind,id,receipt)
        let unresolvedID = UUID().uuidString
        try restart.db.put(callReceiptKind,unresolvedID,["receiptID":unresolvedID,"uri":aged,"state":"outcome_unknown",
                                                       "upstreamTask":"unresolved-task","updatedAt":cutoff - 2])
        try restart.db.compactHistory(before:cutoff)
        try restart.db.compactHistory(before:cutoff)
        let retained = try restart.db.resourceModelTokens(aged)
        try require(retained == (30,5),"历史压缩改变了累计用量或预留")
        let historicalRecords = try restart.db.usageDashboard(["uri":aged,"details":true])["calls"] as? [Object]
        try require(historicalRecords?.count == 1 && historicalRecords?.first?["id"] as? String == "current-meter",
                    "历史压缩丢失了近期记录或仍暴露旧明细")
        switch try restart.beginReceipt(replay) {
        case .existing(let expired):
            try require(expired["detailsExpired"] as? Bool == true && expired["assets"] == nil,
                        "过期回执未清除详细产物")
        case .queued: throw Failure("历史压缩允许相同请求再次出站")
        }
        let remaining = try restart.db.recentCallReceipts(aged)
        try require(remaining.count == 1 && remaining.first?["upstreamTask"] as? String == "unresolved-task",
                    "待确认的付费任务被清理")
        print("PASS 过期明细压缩、累计与预留额度、幂等回执和待确认任务")
        _ = try restart.handle(["action":"retire","uri":demoURI,"undoable":true],admin:true)
        try denied { _ = try restart.handle(["action":"describe","uri":demoURI],admin:false) }
        _ = try restart.handle(["action":"restoreRetiredResource","uri":demoURI],admin:true)
        try require(try restart.handle(["action":"describe","uri":demoURI],admin:false)["uri"] as? String == demoURI,"演示资源撤销失败")
        print("PASS 渠道、日期和模型用量归组、缓存和定价、Token 超额跨重启拦截、未确认用量阻断及演示删除撤销")
    }
}

extension Boundary {
    /// 取得一个随即关闭的回环端口，用来验证「连不上才算失败」。
    static func closedLoopbackPort() throws -> UInt16 {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        try require(listener >= 0,"无法创建探测端口")
        defer { close(listener) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to:&address) { UnsafeRawPointer($0).assumingMemoryBound(to:sockaddr.self) }
        try require(bind(listener,bound,socklen_t(MemoryLayout<sockaddr_in>.size)) == 0,"无法绑定探测端口")
        var assigned = sockaddr_in()
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to:&assigned) { UnsafeMutableRawPointer($0).assumingMemoryBound(to:sockaddr.self) }
        try require(getsockname(listener,named,&size) == 0,"无法读取探测端口")
        return UInt16(bigEndian:assigned.sin_port)
    }

    /// Manifest 渠道的连接测试固定探测 Base URL，与 Manifest 声明了哪些操作无关。真实回环 HTTP。
    static func manifestProbe(_ port: String) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("keyport-probe-" + UUID().uuidString)
        let service = "org.keyport.test.probe." + UUID().uuidString
        let engine = try Engine(root:root,service:service)
        let key = "keyport-probe-fixture-secret", origin = "http://127.0.0.1:" + port
        var cleanup = [String]()
        defer {
            cleanup.forEach(engine.vault.remove)
            try? FileManager.default.removeItem(at:root)
        }
        let createItem: Object = ["name":"createItem","method":"POST","path":"/items","requestEncoding":"json","responseFormat":"json",
                                  "inputSchema":schema(["body":schema(["title":["type":"string"]])])]
        func definition(_ base: String,_ authentication: Object,_ operations: [Object],host: String? = nil) -> Object {
            ["version":1,"name":"探测服务","baseURL":(host ?? origin) + base,"docsURL":"https://example.org/probe",
             "authentication":authentication,"operations":operations]
        }
        func track(_ uri: String) throws {
            if let reference = try engine.resource(uri)["credentialRef"] as? String, !cleanup.contains(reference) { cleanup.append(reference) }
            if let seal = try engine.db.get("access",uri)?["seal"] as? String, !cleanup.contains(seal) { cleanup.append(seal) }
        }
        func create(_ manifest: Object,_ secret: String?) throws -> String {
            let request = try engine.handle(["action":"provisionSubmit","manifest":manifest,"requestID":UUID().uuidString],admin:false)
            let draft = try engine.nextProvision()["draft"] as? Object ?? [:]
            var approval: Object = ["ticket":try field(request,"ticket"),"revision":try field(draft,"hash"),"operations":["createItem"]]
            if let secret { approval["secret"] = secret }
            let uri = try field(try engine.handle(approval.merging(["action":"provisionApprove"]) { _, right in right },admin:true),"uri")
            try track(uri)
            return uri
        }
        let apiKey: Object = ["type":"apiKeyHeader","name":"X-Api-Key"]
        func test(_ uri: String) -> Object { ["action":"testConnection","uri":uri] }
        func rejected(_ uri: String,_ code: String) throws {
            do {
                _ = try engine.handle(test(uri),admin:true)
                throw Failure("预期拒绝（\(code)），实际放行")
            } catch let error as Failure where error.code == code {}
        }

        // 没有任何只读操作的 Manifest：连接测试仍然只探测 Base URL，且只返回状态结论。
        let ok = try create(definition("/probe-ok/",apiKey,[createItem]),key)
        try denied { _ = try engine.handle(test(ok),admin:false) }
        let answered = try engine.handle(test(ok),admin:true)
        try require(answered.count == 1 && answered["message"] as? String == "连接成功","连接测试没有固定探测 Base URL 或带回了响应体")

        // 200、401、403、404 都算地址可达；只有 401、403 和其他状态标明凭证或路径未确认。
        for (path,status,verified) in [("/probe-401/",401,false),("/probe-403/",403,false),("/probe-404/",404,true),
                                       ("/probe-500/",500,false),("/probe-redirect/",307,true),("/probe-large/",200,true),
                                       ("/probe-echo/",200,true)] {
            let uri = try create(definition(path,apiKey,[createItem]),key)
            let answer = try engine.handle(test(uri),admin:true)
            let message = answer["message"] as? String ?? ""
            try require(answer["verified"] as? Bool == (verified ? nil : false) && message.contains("HTTP \(status)") == (status >= 300),
                        "HTTP \(status) 的探测结论不符：\(message)")
            try require(try bytes(answer).range(of:Data(key.utf8)) == nil,"探测结论包含凭证或响应体")
        }

        // 无鉴权的 Manifest 不发送任何鉴权头。
        let open = try create(definition("/probe-none/",["type":"none"],[createItem]),nil)
        try require(try engine.handle(test(open),admin:true)["message"] as? String == "连接成功","无鉴权渠道的连接测试失败")

        // 只有连接或 TLS 失败才算失败。
        let closed = try closedLoopbackPort()
        let unreachable = try create(definition("/v1",apiKey,[createItem],host:"http://127.0.0.1:\(closed)"),key)
        try rejected(unreachable,"upstream_transport")

        // 需要凭证但尚未保存：给出明确提示，不去请求上游。
        let bare = try ResourceManifest(definition("/probe-ok/",apiKey,[createItem]))
        var record = bare.resourceFields
        record["uri"] = "keyport://api/no-credential"
        try engine.db.put("resource","keyport://api/no-credential",["uri":"keyport://api/no-credential","retired":true],insertOnly:true)
        try engine.db.put(manifestResourceKind,"keyport://api/no-credential",record,insertOnly:true)
        try rejected("keyport://api/no-credential","credential_required")

        // Agent 修订 Manifest、把只读操作换成写操作之后，连接测试依旧只探测 Base URL。
        let described = try engine.handle(["action":"describe","uri":ok],admin:false)
        var revised = described["manifest"] as? Object ?? [:]
        revised["operations"] = [createItem,["name":"searchItems","method":"POST","path":"/items/search","requestEncoding":"json",
                                             "responseFormat":"json","inputSchema":schema(["body":schema(["q":["type":"string"]])])]]
        let revision = try engine.handle(["action":"provisionRevise","uri":ok,"revision":try field(described,"manifestRevision"),
                                          "manifest":revised,"requestID":UUID().uuidString],admin:false)
        try require(revision["state"] as? String == "ready","同端点的 Manifest 修订被拒绝")
        try track(ok)
        let after = try engine.handle(["action":"describe","uri":ok],admin:false)
        try require(after["modelListOperation"] == nil && (after["operations"] as? [Object])?.count == 2,"修订后的操作结构不符")
        try require(try engine.handle(test(ok),admin:true)["message"] as? String == "连接成功","修订 Manifest 后连接测试不再探测 Base URL")
        print("PASS Manifest 连接测试固定探测 Base URL，与声明的操作无关；401、403、404 视为可达，只有连接失败算失败")
    }

    /// 模型列表读取与排除名单：取消勾选的模型下一次调用即被拦截。真实回环 HTTP。
    static func modelAccess(_ port: String) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("keyport-models-" + UUID().uuidString)
        let service = "org.keyport.test.models." + UUID().uuidString
        let engine = try Engine(root:root,service:service)
        let key = "keyport-model-fixture-secret", origin = "http://127.0.0.1:" + port + "/v1"
        var cleanup = [String]()
        defer {
            cleanup.forEach(engine.vault.remove)
            try? FileManager.default.removeItem(at:root)
        }
        func track(_ uri: String) throws {
            if let reference = try engine.resource(uri)["credentialRef"] as? String, !cleanup.contains(reference) { cleanup.append(reference) }
            if let seal = try engine.db.get("access",uri)?["seal"] as? String, !cleanup.contains(seal) { cleanup.append(seal) }
        }
        func create(_ operations: [Object],_ approved: [String]) throws -> String {
            let manifest: Object = ["version":1,"name":"模型服务","baseURL":origin + "/","docsURL":"https://example.org/models",
                                    "authentication":["type":"bearer"],"operations":operations]
            let request = try engine.handle(["action":"provisionSubmit","manifest":manifest,"requestID":UUID().uuidString],admin:false)
            let draft = try engine.nextProvision()["draft"] as? Object ?? [:]
            let approval: Object = ["action":"provisionApprove","ticket":try field(request,"ticket"),
                                    "revision":try field(draft,"hash"),"operations":approved,"secret":key]
            let uri = try field(try engine.handle(approval,admin:true),"uri")
            try track(uri)
            return uri
        }
        let listModels: Object = ["name":"listModels","method":"GET","path":"/models","requestEncoding":"none","responseFormat":"json",
                                  "inputSchema":schema([:])]
        let chatCompletion: Object = ["name":"chatCompletion","method":"POST","path":"/chat/completions","requestEncoding":"json",
                                      "responseFormat":"json","inputSchema":schema(["body":schema(["model":["type":"string"],"prompt":["type":"string"]])])]
        let routeModel: Object = ["name":"routeModel","method":"GET","path":"/models/{model}","requestEncoding":"none","responseFormat":"json",
                                  "inputSchema":schema(["path":schema(["model":["type":"string"]])])]
        let readOnly: Object = ["name":"readStatus","method":"GET","path":"/status","requestEncoding":"none","responseFormat":"json",
                                "inputSchema":schema([:])]
        func save(_ uri: String,_ models: [String]) throws -> Object {
            try engine.handle(["action":"modelExclusions","uri":uri,"models":models],admin:true)
        }
        func blocked(_ message: Object) throws {
            do {
                _ = try engine.handle(message,admin:false)
                throw Failure("被排除的模型仍然放行")
            } catch let error as Failure where error.code == "model_excluded" {}
        }
        func chat(_ uri: String,_ model: String) -> Object {
            ["action":"invoke","uri":uri,"operation":"chatCompletion","input":["body":["model":model,"prompt":"测试"]]]
        }

        let uri = try create([listModels,chatCompletion,routeModel],["listModels","chatCompletion","routeModel"])
        let before = try bytes(engine.resource(uri))
        let described = try engine.handle(["action":"describe","uri":uri],admin:false)
        try require(described["modelListOperation"] as? String == "listModels" && described["excludedModels"] == nil,
                    "没有识别出只读模型列表操作")
        try denied { _ = try engine.handle(["action":"modelList","uri":uri],admin:false) }
        try denied { _ = try engine.handle(["action":"modelExclusions","uri":uri,"models":["model-b"]],admin:false) }
        let listed = try engine.handle(["action":"modelList","uri":uri],admin:true)
        try require(listed["models"] as? [String] == ["model-a","model-b"] && listed["operation"] as? String == "listModels",
                    "模型列表读取失败或未去重")
        try require(try engine.db.get("direct-usage",uri + "/listModels") == nil,"读取模型列表占用了调用额度")
        for invalid: Any in ["model-b",[1],[""],Array(repeating:"x",count:2049)] {
            try denied { _ = try engine.handle(["action":"modelExclusions","uri":uri,"models":invalid],admin:true) }
        }
        _ = try save(uri,["model-b","model-b"])
        // 名单独立保存：资源记录、凭证绑定和授权都不变。
        let unchanged = try bytes(engine.resource(uri)) == before
        let sameSecret = try engine.credential(engine.resource(uri)).secret == key
        let stillAuthorized = try engine.accessPolicy(engine.resource(uri)) != nil
        try require(unchanged && sameSecret && stillAuthorized,"保存排除名单影响了凭证或授权绑定")
        try require(try engine.handle(["action":"describe","uri":uri],admin:false)["excludedModels"] as? [String] == ["model-b"],
                    "排除名单未回显")
        try blocked(chat(uri,"model-b"))
        try blocked(["action":"propose","uri":uri,"operation":"chatCompletion","input":["body":["model":"model-b","prompt":"测试"]],
                     "source":"console.log(1)"])
        try blocked(["action":"invoke","uri":uri,"operation":"routeModel","input":["path":["model":"model-b"]]])
        try require(try engine.handle(chat(uri,"model-a"),admin:false)["data"] != nil,"未排除的模型被拦截")
        try require(try engine.handle(["action":"invoke","uri":uri,"operation":"routeModel","input":["path":["model":"model-a"]]],admin:false)["data"] != nil,
                    "未排除的模型被拦截")
        try require(try engine.handle(["action":"invoke","uri":uri,"operation":"listModels"],admin:false)["data"] != nil,"读取模型列表被拦截")

        // 排除名单在保存之前已提交的待批请求，批准时同样拦截。
        let pending = try create([listModels,chatCompletion],["listModels"])
        let ticket = try field(try engine.handle(chat(pending,"model-b"),admin:false),"ticket")
        _ = try save(pending,["model-b"])
        try denied { _ = try engine.handle(["action":"approve","id":ticket],admin:true) }
        try require(try engine.handle(["action":"result","ticket":ticket],admin:false)["state"] as? String == "failed","被拦截的待批请求没有留下失败结果")

        // 重启后名单仍在；清空后恢复放行。
        let restarted = try Engine(root:root,service:service)
        try require(try restarted.handle(["action":"describe","uri":uri],admin:false)["excludedModels"] as? [String] == ["model-b"],
                    "重启后排除名单丢失")
        try blocked(chat(uri,"model-b"))
        let cleared = try restarted.saveModelExclusions(["uri":uri,"models":[]])
        try require(cleared["excludedModels"] as? [String] == [] &&
                    restarted.handle(["action":"describe","uri":uri],admin:false)["excludedModels"] == nil,"清空后名单未回显为空")
        try require(try restarted.handle(chat(uri,"model-b"),admin:false)["data"] != nil,"清空名单后模型仍被拦截")

        // 没有声明只读模型列表操作的 Manifest 不提供模型勾选。
        let plain = try create([readOnly,chatCompletion],["readStatus","chatCompletion"])
        try require(try restarted.handle(["action":"describe","uri":plain],admin:false)["modelListOperation"] == nil,"普通只读操作被识别为模型列表")
        try denied { _ = try restarted.handle(["action":"modelList","uri":plain],admin:true) }
        _ = try restarted.saveModelExclusions(["uri":plain,"models":["model-b"]])
        try blocked(chat(plain,"model-b"))

        // 内置模型渠道同样生效：只拦带模型的调用，模型列表照常读取。
        let builtin = try field(try restarted.handle(["action":"add","provider":modelProvider,"slug":"builtin","origin":origin,
                                                     "secret":key,"localAccess":true],admin:true),"uri")
        try track(builtin)
        try require(try restarted.handle(["action":"testConnection","uri":builtin],admin:true)["models"] as? [String] == ["model-a","model-b"],
                    "内置渠道的模型列表读取失败")
        _ = try restarted.saveModelExclusions(["uri":builtin,"models":["model-b"]])
        let builtinChat: Object = ["action":"invoke","uri":builtin,"operation":"chat","input":["model":"model-b","prompt":"测试"]]
        try blocked(builtinChat)
        try blocked(builtinChat.merging(["operation":"chatStream"]) { _, right in right })
        try require(try restarted.handle(builtinChat.merging(["input":["model":"model-a","prompt":"测试"]]) { _, right in right },admin:false)["text"] as? String == "ok",
                    "内置渠道未排除的模型被拦截")
        try require(try restarted.handle(["action":"invoke","uri":builtin,"operation":"models"],admin:false)["models"] as? [String] == ["model-a","model-b"],
                    "内置渠道的模型列表被拦截")

        // 删除资源时一并清除名单。
        _ = try restarted.handle(["action":"retire","uri":builtin],admin:true)
        try require(try restarted.db.get("model-exclusions",builtin) == nil,"删除资源后排除名单仍在")
        print("PASS 模型列表读取、排除名单保存与即时拦截、待批请求与重启后持续生效、清空恢复、删除清理")
    }
}
