import Foundation
import Security
import LocalAuthentication

#if !KEYPORT_VAULT_HELPER
final class Store {
    private var db: OpaquePointer?
    init(_ directory: URL, readOnly: Bool = false) throws {
        let path = directory.appendingPathComponent("catalog.sqlite").path
        if readOnly {
            try require(sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, "无法读取本地数据库")
            sqlite3_busy_timeout(db, 500)
            return
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try require(sqlite3_open(path, &db) == SQLITE_OK, "无法打开本地数据库")
        sqlite3_busy_timeout(db, 500)
        try require(sqlite3_exec(db, "PRAGMA synchronous=FULL; CREATE TABLE IF NOT EXISTS entries(kind TEXT,id TEXT,json BLOB NOT NULL,PRIMARY KEY(kind,id))", nil,nil,nil) == SQLITE_OK, "数据库初始化失败")
        try require(sqlite3_exec(db, """
            CREATE INDEX IF NOT EXISTS audit_at ON entries(json_extract(json,'$.at')) WHERE kind='audit';
            CREATE INDEX IF NOT EXISTS audit_uri_at ON entries(json_extract(json,'$.uri'),json_extract(json,'$.at')) WHERE kind='audit';
            CREATE INDEX IF NOT EXISTS call_next_poll ON entries(json_extract(json,'$.pollAt')) WHERE kind='call-receipt';
            CREATE INDEX IF NOT EXISTS call_project ON entries(json_extract(json,'$.projectID')) WHERE kind='call-receipt';
            CREATE INDEX IF NOT EXISTS audit_project_at ON entries(json_extract(json,'$.projectID'),json_extract(json,'$.at')) WHERE kind='audit';
            CREATE INDEX IF NOT EXISTS billing_project_at ON entries(json_extract(json,'$.projectID'),json_extract(json,'$.at')) WHERE kind='billing-history';
            """, nil,nil,nil) == SQLITE_OK, "用量索引初始化失败")
    }
    deinit { sqlite3_close(db) }
    private func query(_ sql: String, _ params: [String]) throws -> [Object] {
        var stmt: OpaquePointer?
        try require(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, "数据库查询失败")
        defer { sqlite3_finalize(stmt) }
        for (i, value) in params.enumerated() {
            try require(sqlite3_bind_text(stmt, Int32(i+1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK, "数据库参数错误")
        }
        var rows = [Object]()
        var status = sqlite3_step(stmt)
        while status == SQLITE_ROW {
            if let ptr = sqlite3_column_text(stmt, 0) {
                rows.append(try decode(Data(String(cString: ptr).utf8)))
            }
            status = sqlite3_step(stmt)
        }
        try require(status == SQLITE_DONE, "数据库写入失败或条目已经存在")
        return rows
    }
    func all(_ kind: String) throws -> [Object] { try query("SELECT json FROM entries WHERE kind=? ORDER BY rowid DESC", [kind]) }
    func all(_ kind: String, idPrefix: String) throws -> [Object] {
        try query("SELECT json FROM entries WHERE kind=? AND substr(id,1,length(?))=?", [kind,idPrefix,idPrefix])
    }
    func get(_ kind: String, _ id: String) throws -> Object? { try query("SELECT json FROM entries WHERE kind=? AND id=?", [kind,id]).first }
    func put(_ kind: String, _ id: String, _ value: Object, insertOnly: Bool = false) throws {
        let op = insertOnly ? "INSERT" : "INSERT OR REPLACE"
        _ = try query(op + " INTO entries(kind,id,json) VALUES(?,?,?)", [kind,id,String(decoding: try bytes(value), as: UTF8.self)])
    }
    func transaction(_ block: () throws -> Void) throws {
        try require(sqlite3_exec(db,"BEGIN IMMEDIATE",nil,nil,nil)==SQLITE_OK,"数据库繁忙")
        do {
            try block()
            try require(sqlite3_exec(db,"COMMIT",nil,nil,nil)==SQLITE_OK,"数据库提交失败")
        } catch {
            sqlite3_exec(db,"ROLLBACK",nil,nil,nil)
            throw error
        }
    }
    func remove(_ kind: String, _ id: String) throws { _ = try query("DELETE FROM entries WHERE kind=? AND id=?", [kind,id]) }
    func provisionRequests(before time: Int) throws -> [Object] {
        try query("""
            SELECT json_object('id',id) FROM entries WHERE kind='provision-request'
                AND json_extract(json,'$.createdAt') <= CAST(? AS INTEGER)
            """, [String(time)])
    }
    func waitingProvisionDrafts(kind: String,at time: Int) throws -> [Object] {
        try query("""
            SELECT json FROM entries WHERE kind=? AND json_extract(json,'$.state')='awaiting_approval'
                AND json_extract(json,'$.expiresAt')>CAST(? AS INTEGER) ORDER BY rowid
            """,[kind,String(time)])
    }
    func resourceModelTokens(_ uri: String) throws -> (used: Int, reserved: Int) {
        let row = try query("""
            SELECT json_object('used',COALESCE(SUM(json_extract(json,'$.inputTokens') + json_extract(json,'$.outputTokens')),0),
                               'reserved',COALESCE(SUM(json_extract(json,'$.tokenReservation')),0))
            FROM entries WHERE kind='audit' AND json_extract(json,'$.uri')=?
            """, [uri]).first
        return (row?["used"] as? Int ?? 0,row?["reserved"] as? Int ?? 0)
    }
    func compactHistory(before cutoff: Int) throws {
        let selection = """
            kind='audit' AND json_extract(json,'$.at') < CAST(? AS INTEGER)
            AND json_extract(json,'$.archivedMeter') IS NULL
            AND json_extract(json,'$.costPlan') IS NULL
            AND COALESCE(json_extract(json,'$.status'),'') <> '已开始'
            """
        let args = [String(cutoff)]
        try transaction {
            let totals = try query("""
                SELECT json_object('uri',json_extract(json,'$.uri'),
                    'tokens',COALESCE(SUM(json_extract(json,'$.inputTokens') + json_extract(json,'$.outputTokens')),0),
                    'reserved',COALESCE(SUM(json_extract(json,'$.tokenReservation')),0))
                FROM entries WHERE \(selection)
                GROUP BY json_extract(json,'$.uri')
                """,args)
            for total in totals {
                let tokens = total["tokens"] as? Int ?? 0
                let reserved = total["reserved"] as? Int ?? 0
                guard let uri = total["uri"] as? String, tokens > 0 || reserved > 0 else { continue }
                // 保留旧网关可读取的计量字段，回滚后累计授权上限继续生效。
                let id = "retained-meter-" + digest(Data(uri.utf8))
                let previous = try get("audit",id)
                try put("audit",id,["uri":uri,"inputTokens":tokens + (previous?["inputTokens"] as? Int ?? 0),
                    "outputTokens":0,"tokenReservation":reserved + (previous?["tokenReservation"] as? Int ?? 0),
                    "archivedMeter":true,"at":cutoff - 1,"status":"历史用量汇总"])
            }
            _ = try query("""
                INSERT OR REPLACE INTO entries(kind,id,json)
                SELECT 'billing-history',id,json_object('at',json_extract(json,'$.at'),'uri',json_extract(json,'$.uri'),
                    'projectID',json_extract(json,'$.projectID'),'operation',json_extract(json,'$.operation'),
                    'provider',json_extract(json,'$.provider'),'model',json_extract(json,'$.model'),
                    'charge',json_extract(json,'$.charge')) FROM entries
                WHERE \(selection) AND json_extract(json,'$.charge') IS NOT NULL
                """,args)
            _ = try query("DELETE FROM entries WHERE " + selection,args)
            _ = try query("""
                UPDATE entries SET json=json_object('receiptID',json_extract(json,'$.receiptID'),
                    'uri',json_extract(json,'$.uri'),'state',json_extract(json,'$.state'),
                    'fingerprint',json_extract(json,'$.fingerprint'),'projectID',json_extract(json,'$.projectID'),
                    'detailsExpired',json('true'))
                WHERE kind='call-receipt' AND json_extract(json,'$.detailsExpired') IS NULL
                    AND (json_extract(json,'$.projectID') IS NULL OR
                        (COALESCE(json_array_length(json,'$.assets'),0)=0 AND json_type(json,'$.asset') IS NOT 'object'))
                    AND NOT EXISTS (SELECT 1 FROM entries AS archive
                                    WHERE archive.kind='generation-archive' AND archive.id=entries.id)
                    AND json_extract(json,'$.updatedAt') < CAST(? AS INTEGER)
                    AND json_extract(json,'$.state') IN ('succeeded','failed','not_sent')
                    AND json_extract(json,'$.pollAt') IS NULL
                """,args)
        }
    }

    func demoHidden() throws -> Bool { try get("preferences","studio-demo")?["hidden"] as? Bool == true }
    func recentAudit() throws -> [Object] {
        let hidden = try demoHidden()
        return try query("SELECT json FROM entries WHERE kind='audit' AND json_extract(json,'$.archivedMeter') IS NULL" +
                         (hidden ? " AND json_extract(json,'$.uri')<>?" : "") +
                         " ORDER BY rowid DESC LIMIT 40",hidden ? [demoURI] : [])
    }
    func unfinishedReceipts() throws -> [Object] {
        try query("SELECT json FROM entries WHERE kind='call-receipt' AND json_extract(json,'$.state') IN ('queued','sending')",[])
    }
    func tasksDue(at time: Int) throws -> [Object] {
        try query("""
            SELECT json FROM entries WHERE kind='call-receipt'
                AND json_extract(json,'$.pollAt') <= CAST(? AS INTEGER)
            ORDER BY json_extract(json,'$.pollAt') LIMIT 24
            """,[String(time)])
    }
    func trackedTask(uri: String,task: String,binding: String,operation: String) throws -> Object? {
        try query("""
            SELECT json FROM entries WHERE kind='call-receipt' AND json_extract(json,'$.uri')=?
                AND json_extract(json,'$.upstreamTask')=? AND json_extract(json,'$.taskBinding')=?
                AND json_extract(json,'$.statusOperation')=?
            ORDER BY rowid DESC LIMIT 1
            """,[uri,task,binding,operation]).first
    }
    func recentCallReceipts(_ uri: String?) throws -> [Object] {
        let filter = uri == nil ? "" : " AND json_extract(json,'$.uri')=?"
        return try query("""
            SELECT json FROM entries WHERE kind='call-receipt' AND json_extract(json,'$.detailsExpired') IS NULL\(filter)
            ORDER BY CASE WHEN json_extract(json,'$.state') IN ('queued','sending','submitted','running') THEN 0 ELSE 1 END,rowid DESC LIMIT 240
            """,uri.map { [$0] } ?? [])
    }

    func generationReceipts(_ filter: String,projectID: String? = nil) throws -> (rows: [Object], archived: Bool, active: Bool) {
        let archived = """
            EXISTS (SELECT 1 FROM entries AS archive WHERE archive.kind='generation-archive'
                    AND archive.id=entries.id AND json_extract(archive.json,'$.archived')=1)
            """
        let active = "json_extract(json,'$.state') IN ('queued','sending','submitted','running')"
        let failed = "json_extract(json,'$.state') IN ('failed','not_sent','outcome_unknown')"
        let scope = projectID == nil ? "" : " AND json_extract(json,'$.projectID')=?"
        let args = projectID.map { [$0] } ?? []
        let visible = "kind='call-receipt' AND json_extract(json,'$.detailsExpired') IS NULL" + scope
        let condition: String
        switch filter {
        case "all": condition = "NOT " + archived
        case "active": condition = active + " AND NOT " + archived
        case "failed": condition = failed + " AND NOT " + archived
        case "assets":
            condition = "(json_array_length(json,'$.assets')>0 OR json_type(json,'$.asset')='object') AND NOT " + archived
        case "archived": condition = archived
        default: throw Failure("调用记录筛选无效",code:"generation_filter_invalid")
        }
        let rows = try query("""
            SELECT json FROM entries WHERE \(visible) AND \(condition)
            ORDER BY CASE WHEN \(active) THEN 0 ELSE 1 END,rowid DESC LIMIT 240
            """,args)
        let counts = try query("""
            SELECT json_object('active', EXISTS (SELECT 1 FROM entries WHERE \(visible) AND \(active)),
                'archived', EXISTS (SELECT 1 FROM entries WHERE \(visible) AND \(archived)))
            """,args + args).first
        return (rows,counts?["archived"] as? Int == 1,counts?["active"] as? Int == 1)
    }

    func projectCoverReceipts() throws -> [String:[Object]] {
        let rows = try query("""
            SELECT json_object('projectID',json_extract(json,'$.projectID'),'assets',json_extract(json,'$.assets'),
                               'asset',json_extract(json,'$.asset')) FROM (
              SELECT json, row_number() OVER (PARTITION BY json_extract(json,'$.projectID') ORDER BY rowid DESC) AS rank
              FROM entries WHERE kind='call-receipt' AND json_extract(json,'$.projectID') IS NOT NULL
                AND json_extract(json,'$.state')='succeeded'
                AND (json_array_length(json,'$.assets')>0 OR json_type(json,'$.asset')='object')
            ) WHERE rank<=4
            """,[])
        return Dictionary(grouping:rows) { $0["projectID"] as? String ?? "" }
    }

    func projectAssetPage(_ input: Object) throws -> Object {
        let project = try project(field(input,"projectID"))
        var parameters = [try field(project,"id")]
        var cursorFilter = ""
        if let cursor = input["before"] as? Object,
           let id = UUID(uuidString:try field(cursor,"id")), let time = cursor["createdAt"] as? Int {
            cursorFilter = "AND (created,id)<(CAST(? AS INTEGER),?)"
            parameters += [String(time),id.uuidString]
        }
        let rows = try query("""
            SELECT json_object('id',id,'createdAt',created,'assets',json_extract(json,'$.assets'),
                               'asset',json_extract(json,'$.asset')) FROM (
                SELECT id,json,COALESCE(json_extract(json,'$.createdAt'),0) AS created
                FROM entries WHERE kind='call-receipt' AND json_extract(json,'$.projectID')=?
                    AND (json_array_length(json,'$.assets')>0 OR json_type(json,'$.asset')='object')
            ) WHERE 1 \(cursorFilter) ORDER BY created DESC,id DESC LIMIT 49
            """,parameters)
        let page = rows.prefix(48)
        var result: Object = ["receipts":Array(page)]
        if rows.count > page.count, let last = page.last {
            result["before"] = last.filter { $0.key == "id" || $0.key == "createdAt" }
        }
        return result
    }

    func archiveGenerationReceipts(_ uri: String,projectID: String? = nil) throws -> Object {
        let batch = UUID().uuidString
        let changed = try query("""
            INSERT OR REPLACE INTO entries(kind,id,json)
            SELECT 'generation-archive',id,json_object('uri',?,'archived',1,'batch',?)
            FROM entries WHERE kind='call-receipt' AND json_extract(json,'$.uri')=?
                AND json_extract(json,'$.detailsExpired') IS NULL
                AND json_extract(json,'$.state') IN ('succeeded','failed','not_sent')
                AND json_extract(json,'$.pollAt') IS NULL
                \(projectID == nil ? "" : "AND json_extract(json,'$.projectID')=?")
                AND NOT EXISTS (SELECT 1 FROM entries AS archive WHERE archive.kind='generation-archive'
                                AND archive.id=entries.id AND json_extract(archive.json,'$.archived')=1)
            RETURNING json_object('id',id)
            """,[uri,batch,uri] + (projectID.map { [$0] } ?? []))
        return ["count":changed.count,"batch":batch]
    }

    func restoreGenerationReceipts(_ uri: String,batch: String?,receipt: String?,projectID: String? = nil) throws -> Object {
        var conditions = "kind='generation-archive' AND json_extract(json,'$.archived')=1 AND json_extract(json,'$.uri')=?"
        var parameters = [uri]
        if let projectID {
            conditions += " AND EXISTS (SELECT 1 FROM entries AS call WHERE call.kind='call-receipt' AND call.id=entries.id AND json_extract(call.json,'$.projectID')=?)"
            parameters.append(projectID)
        }
        if let batch {
            conditions += " AND json_extract(json,'$.batch')=?"
            parameters.append(batch)
        }
        if let receipt {
            conditions += " AND id=?"
            parameters.append(receipt)
        }
        let changed = try query("""
            UPDATE entries SET json=json_set(json,'$.archived',0)
            WHERE \(conditions) RETURNING json_object('id',id)
            """,parameters)
        return ["count":changed.count]
    }

    func usageDashboard(_ request: Object) throws -> Object {
        var conditions = ["kind='audit'","json_extract(json,'$.archivedMeter') IS NULL"]
        var values = [String]()
        if try demoHidden() {
            conditions.append("json_extract(json,'$.uri')<>?")
            values.append(demoURI)
        }
        if request["withoutModel"] as? Bool == true { conditions.append("json_extract(json,'$.model') IS NULL") }
        for (name,key,operatorSQL) in [("uri","uri","="),("model","model","="),("operation","operation","="),("projectID","projectID","=")] {
            if let value = request[name] as? String, !value.isEmpty {
                conditions.append("json_extract(json,'$." + key + "')" + operatorSQL + "?")
                values.append(value)
            }
        }
        for (key,op) in [("start",">="),("end","<")] {
            if let time = request[key] as? Int {
                conditions.append("json_extract(json,'$.at')" + op + "CAST(? AS INTEGER)")
                values.append(String(time))
            }
        }
        let source = " FROM entries WHERE " + conditions.joined(separator:" AND ")
        if request["details"] as? Bool == true {
            let page = min(40_000,max(0,request["offset"] as? Int ?? 0))
            let rows = try query("SELECT json_set(json,'$.id',id)" + source +
                                 " ORDER BY json_extract(json,'$.at') DESC,rowid DESC LIMIT 26 OFFSET CAST(? AS INTEGER)",
                                 values + [String(page)])
            return ["calls":Array(rows.prefix(25)), "hasMore":rows.count > 25]
        }
        let groups = try query("""
            SELECT json_object(
                'uri',uri,'provider',MAX(provider),'model',model,'operation',operation,
                'count',COUNT(*),'latest',MAX(at),'success',SUM(CASE WHEN status='成功' THEN 1 ELSE 0 END),
                'inputTokens',SUM(input),'outputTokens',SUM(output),'metered',COUNT(input),
                'cacheReadTokens',SUM(cache), 'cacheInputTokens',SUM(CASE WHEN cache IS NOT NULL THEN input END),
                'firstTokenMS',AVG(first), 'tokensPerSecond',AVG(tps),
                'estimatedUSD',SUM(cost),'priced',COUNT(cost)
            ) FROM (
                SELECT json_extract(json,'$.uri') AS uri, json_extract(json,'$.provider') AS provider,
                    json_extract(json,'$.model') AS model, json_extract(json,'$.operation') AS operation,
                    json_extract(json,'$.at') AS at, json_extract(json,'$.status') AS status,
                    json_extract(json,'$.inputTokens') AS input, json_extract(json,'$.outputTokens') AS output,
                    json_extract(json,'$.cacheReadTokens') AS cache, json_extract(json,'$.firstTokenMS') AS first,
                    json_extract(json,'$.tokensPerSecond') AS tps, json_extract(json,'$.estimatedUSD') AS cost
            """ + source + ") GROUP BY uri,model,operation ORDER BY MAX(at) DESC,uri,model,operation", values)
        return ["groups":groups]
    }

    func projectFinancials(_ input: Object) throws -> Object {
        let id = input["projectID"] as? String
        let project = try id.map { try self.project($0) }
        func rows(_ start: Int?,_ end: Int?, scoped: Bool) throws -> [Object] {
            var conditions = ["kind IN ('audit','billing-history')","json_extract(json,'$.archivedMeter') IS NULL"]
            var params = [String]()
            if try demoHidden() {
                conditions.append("json_extract(json,'$.uri')<>?")
                params.append(demoURI)
            }
            var filters = scoped ? input : [:]
            filters["projectID"] = id
            for key in ["projectID","uri","operation","provider","model"] {
                if let value = filters[key] as? String, !value.isEmpty {
                    conditions.append("json_extract(json,'$." + key + "')=?")
                    params.append(value)
                }
            }
            for (op,bound) in [(">=",start),("<",end)] {
                if let bound {
                    conditions.append("json_extract(json,'$.at')" + op + "CAST(? AS INTEGER)")
                    params.append(String(bound))
                }
            }
            return try query("SELECT json FROM entries WHERE " + conditions.joined(separator:" AND "),params)
        }
        func summary(_ rows: [Object]) -> Object {
            var totals = [String:[String:Decimal]]()
            var quantities = [String:Decimal]()
            var unknown = 0
            for row in rows {
                let charge = row["charge"] as? Object
                let legacy = charge == nil && row["estimatedUSD"] != nil
                let state = charge?["state"] as? String ?? (legacy ? "estimated" : "unknown")
                let currency = charge?["currency"] as? String ?? (legacy ? "USD" : "")
                let value = (charge?["amount"] as? String).flatMap { Decimal(string:$0,locale:Locale(identifier:"en_US_POSIX")) }
                    ?? OperationMetering.decimal(row["estimatedUSD"])
                if let unit = charge?["unit"] as? String, ["confirmed","estimated"].contains(state),
                   let quantity = OperationMetering.decimal(charge?["quantity"]) { quantities[unit,default:0] += quantity }
                if let value, !currency.isEmpty, state != "unknown" {
                    totals[currency,default:[:]][state,default:0] += value
                } else { unknown += 1 }
            }
            return ["totals":totals.mapValues { $0.mapValues(OperationMetering.string) },
                    "quantities":quantities.mapValues(OperationMetering.string),"unknown":unknown,"requests":rows.count]
        }
        var report = try summary(rows(input["start"] as? Int,input["end"] as? Int,scoped:true))
        if let budget = project?["budget"] as? Object, let currency = budget["currency"] as? String,
           let limit = OperationMetering.decimal(budget["limit"]), let month = Calendar.current.dateInterval(of:.month,for:Date()) {
            let actual = try summary(rows(Int(month.start.timeIntervalSince1970),Int(month.end.timeIntervalSince1970),scoped:false))
            let totals = (actual["totals"] as? [String:[String:String]])?[currency] ?? [:]
            let used = totals.values.compactMap { Decimal(string:$0,locale:Locale(identifier:"en_US_POSIX")) }.reduce(0,+)
            report["budget"] = budget.merging(["used":OperationMetering.string(used),"warning":used >= limit ? "exceeded" :
                used >= limit * Decimal(8) / 10 ? "near" : "ok","unknown":actual["unknown"] ?? 0]) { _, new in new }
        }
        if input["prices"] as? Bool == true { report["prices"] = try all("operation-price") }
        return report
    }
    func usage(_ uri: String) throws -> Object {
        let condition = " FROM entries WHERE kind='audit' AND json_extract(json,'$.uri')=? AND json_extract(json,'$.archivedMeter') IS NULL"
        let summaries = try query("""
            SELECT json_object('operation',json_extract(json,'$.operation'),'status',json_extract(json,'$.status'),'count',count(*))
            """ + condition + " GROUP BY json_extract(json,'$.operation'), json_extract(json,'$.status') ORDER BY 1", [uri])
        let records = try query("SELECT json" + condition + " ORDER BY rowid DESC LIMIT 40", [uri])
        return ["summary":summaries,"audit":records]
    }
}
#endif

final class Vault {
    let service: String
    #if KEYPORT_VAULT_HELPER
    private var interactive = false
    #else
    private let interactive = false
    #endif
    init(service: String) { self.service = service }
    #if KEYPORT_STABLE_VAULT
    private var authorization: VaultAuthorization?
    private var helper: StableVaultClient?
    convenience init(service: String, authorization: VaultAuthorization) {
        self.init(service:service)
        self.authorization = authorization
    }
    private func stableCall(_ action: String,_ account: String,value: Data? = nil) throws -> Object? {
        guard let authorization else { return nil }
        if helper == nil { helper = try StableVaultClient(authorization:authorization) }
        do { return try helper?.call(action,account,value:value) }
        catch {
            if (error as? Failure)?.code == "keychain_component_unavailable" { helper = nil }
            throw error
        }
    }
    #endif
    #if KEYPORT_VAULT_HELPER
    func withUserPresence<T>(_ action: () throws -> T) rethrows -> T {
        interactive = true
        defer { interactive = false; SecKeychainSetUserInteractionAllowed(false) }
        return try action()
    }
    #endif
    func base(_ account: String) -> [String: Any] {
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,kSecAttrAccount as String:account,
         kSecAttrSynchronizable as String:false]
    }
    func add(_ account: String, _ data: Data) throws {
        #if KEYPORT_STABLE_VAULT
        if authorization != nil {
            if account == "phase-one-paid-reservation" {
                do {
                    _ = try readLegacy(account)
                    throw Failure("本阶段的一次提交已占用。请查询原任务，禁止再次生成")
                } catch let error as Failure where error.code == "keychain_item_missing" { }
            }
            _ = try stableCall("add",account,value:data)
            return
        }
        #endif
        var query = base(account)
        var trusted: SecTrustedApplication?
        var acl: SecAccess?
        try require(SecTrustedApplicationCreateFromPath(nil, &trusted) == errSecSuccess, "无法绑定本程序签名")
        guard let trusted else { throw Failure("无法识别可信进程") }
        try require(SecAccessCreate("KeyPort" as CFString,[trusted] as CFArray,&acl) == errSecSuccess, "无法创建钥匙串访问控制")
        query[kSecAttrAccess as String] = acl
        query[kSecValueData as String] = data
        let status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecDuplicateItem && account == "phase-one-paid-reservation" {
            throw Failure("本阶段的一次提交已占用。请查询原任务，禁止再次生成")
        }
        try require(status == errSecSuccess, "钥匙串写入失败（OSStatus " + String(status) + "）")
    }
    func read(_ account: String) throws -> Data {
        #if KEYPORT_STABLE_VAULT
        if authorization != nil {
            do {
                guard let encoded = try stableCall("read",account)?["value"] as? String,
                      let value = Data(base64Encoded:encoded) else {
                    throw Failure("钥匙串组件返回无效数据",code:"keychain_component_invalid")
                }
                return value
            } catch let error as Failure where error.code == "keychain_item_missing" {
                let value = try readLegacy(account)
                _ = try stableCall("add",account,value:value)
                return value
            }
        }
        #endif
        return try readLegacy(account)
    }
    private func readLegacy(_ account: String) throws -> Data {
        SecKeychainSetUserInteractionAllowed(interactive)
        var query = base(account)
        query[kSecReturnData as String] = true
        let context = LAContext()
        context.interactionNotAllowed = !interactive
        query[kSecUseAuthenticationContext as String] = context
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else {
            switch status {
            case errSecInteractionNotAllowed, errSecInteractionRequired, errSecAuthFailed:
                throw Failure("macOS 暂未允许读取此资源保存的凭证。",code:"keychain_access_denied")
            case errSecItemNotFound:
                throw Failure("钥匙串条目缺失，请在 KeyPort 更新凭证或重新设置授权。",code:"keychain_item_missing")
            case errSecUserCanceled:
                throw Failure("已取消钥匙串访问",code:"keychain_access_cancelled")
            default:
                throw Failure("读取钥匙串失败",code:"keychain_read_failed")
            }
        }
        return data
    }
    func remove(_ account: String) {
        #if KEYPORT_STABLE_VAULT
        _ = try? stableCall("remove",account)
        #endif
        SecKeychainSetUserInteractionAllowed(false)
        SecItemDelete(base(account) as CFDictionary)
    }
}
