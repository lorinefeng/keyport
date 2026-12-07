import AVFoundation
import CryptoKit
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
        let video = make("saveVideo","GET","/video","none","file")
            .merging(["mediaType":"video/mp4"]) { _, value in value }
        let videoEcho = make("videoEcho","GET","/video-echo","none","file")
            .merging(["mediaType":"video/mp4"]) { _, value in value }
        let manifest: Object = ["version":1,"name":"资料处理","baseURL":"http://127.0.0.1:\(port)/tenant/v1/",
                                "docsURL":"https://example.org/api#tasks","authentication":["type":"apiKeyHeader","name":"X-Api-Key"],
                                "operations":[
                                    make("createTask","POST","/tasks","json","json",[
                                        "body":schema(["jobs":["type":"array","minItems":1,"items":schema(["value":["type":"integer"]])],
                                                       "model":["type":"string","enum":["approved-model"]]])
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
                                    make("redirected","GET","/redirect","none","text"),
                                    video,videoEcho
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
                                "operations":["createTask","readTask","patchTask","replaceTask","removeTask","headTask","credentialEcho","redirected",
                                              "saveVideo","videoEcho"],
                                "secret":"keyport-provision-fixture-secret"]
        try denied { _ = try admin(restarted,"provisionApprove",approval.merging(["secret":"bad key"]){ _, right in right }) }
        try require(try publicCall(restarted,"provisionStatus",["ticket":ticket])["state"] as? String == "awaiting_approval",
                    "凭证校验失败后无法重试")
        let ready = try admin(restarted,"provisionApprove",approval), uri = try field(ready,"uri")
        let saved = try restarted.resource(uri)
        cleanup.append(try field(saved,"credentialRef"))
        for (key,value): (String,Any) in [("baseURL","http://127.0.0.1:\(port)/another-account"),
                                          ("authentication",["type":"bearer"])] {
            var other = manifest
            other[key] = value
            let request = try submit(restarted,other)
            let otherTicket = try field(request,"ticket")
            let otherDraft = try admin(restarted,"provisionQueue")["draft"] as? Object ?? [:]
            try require((otherDraft["credentialSources"] as? [Object])?.isEmpty == true,"不同端点或鉴权进入了凭证建议")
            let forged = try approval.merging(["ticket":otherTicket,"revision":field(otherDraft,"hash"),
                "credentialSource":uri,"credentialRevision":digest(bytes(saved)),"secret":""]) { _, right in right }
            try denied { _ = try admin(restarted,"provisionApprove",forged) }
            _ = try publicCall(restarted,"provisionCancel",["ticket":otherTicket])
        }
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
        let expiry = now() + 3600
        _ = try admin(restarted,"access",["uri":uri,"enabled":true,
                                         "options":["operations":approval["operations"]!,"dailyLimit":13,"expiresAt":expiry]])
        if let seal = try restarted.db.get("access",uri)?["seal"] as? String { cleanup.append(seal) }
        let created = try invoke("createTask",["body":["jobs":[["value":7],["value":8]],"model":"approved-model"]]) as? Object
        try require(created?["receipt"] as? String == "job-7-8","嵌套 JSON 请求被改写")
        let priorUsage = try restarted.db.get("direct-usage",uri + "/createTask")
        let initialSpec = try publicCall(restarted,"describe",["uri":uri])
        let original = initialSpec["manifest"] as? Object ?? [:]
        let revision = try field(initialSpec,"manifestRevision")
        var revised = original
        var operations = original["operations"] as? [Object] ?? []
        let create = operations.firstIndex { $0["name"] as? String == "createTask" }!
        let jobFields: [String:Object] = ["jobs":["type":"array","minItems":1,"items":schema(["value":["type":"integer"]])],
                                         "model":["type":"string","enum":["approved-model"]]]
        let image = "data:image/png;base64," + String(repeating:"A",count:112 * 1024)
        let transparentInput: Object = ["body":["jobs":[["value":7],["value":8]],"background":"transparent",
                                                "image":image,"model":"approved-model"]]
        try denied { _ = try invoke("createTask",transparentInput) }
        let addedFields: [String:Object] = ["background":["type":"string","enum":["transparent","opaque"]],
                                           "image":["type":"string","maxLength":200_000]]
        operations[create]["inputSchema"] = schema(["body":schema(jobFields.merging(addedFields) { _, new in new },required:["jobs","model"])])
        revised["operations"] = operations
        func revise(_ manifest: Object,_ hash: String,_ id: String = UUID().uuidString) throws -> Object {
            try publicCall(restarted,"provisionRevise",["uri":uri,"revision":hash,"manifest":manifest,"requestID":id])
        }
        for (field,value): (String,Any) in [("baseURL","http://127.0.0.1:\(port)/elsewhere"),
                                           ("authentication",["type":"bearer"])] {
            var crossed = revised
            crossed[field] = value
            try denied { _ = try revise(crossed,revision) }
        }
        let updateID = UUID().uuidString
        let patchedManifest = try revise(revised,revision,updateID)
        try require(patchedManifest["state"] as? String == "ready" && patchedManifest["uri"] as? String == uri &&
                    patchedManifest["_wakeDesktop"] == nil,"同接口的可选字段触发了重复授权或另建资源")
        try require(try revise(revised,revision,updateID)["ticket"] as? String == patchedManifest["ticket"] as? String,
                    "断线重试重复修改了资源")
        try denied { _ = try revise(revised,revision) }
        try require(try bytes(restarted.db.get("direct-usage",uri + "/createTask") ?? [:]) == bytes(priorUsage ?? [:]),
                    "修订重置了用量")
        let patchedResource = try restarted.resource(uri)
        cleanup.append(try field(patchedResource,"credentialRef"))
        if let seal = try restarted.db.get("access",uri)?["seal"] as? String { cleanup.append(seal) }
        let policy = try restarted.accessPolicy(patchedResource)
        try require(policy?["dailyLimit"] as? Int == 13 && policy?["expiresAt"] as? Int == expiry,"修订改变了用量限制或授权期限")
        let transparent = try invoke("createTask",transparentInput) as? Object
        try require(transparent?["receipt"] as? String == "transparent-image-received","参考图与透明字段未抵达上游")
        let patchHash = try field(publicCall(restarted,"describe",["uri":uri]),"manifestRevision")
        var outOfModel = revised
        var newModel = operations
        newModel[create]["inputSchema"] = schema(["body":schema(["model":["type":"string","enum":["other-model"]]])])
        outOfModel["operations"] = newModel
        try denied { _ = try revise(outOfModel,patchHash) }
        operations.append(make("readNewTask","GET","/new","none","json"))
        revised["operations"] = operations
        let approvedUpdate = try revise(revised,patchHash)
        try require(approvedUpdate["state"] as? String == "ready" && approvedUpdate["uri"] as? String == uri &&
                    approvedUpdate["_wakeDesktop"] == nil,"原授权范围内新增接口触发了弹窗")
        try require(try (admin(restarted,"provisionQueue")["draft"]) is NSNull,"修订留下了待确认草案")
        let updatedResource = try restarted.resource(uri)
        cleanup.append(try field(updatedResource,"credentialRef"))
        if let seal = try restarted.db.get("access",uri)?["seal"] as? String { cleanup.append(seal) }
        try require(try (invoke("readNewTask") as? Object)?["receipt"] as? String == "old-key-reused","新增接口未沿用钥匙串凭证")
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
        let media = try invoke("saveVideo") as? Object ?? [:]
        let file = URL(fileURLWithPath:try field(media,"file"))
        let stream = try FileHandle(forReadingFrom:file)
        defer { try? stream.close() }
        var checksum = SHA256(), total = 0
        while let chunk = try stream.read(upToCount:1_048_576), !chunk.isEmpty {
            total += chunk.count
            checksum.update(data:chunk)
        }
        try require(total == 100 * 1024 * 1024 && media["bytes"] as? Int == total,"媒体体积不符")
        try require(checksum.finalize().map { String(format:"%02x",$0) }.joined() == media["sha256"] as? String,
                    "媒体回执哈希不符")
        try require(AVURLAsset(url:file).isPlayable,"保存的视频无法播放")
        do {
            _ = try invoke("videoEcho")
            throw Failure("媒体凭证回显未被阻断")
        } catch let error as Failure { try require(error.code == "credential_echo","媒体凭证回显诊断不符") }
        let files = try FileManager.default.contentsOfDirectory(atPath:file.deletingLastPathComponent().path)
        try require(files == [file.lastPathComponent],"失败的媒体请求留下了文件")
        let visible = try bytes(admin(restarted,"overview"))
        try require(visible.range(of:Data("keyport-provision-fixture-secret".utf8)) == nil,"资源或审计包含明文凭证")
        _ = try admin(restarted,"access",["uri":uri,"enabled":true,"options":["operations":["headTask"]]])
        if let seal = try restarted.db.get("access",uri)?["seal"] as? String { cleanup.append(seal) }
        let restrictedVersion = try field(publicCall(restarted,"describe",["uri":uri]),"manifestRevision")
        operations.append(make("readExtraTask","GET","/extra","none","json"))
        var extra = revised
        extra["operations"] = operations
        try denied { _ = try revise(extra,restrictedVersion) }
        _ = try admin(restarted,"access",["uri":uri,"enabled":false])
        let revokedVersion = try field(publicCall(restarted,"describe",["uri":uri]),"manifestRevision")
        try denied { _ = try revise(revised,revokedVersion) }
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
        clock += 86401
        try restarted.pruneProvisioning()
        try denied { _ = try publicCall(restarted,"provisionStatus",["ticket":ticket]) }
        let afterCleanup = try Engine(root:root,service:service,provisionTime:{ clock })
        try require(try publicCall(afterCleanup,"describe",["uri":uri])["uri"] as? String == uri,
                    "已创建的资源随申请票据被清理或在重启后丢失")
        print("PASS Manifest 校验、审批事务、持久票据、原生传输、额度授权、响应脱敏、取消和过期")
        print("PASS Manifest 无感补参数和接口，复用原凭证，保留用量和授权期限，拒绝变更目标模型与已收紧的权限")
        print("PASS 100 MiB 可播放视频写入与 SHA-256 校验，拒绝保存包含凭证的媒体")
    }
}
