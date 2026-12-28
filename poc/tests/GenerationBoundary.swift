import Foundation

extension Boundary {
    static func multipartContract() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:folder) }
        let front = folder.appendingPathComponent("front.png")
        let back = folder.appendingPathComponent("back.png")
        try Data(repeating:7,count:128).write(to:front)
        try Data(repeating:9,count:256).write(to:back)
        let schema: Object = ["type":"object","required":["body"],"additionalProperties":false,
            "properties":["body":["type":"object","required":["front","back","reference_mode"],
                "additionalProperties":false,"properties":[
                    "front":["type":"string","format":"binary"],
                    "back":["type":"string","format":"binary"],
                    "reference_mode":["type":"string","enum":["front_back"]]]]]]
        let raw: Object = ["name":"submitJob","method":"POST","path":"/v1/jobs",
            "requestEncoding":"multipart","responseFormat":"json",
            "idempotencyHeader":"Idempotency-Key","inputSchema":schema]
        let operation = try ManifestOperation(raw,"/operations/0",credentialName:nil)
        let input: Object = ["body":["front":["file":front.path],"back":["file":back.path],
                              "reference_mode":"front_back"]]
        let endpoint = try CustomEndpoint("https://zara.example")
        let request = try operation.request(input,endpoint:endpoint)
        try require(request.url == "https://zara.example/v1/jobs" && request.contentType?.hasPrefix("multipart/form-data; boundary=") == true,
                    "multipart 地址或 Content-Type 错误")
        let payload = request.body.map { String(decoding:$0,as:UTF8.self) } ?? ""
        try require(payload.contains("name=\"reference_mode\"") && payload.contains("front.png") &&
                    payload.contains("back.png") && payload.contains("front_back"),"multipart 文本字段或文件名缺失")
        let zip: Object = ["name":"downloadArtifact","method":"GET","path":"/v1/artifacts/{name}",
            "requestEncoding":"none","responseFormat":"file","inputSchema":["type":"object","required":["path"],
                "additionalProperties":false,"properties":["path":["type":"object","required":["name"],
                    "additionalProperties":false,"properties":["name":["type":"string"]]]]]]
        let zipOperation = try ManifestOperation(zip,"/operations/1",credentialName:nil)
        try require(zipOperation.mediaType == "application/octet-stream","未声明 mediaType 时没有使用通用文件类型")
        print("PASS multipart 文件字段、文本字段、幂等头声明与通用二进制响应")
    }

    static func mediaTransferContract(_ origin: String) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let endpoint = try CustomEndpoint(origin)
        func download(_ path: String, method: String = "GET") throws -> Object {
            try retrieveMedia(url:origin + path,method:method,body:nil,contentType:nil,endpoint:endpoint,
                              header:nil,secret:"fixture-secret",mediaType:"video/mp4",root:root,limit:64,
                              progress:nil,idleSeconds:2)
        }
        let content = Data("0000ftyp-fixture-0123456789".utf8)
        let hash = digest(content)
        for path in ["/slow","/resume","/range-ignored","/range-wrong","/no-etag","/http-retry"] {
            let asset = try download(path)
            try require(asset["sha256"] as? String == hash && asset["name"] as? String == "clip.mp4",
                        "媒体重试后内容或文件名错误 " + path)
        }
        do {
            _ = try download("/stalled",method:"POST")
            throw Failure("媒体传输应因正文空闲超时")
        } catch let error as Failure where error.code == "asset_transport" {
            try require(error.details?["httpStatus"] as? Int == 200 && error.details?["phase"] as? String == "body" &&
                        error.details?["bytesReceived"] as? Int == 12 && error.details?["attempts"] as? Int == 1,
                        "超时诊断缺少正文阶段、字节数或尝试次数")
        }
        do {
            _ = try download("/forbidden")
            throw Failure("鉴权拒绝应保持 HTTP 403")
        } catch let error as Failure where error.code == "upstream_auth" {
            try require(error.details?["httpStatus"] as? Int == 403 && error.details?["attempts"] as? Int == 1,
                        "鉴权拒绝不应自动重试")
        }
        do {
            _ = try download("/first-byte")
            throw Failure("应该返回首字节超时")
        } catch let error as Failure where error.code == "asset_transport" {
            try require(error.details?["phase"] as? String == "first_byte" &&
                        error.details?["httpStatus"] == nil && error.details?["attempts"] as? Int == 3,
                        "首字节超时诊断或重试次数错误")
        }

        let operation = try ManifestOperation(["name":"downloadVideo","method":"GET","path":"/generations/{job_id}/result",
            "requestEncoding":"none","responseFormat":"file","mediaType":"video/mp4",
            "inputSchema":schema(["path":schema(["job_id":["type":"string"]],required:["job_id"])],required:["path"])],
            "/operations/0",credentialName:nil)
        let input: Object = ["path":["job_id":"abc"]]
        let cache = TaskMediaCache(root:root)
        func fetch(_ cache: TaskMediaCache, binding: String = "same", input: Object) throws -> Object {
            try executeManifestRequest(operation:operation,input:input,endpoint:endpoint,secret:"",header:nil,
                                       requestID:nil,root:root,progress:nil,taskCache:cache,resourceBinding:binding)
        }
        let first = try fetch(cache,input:input)
        let reopened = try fetch(TaskMediaCache(root:root),input:input)
        try require(first["assetReused"] == nil && reopened["assetReused"] as? Bool == true &&
                    first["file"] as? String == reopened["file"] as? String,"重启后同任务未复用已保存文件")
        let separate = try fetch(cache,binding:"other-account",input:input)
        try require(separate["assetReused"] == nil && separate["file"] as? String != first["file"] as? String,
                    "不同资源或凭证错误复用")
        try FileManager.default.removeItem(atPath:field(first,"file"))
        let replaced = try fetch(cache,input:input)
        try require(replaced["assetReused"] == nil && replaced["file"] as? String != first["file"] as? String,
                    "已移除的文件不应命中")
        let parallel = ["path":["job_id":"parallel"]]
        let concurrent = DispatchQueue(label:"media-cache-test",attributes:.concurrent)
        let group = DispatchGroup()
        let lock = NSLock()
        var parallelPaths = [String]()
        for _ in 0..<4 {
            concurrent.async(group:group) {
                let file = try? field(fetch(cache,input:parallel),"file")
                lock.lock()
                if let file { parallelPaths.append(file) }
                lock.unlock()
            }
        }
        group.wait()
        try require(parallelPaths.count == 4 && Set(parallelPaths).count == 1,"同任务并发下载未合并")
        print("PASS 媒体空闲超时、诊断、安全续传、文件复用及并发")
    }

    static func generationProperties() throws {
        // 每次复跑使用同样的种子，以便定位某一组组合失败。
        var random: UInt64 = 0x6B6579706F7274
        func choose(_ count: Int) -> Int {
            random = random &* 2_862_933_555_777_941_757 &+ 3_037_000_493
            return Int((random >> 32) % UInt64(count))
        }
        let states = ["queued","sending","submitted","running","awaiting_approval",
                      "succeeded","failed","not_sent","outcome_unknown"]
        let active = Set(states.prefix(4))
        let failures: Set<String> = ["failed","not_sent","outcome_unknown"]
        let finishable: Set<String> = ["succeeded","failed","not_sent"]
        let cutoff = now() - detailedHistoryDays * 86400
        for iteration in 0..<24 {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at:root) }
            let store = try Store(root)
            let channels = ["keyport://api/fixture-a","keyport://api/fixture-b"]
            let channel = channels[choose(channels.count)]
            var expected = [String:Object]()
            var archived = Set<String>(), failureIDs = Set<String>(), activeIDs = Set<String>(), assetIDs = Set<String>()
            for item in 0..<40 {
                let id = String(format:"ABCD0000-0000-4000-8000-%012X",iteration*40 + item)
                let state = states[choose(states.count)]
                let uri = channels[choose(channels.count)]
                let hasAssets = choose(3) == 0
                let hasPoll = choose(5) == 0
                var receipt: Object = ["receiptID":id,"uri":uri,"state":state,
                                       "updatedAt":cutoff - 1,"fingerprint":"原请求-" + id]
                if hasAssets {
                    let asset = ["file":"/fixture/file.mp4"]
                    if item.isMultiple(of:2) { receipt["assets"] = [asset] }
                    else { receipt["asset"] = asset }
                }
                if hasPoll { receipt["pollAt"] = cutoff }
                try store.put(callReceiptKind,id,receipt)
                expected[id] = receipt
                if uri == channel, finishable.contains(state), !hasPoll { archived.insert(id) }
                if active.contains(state) { activeIDs.insert(id) }
                if failures.contains(state) { failureIDs.insert(id) }
                if hasAssets { assetIDs.insert(id) }
            }
            try store.put("audit","meter",["uri":channel,"at":cutoff - 1,"status":"成功",
                                           "inputTokens":22,"outputTokens":7,"tokenReservation":5])
            let reader = try Store(root,readOnly:true)
            func listed(_ filter: String) throws -> Set<String> {
                Set(try reader.generationReceipts(filter).rows.map { try field($0,"receiptID") })
            }
            try require(try listed("active") == activeIDs && listed("failed") == failureIDs &&
                        listed("assets") == assetIDs,"筛选误分调用状态或漏掉旧版单产物，种子组 \(iteration)")
            let archive = try store.archiveGenerationReceipts(channel)
            let batch = try field(archive,"batch")
            try require(try listed("archived") == archived && listed("all") == Set(expected.keys).subtracting(archived) &&
                        listed("active") == activeIDs && listed("failed") == failureIDs.subtracting(archived) &&
                        listed("assets") == assetIDs.subtracting(archived),"归档改变了其他渠道或查询可用性，种子组 \(iteration)")
            try require(try store.archiveGenerationReceipts(channel)["count"] as? Int == 0,"归档重试改写了批次")
            let later = "ABCD0000-0000-4000-8000-00000000ABCD"
            try store.put(callReceiptKind,later,["receiptID":later,"uri":channel,"state":"succeeded","updatedAt":cutoff - 1])
            _ = try store.archiveGenerationReceipts(channel)
            _ = try store.restoreGenerationReceipts(channel,batch:batch,receipt:nil)
            try require(try listed("archived") == [later],"撤销时影响了同一渠道的后续批次")
            for (id,original) in expected {
                try require(try store.get(callReceiptKind,id).map { try bytes($0) } == bytes(original),
                            "归档应保留原调用、幂等信息和产物")
            }
            try store.compactHistory(before:cutoff)
            try require(try listed("archived") == [later],"历史清理抹掉了归档记录")
            let visible = try listed("all")
            try require(archived.isSubset(of:visible),"恢复的旧记录一刷新又消失")
            try require(try store.resourceModelTokens(channel) == (29,5),"归档或清理改变了累计 Token 额度")
            _ = try store.restoreGenerationReceipts(channel,batch:nil,receipt:later)
            try require(try listed("archived").isEmpty && listed("all").contains(later),"按条恢复失效")
        }
        print("PASS 24 组生成回执属性：筛选组合、批次撤销、并存任务、幂等、文件引用和累计额度")
        try assetFilenameProperties()
        try projectPricingProperties()
        try projectGalleryPagination()
        try projectApprovalMigration()
    }

    private static func projectApprovalMigration() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let db = try Store(root)
        let ticket = UUID().uuidString, expired = UUID().uuidString
        let location = root.resolvingSymlinksInPath().path
        let attributes = try FileManager.default.attributesOfItem(atPath:location)
        let identity = "\(attributes[.systemNumber] as! NSNumber):\(attributes[.systemFileNumber] as! NSNumber)"
        let pending: Object = ["id":ticket,"kind":"create","name":"旧申请","directory":location,"identity":identity,
                               "state":"pending","createdAt":now()]
        try db.put("project-request",ticket,pending)
        try db.put("project-request",expired,pending.merging(["id":expired,"name":"过期申请","createdAt":now()-86400]) { _, new in new })
        let engine = try Engine(root:root)
        let answer = try engine.projectCommand("projectStatus",["id":ticket])
        let original = try field(answer,"projectID")
        try require(answer["state"] as? String == "ready","升级后旧待批项目仍在等待")
        try require(try engine.projectCommand("projectStatus",["id":expired])["state"] as? String == "expired","过期项目被重新创建")
        let repeated = try engine.projectCommand("projectCreate",["name":"旧申请","directory":location])
        try require(repeated["projectID"] as? String == original,"旧项目重试产生重复文件夹")
        let other = try engine.projectCommand("projectCreate",["name":"同目录新项目","directory":location])
        try require(other["state"] as? String == "ready" && other["projectID"] as? String != original &&
                    engine.projectCommand("projectResolve",["directory":location])["state"] as? String == "ambiguous",
                    "相同目录的不同项目被误合并")
        print("PASS 项目升级自动迁移、过期保护、幂等复用及同目录的独立项目")
    }

    private static func projectGalleryPagination() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let db = try Store(root), projectID = UUID().uuidString, other = UUID().uuidString
        try db.put("project",projectID,["id":projectID,"name":"图库"])
        var expected = Set<String>()
        for position in 0..<54 {
            let id = UUID().uuidString
            let file: Object = ["file":"/assets/\(id).png","mediaType":"image/png"]
            var row: Object = ["projectID":position == 53 ? other : projectID,"createdAt":1000]
            if position == 0 { row["asset"] = file }
            else { row["assets"] = [file] }
            try db.put("call-receipt",id,row)
            if position != 53 { expected.insert(id) }
            if position == 0 { try db.put("generation-archive",id,["archived":1]) }
        }
        let first = try db.projectAssetPage(["projectID":projectID])
        guard let cursor = first["before"] as? Object else { throw Failure("项目图库缺少下一页游标") }
        // A newly generated file must not shift the cursor for the open gallery.
        try db.put("call-receipt",UUID().uuidString,
                   ["projectID":projectID,"createdAt":1001,"assets":[["file":"/assets/new.png"]]])
        let next = try db.projectAssetPage(["projectID":projectID,"before":cursor])
        let firstRows = first["receipts"] as? [Object] ?? []
        let nextRows = next["receipts"] as? [Object] ?? []
        let all = firstRows + nextRows
        try require(firstRows.count == 48 && nextRows.count == 5 && next["before"] == nil &&
                    Set(all.compactMap { $0["id"] as? String }) == expected && all.contains { $0["asset"] is Object },
                    "项目图库分页重复、遗漏、串项目或丢掉旧版资产")
        print("PASS 项目图库图像游标、跨页、归档产物、旧版资产结构与项目隔离")
    }

    private static func projectPricingProperties() throws {
        let data: Object = ["usage":["input_tokens":1_000,"output_tokens":500,"cache_read_input_tokens":200,
            "cache_creation_input_tokens":100,"cache_creation":["ephemeral_1h_input_tokens":50]]]
        let pricing: Object = ["input":"3","output":"15","cache_read":"0.3","cache_write":"3.75"]
        try require(ModelTokenUsage(data,wire:.anthropic)?.publicEstimate(pricing) == Decimal(string:"0.0110475"),
                    "Anthropic 缓存写入时长重复计费或计价不准")
        let rule: Object = ["unit":"image","currency":"USD","unitPrice":"0.04","quantityPointer":"/body/n",
                            "responseQuantityPointer":"/usage/generated_images","billedAmountPointer":"/usage/amount"]
        let plan: Object = ["quantity":"3","rule":rule,"source":"desktop"]
        try require(operationCharge(plan,state:"reserved")["amount"] as? String == "0.12","估算预留精度错误")
        let result: Object = ["data":["usage":["generated_images":2,"amount":"0.06"]]]
        let charge = operationCharge(plan,response:result,state:"estimated")
        try require(charge["state"] as? String == "confirmed" && charge["amount"] as? String == "0.06" &&
                    charge["quantity"] as? String == "2","上游结算未替换预留")
        try denied { _ = try OperationMetering(rule,"/metering") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let db = try Store(root), projectID = UUID().uuidString
        let uri = "keyport://api/example"
        try db.put("project",projectID,["id":projectID,"name":"项目"])
        let row: Object = ["uri":uri,"at":now()-600,"operation":"draw","status":"成功",
                           "projectID":projectID,"charge":charge,"reason":"仅限调用明细"]
        try db.put("audit","finished",row)
        let before = try bytes(db.projectFinancials(["projectID":projectID]))
        try db.compactHistory(before:now()-60)
        try db.compactHistory(before:now()-60)
        try require(try before == bytes(db.projectFinancials(["projectID":projectID])) &&
                    db.get("billing-history","finished")?["reason"] == nil,"费用归档改变了统计或保留无关明细")
        print("PASS 项目费用 Decimal 计价、缓存写入时长、媒体预留与实际结算、历史保留")
    }

    private static func assetFilenameProperties() throws {
        let secret = "fixture-header-secret"
        func name(_ header: String) -> String? {
            suggestedAssetName(header,mediaType:"audio/mpeg",suffix:"mp3",secret:secret)
        }
        let safe = CharacterSet(charactersIn:"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        for index in 0..<24 {
            let original = "中文录音 \(index).mp3"
            let encoded = original.addingPercentEncoding(withAllowedCharacters:safe)!
            try require(name("attachment; filename=\"fallback.mp3\"; filename*=UTF-8''" + encoded) == original,
                        "文件名属性：应优先读取 UTF-8 名称")
            let described = "file;\(index).mp3"
            try require(name("inline; filename=\"\(described)\"") == described,"文件名属性：引号中的分号丢失")
            for path in ["../../sample\(index).command","folder\\sample\(index).exe"] {
                let encodedPath = path.addingPercentEncoding(withAllowedCharacters:safe)!
                let suggestion = name("attachment; filename*=UTF-8''" + encodedPath) ?? ""
                try require(suggestion.hasSuffix(".mp3") && !suggestion.contains("/") && !suggestion.contains("\\"),
                            "文件名属性：上游建议改变了保存路径或媒体扩展名")
            }
            let base64 = Data(secret.utf8).base64EncodedString()
            let encodedSecret = Array(secret.utf8).map { String(format:"%%%02X",$0) }.joined()
            for unsafe in [secret,base64,encodedSecret] {
                try require(name("attachment; filename=\"\(index)-\(unsafe).mp3\"") == nil,
                            "文件名属性：回执带出了凭证或其编码")
            }
        }
        for header in ["","inline","attachment; size=100","attachment; filename*=UTF-8''%00bad.mp3",
                       "attachment; filename=" + String(repeating:"x",count:1400)] {
            try require(name(header) == nil,"文件名属性：不应显示无效或过长的名称")
        }
        print("PASS 24 组产物命名属性：中文、回退名、特殊字符、已验证媒体后缀及凭证回显")
    }
}
