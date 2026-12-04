import Foundation

extension Boundary {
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
