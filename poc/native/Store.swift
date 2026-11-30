import Foundation
import Security
import LocalAuthentication

final class Store {
    private var db: OpaquePointer?
    init(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try require(sqlite3_open(directory.appendingPathComponent("catalog.sqlite").path, &db) == SQLITE_OK, "无法打开本地数据库")
        try require(sqlite3_exec(db, "PRAGMA synchronous=FULL; CREATE TABLE IF NOT EXISTS entries(kind TEXT,id TEXT,json BLOB NOT NULL,PRIMARY KEY(kind,id))", nil,nil,nil) == SQLITE_OK, "数据库初始化失败")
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
    func usage(_ uri: String) throws -> Object {
        let condition = " FROM entries WHERE kind='audit' AND json_extract(json,'$.uri')=?"
        let summaries = try query("""
            SELECT json_object('operation',json_extract(json,'$.operation'),'status',json_extract(json,'$.status'),'count',count(*))
            """ + condition + " GROUP BY json_extract(json,'$.operation'), json_extract(json,'$.status') ORDER BY 1", [uri])
        let records = try query("SELECT json" + condition + " ORDER BY rowid DESC LIMIT 40", [uri])
        return ["summary":summaries,"audit":records]
    }
}

final class Vault {
    let service: String
    private var interactive = false
    init(service: String) { self.service = service }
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
    func remove(_ account: String) { SecItemDelete(base(account) as CFDictionary) }
}
