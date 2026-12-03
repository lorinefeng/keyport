import Foundation
import Security
import LocalAuthentication

#if !KEYPORT_VAULT_HELPER
final class Store {
    private var db: OpaquePointer?
    init(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try require(sqlite3_open(directory.appendingPathComponent("catalog.sqlite").path, &db) == SQLITE_OK, "无法打开本地数据库")
        try require(sqlite3_exec(db, "PRAGMA synchronous=FULL; CREATE TABLE IF NOT EXISTS entries(kind TEXT,id TEXT,json BLOB NOT NULL,PRIMARY KEY(kind,id))", nil,nil,nil) == SQLITE_OK, "数据库初始化失败")
        try require(sqlite3_exec(db, """
            CREATE INDEX IF NOT EXISTS audit_at ON entries(json_extract(json,'$.at')) WHERE kind='audit';
            CREATE INDEX IF NOT EXISTS audit_uri_at ON entries(json_extract(json,'$.uri'),json_extract(json,'$.at')) WHERE kind='audit';
            CREATE INDEX IF NOT EXISTS call_next_poll ON entries(json_extract(json,'$.pollAt')) WHERE kind='call-receipt';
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
            _ = try query("DELETE FROM entries WHERE " + selection,args)
            _ = try query("""
                UPDATE entries SET json=json_object('receiptID',json_extract(json,'$.receiptID'),
                    'uri',json_extract(json,'$.uri'),'state',json_extract(json,'$.state'),
                    'fingerprint',json_extract(json,'$.fingerprint'),'detailsExpired',json('true'))
                WHERE kind='call-receipt' AND json_extract(json,'$.updatedAt') < CAST(? AS INTEGER)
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

    func usageDashboard(_ request: Object) throws -> Object {
        var conditions = ["kind='audit'","json_extract(json,'$.archivedMeter') IS NULL"]
        var values = [String]()
        if try demoHidden() {
            conditions.append("json_extract(json,'$.uri')<>?")
            values.append(demoURI)
        }
        if request["withoutModel"] as? Bool == true { conditions.append("json_extract(json,'$.model') IS NULL") }
        for (name,key,operatorSQL) in [("uri","uri","="),("model","model","="),("operation","operation","=")] {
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
    private var interactive = false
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
        do { return try helper?.call(action,account,value:value,interactive:interactive) }
        catch {
            if (error as? Failure)?.code == "keychain_component_unavailable" { helper = nil }
            throw error
        }
    }
    #endif
    func withUserPresence<T>(_ action: () throws -> T) rethrows -> T {
        interactive = true
        defer { interactive = false; SecKeychainSetUserInteractionAllowed(false) }
        return try action()
    }
    func restoreAccess(_ verify: () throws -> Void) throws {
        do {
            try verify()
            return
        } catch let error as Failure where error.code == "keychain_access_denied" {
            try withUserPresence(verify)
        }
        do {
            try verify()
        } catch let error as Failure where error.code == "keychain_access_denied" {
            throw Failure("网关仍无法后台读取。若 macOS 提供「始终允许」，请重新恢复并选择该项。",
                          code:"keychain_access_denied")
        }
    }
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
                throw Failure("钥匙串当前无法读取，请在 KeyPort 的资源菜单恢复访问。",code:"keychain_access_denied")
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
