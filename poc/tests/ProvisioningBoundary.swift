import Foundation

extension Boundary {
    static func provisioningContract(_ port: String) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("keyport-provision-" + UUID().uuidString)
        let service = "org.keyport.test.provision." + UUID().uuidString
        var clock = now(), cleanup = [String]()
        let engine = try Engine(root:root,service:service,provisionTime:{ clock })
        defer {
            cleanup.forEach(engine.vault.remove)
            try? FileManager.default.removeItem(at:root)
        }
        func make(_ name: String,_ method: String,_ path: String,_ encoding: String,_ response: String,
                  _ input: [String:Object] = [:]) -> Object {
            ["name":name,"method":method,"path":path,"requestEncoding":encoding,"responseFormat":response,"inputSchema":schema(input)]
        }
        let id = schema(["id":["type":"string"]])
        let manifest: Object = ["version":1,"name":"资料处理","baseURL":"http://127.0.0.1:\(port)/tenant/v1/",
                                "docsURL":"https://example.org/api#tasks","authentication":["type":"apiKeyHeader","name":"X-Api-Key"],
                                "operations":[
                                    make("createTask","POST","/tasks","json","json",[
                                        "body":schema(["jobs":["type":"array","minItems":1,"items":schema(["value":["type":"integer"]])]])
                                    ]),
                                    make("readTask","GET","/tasks/{id}","none","json",[
                                        "path":id,"query":schema(["fields":["type":"array","items":["type":"string"]]])
                                    ]),
                                    make("patchTask","PATCH","/tasks/{id}","form","text",[
                                        "path":id,"body":schema(["tags":["type":"array","items":["type":"string"]]])
                                    ]),
                                    make("replaceTask","PUT","/tasks/{id}","json","json",[
                                        "path":id,"body":["type":"array","items":["type":"integer"]]
                                    ]),
                                    make("removeTask","DELETE","/tasks/{id}","none","empty",["path":id]),
                                    make("headTask","HEAD","/tasks/{id}","none","empty",["path":id]),
                                    make("credentialEcho","GET","/echo","none","json"),
                                    make("redirected","GET","/redirect","none","text")
                                ]]
        func publicCall(_ engine: Engine,_ action: String,_ args: Object = [:]) throws -> Object {
            try engine.handle(args.merging(["action":action]) { _, right in right },admin:false)
        }
        func admin(_ engine: Engine,_ action: String,_ args: Object = [:]) throws -> Object {
            try engine.handle(args.merging(["action":action]) { _, right in right },admin:true)
        }
        let scoped = try publicCall(engine,"provisionValidate",["manifest":manifest])
        try require(scoped["valid"] as? Bool == true,"有效 Manifest 被拒绝")
        var invalid = manifest
        invalid["authentication"] = ["type":"oauth"]
        let diagnosis = try publicCall(engine,"provisionValidate",["manifest":invalid])
        try require((diagnosis["diagnostics"] as? [Object])?.first?["path"] as? String == "/authentication/type","能力诊断未指明字段")
        invalid = manifest
        invalid["secret"] = "keyport-provision-fixture-secret"
        try require(try publicCall(engine,"provisionValidate",["manifest":invalid])["valid"] as? Bool == false,"草案接受了凭证")
        try denied { _ = try publicCall(engine,"provisionApprove") }
        try denied { _ = try publicCall(engine,"provisionQueue") }
        let requestID = UUID().uuidString
        func submit(_ engine: Engine,_ manifest: Object,_ requestID: String = UUID().uuidString) throws -> Object {
            try publicCall(engine,"provisionSubmit",["manifest":manifest,"requestID":requestID])
        }
        let first = try submit(engine,manifest,requestID)
        let ticket = try field(first,"ticket")
        try require(first["state"] as? String == "awaiting_approval" && first["uri"] == nil,"给未批准草案返回了资源")
        let same = try submit(engine,manifest)
        try require(same["ticket"] as? String == ticket,"重复提交没有合并到原草案")
        try require(try (publicCall(engine,"list")["resources"] as? [Object])?.count == 1,"公共资源列表出现了草案")
        let stagedKey = UUID().uuidString
        try engine.vault.add(stagedKey,Data("staged".utf8))
        cleanup.append(stagedKey)
        // 只在单元试验注入一次进程中断后的暂存回执。
        try engine.db.put("provision-staging",ticket,["ticket":ticket,"accounts":[stagedKey]])
        let restarted = try Engine(root:root,service:service,provisionTime:{ clock })
        try denied { _ = try restarted.vault.read(stagedKey) }
        let draft = try admin(restarted,"provisionQueue")["draft"] as? Object ?? [:]
        try require(draft["ticket"] as? String == ticket,"重启未恢复待批草案")
        let approval: Object = ["ticket":ticket,"revision":try field(draft,"hash"),
                                "operations":["createTask","readTask","patchTask","replaceTask","removeTask","headTask","credentialEcho","redirected"],
                                "secret":"keyport-provision-fixture-secret"]
        try denied { _ = try admin(restarted,"provisionApprove",approval.merging(["secret":"bad key"]){ _, right in right }) }
        try require(try publicCall(restarted,"provisionStatus",["ticket":ticket])["state"] as? String == "awaiting_approval",
                    "凭证校验失败后无法重试")
        let ready = try admin(restarted,"provisionApprove",approval), uri = try field(ready,"uri")
        let saved = try restarted.resource(uri)
        cleanup.append(try field(saved,"credentialRef"))
        if let seal = try restarted.db.get("access",uri)?["seal"] as? String { cleanup.append(seal) }
        let rollbackMarker = try restarted.db.get("resource",uri)
        try require(rollbackMarker?["retired"] as? Bool == true && rollbackMarker?["credentialRef"] == nil,
                    "旧网关会看到可调用的 Manifest")
        try require(try submit(restarted,manifest,requestID)["uri"] as? String == uri,"已就绪的提交重试未复用资源")
        let describe = try publicCall(restarted,"describe",["uri":uri])
        try require(describe["manifestVersion"] as? Int == 1 && describe["access"] as? String == "localAgents","就绪资源缺少自描述或授权")
        func invoke(_ operation: String,_ input: Object = [:]) throws -> Any {
            try publicCall(restarted,"invoke",["uri":uri,"operation":operation,"input":input])["data"] as Any
        }
        let created = try invoke("createTask",["body":["jobs":[["value":7],["value":8]]]]) as? Object
        try require(created?["receipt"] as? String == "job-7-8","嵌套 JSON 请求被改写")
        let path = ["id":"job-7-8"]
        let read = try invoke("readTask",["path":path,"query":["fields":["x y","a+&b"]]]) as? [String]
        try require(read == ["x y","a+&b"],"查询数组未按重复字段原样编码")
        let patched = try invoke("patchTask",["path":path,"body":["tags":["a+b","旧 值"]]]) as? String
        try require(patched == "a+b / 旧 值","表单或纯文本结果错误")
        try require(try invoke("replaceTask",["path":path,"body":[4,5]]) as? [Int] == [4,5],"JSON 数组根未正确发送")
        try require(try invoke("removeTask",["path":path]) is NSNull && invoke("headTask",["path":path]) is NSNull,
                    "HEAD 或 DELETE 未返回空响应")
        try denied { _ = try invoke("readTask",["path":["id":"../outside"],"query":["fields":[]]]) }
        try denied { _ = try invoke("readTask",["path":["id":"%2Fescape"],"query":["fields":[]]]) }
        try denied { _ = try invoke("createTask",["body":["jobs":[["value":true]]]]) }
        do {
            _ = try invoke("credentialEcho")
            throw Failure("响应回显没有被阻断")
        } catch let error as Failure { try require(error.code == "credential_echo","响应回显错误码不符") }
        try denied { _ = try invoke("redirected") }
        let visible = try bytes(admin(restarted,"overview"))
        try require(visible.range(of:Data("keyport-provision-fixture-secret".utf8)) == nil,"资源或审计包含明文凭证")
        _ = try admin(restarted,"access",["uri":uri,"enabled":false])
        try require(try publicCall(restarted,"invoke",["uri":uri,"operation":"headTask","input":["path":path]])["state"] as? String == "awaiting_approval",
                    "撤销后仍直接调用")
        _ = try admin(restarted,"retire",["uri":uri,"undoable":true])
        try denied { _ = try publicCall(restarted,"describe",["uri":uri]) }
        _ = try admin(restarted,"restoreRetiredResource",["uri":uri])
        _ = try publicCall(restarted,"describe",["uri":uri])
        let cancelled = try field(submit(restarted,manifest),"ticket")
        try require(try publicCall(restarted,"provisionCancel",["ticket":cancelled])["state"] as? String == "cancelled","取消状态不符")
        let expiring = try field(submit(restarted,manifest),"ticket")
        clock += 901
        try require(try publicCall(restarted,"provisionStatus",["ticket":expiring])["state"] as? String == "expired","过期草案仍待审批")
        print("PASS Manifest 校验、审批事务、持久票据、原生传输、额度授权、响应脱敏、取消和过期")
    }
}
