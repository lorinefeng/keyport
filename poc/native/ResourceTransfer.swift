import Foundation
import CoreFoundation

private let resourceArchiveKind = "keyport-resource-archive"
private let archiveRevision = 1
private let slugPattern = #"[a-z][a-z0-9-]{0,47}"#

extension Engine {
    func exportResourceArchive(_ input: Object) throws -> Object {
        let selection = input["uris"] as? [String]
        let records = try (db.all("resource") + db.all(manifestResourceKind))
            .filter { $0["retired"] as? Bool != true && $0["uri"] as? String != demoURI }
        let rows = try records.filter { selection?.contains($0["uri"] as? String ?? "") ?? true }
            .map(archiveResource)
            .sorted { ($0["slug"] as? String ?? "") < ($1["slug"] as? String ?? "") }
        let archive: Object = ["format":resourceArchiveKind,"version":archiveRevision,"resources":rows]
        try require(try bytes(archive).count <= resourceArchiveLimit,"资源配置文件超过体积上限，请分批导出")
        return ["archive":archive,"count":rows.count]
    }

    private func archiveResource(_ resource: Object) throws -> Object {
        let uri = try field(resource,"uri"), provider = try field(resource,"provider")
        let slug = String(uri.dropFirst("keyport://api/".count))
        var row: Object = ["slug":slug,"provider":provider]
        row["displayName"] = try db.get("presentation",uri)?["displayName"]
        if let manifest = resource["manifest"] as? Object {
            row["manifest"] = try ResourceManifest(manifest).value
        } else {
            let base = try field(resource,"origin") + (resource["path"] as? String ?? "")
            _ = try CustomEndpoint(base)
            row["baseURL"] = base
            row["endpoint"] = resource["endpoint"]
            if usesCustomURL(provider) {
                var custom: Object = ["authLocation":resource["authKind"] ?? "header",
                                      "header":resource["header"] ?? "Authorization",
                                      "bearer":resource["prefix"] as? String == "Bearer ",
                                      "docs":resource["docs"] ?? ""]
                if resource["discoverModels"] as? Bool == true { custom["discoverModels"] = true }
                if let ops = resource["customOperations"] as? [Object] {
                    let path = resource["path"] as? String ?? ""
                    let prefix = path == "/" ? "" : path
                    custom["operations"] = try ops.map { operation -> Object in
                        let target = try field(operation,"path")
                        try require(prefix.isEmpty || target == prefix || target.hasPrefix(prefix + "/"),"操作路径与资源不匹配")
                        return ["name":try field(operation,"name"),"method":try field(operation,"method"),
                                "path":String(target.dropFirst(prefix.count)),"fields":operation["input"] ?? [:]]
                    }
                }
                row["custom"] = custom
            }
        }
        if let policy = try? accessPolicy(resource) {
            let approved = (policy["allowedOperations"] ?? policy["operations"]) as? [Object] ?? []
            let nameList = approved.compactMap { $0["name"] as? String }.filter { $0 != "createVideo" }
            if !nameList.isEmpty {
                var settings: Object = ["operations":nameList]
                settings["dailyLimit"] = policy["dailyLimit"]
                settings["tokenLimit"] = policy["tokenLimit"]
                settings["expiresAt"] = policy["expiresAt"]
                row["access"] = settings
            }
        } else {
            row["access"] = try db.get("imported-access",uri)
        }
        return row
    }

    func importResourceArchive(_ input: Object,commit: Bool) throws -> Object {
        guard let archive = input["archive"] as? Object,
              Set(archive.keys) == ["format","version","resources"],
              archive["format"] as? String == resourceArchiveKind,
              archiveInteger(archive["version"]) == archiveRevision,
              let rows = archive["resources"] as? [Object], rows.count <= 2048,
              try bytes(archive).count <= resourceArchiveLimit else {
            throw Failure("无法识别此 KeyPort 配置文件",code:"invalid_resource_archive")
        }
        var seen = Set<String>()
        var accepted = [(resource:Object,name:String,access:Object?)]()
        var outcomes = [Object]()
        for (index,row) in rows.enumerated() {
            do {
                let item = try parseArchiveResource(row)
                let uri = try field(item.resource,"uri")
                guard seen.insert(uri).inserted else { throw Failure("配置中有重复的资源标识") }
                if try uri == demoURI || db.get("resource",uri) != nil {
                    outcomes.append(["uri":uri,"status":"existing","name":item.name])
                } else {
                    accepted.append(item)
                    outcomes.append(["uri":uri,"status":commit ? "imported" : "ready","name":item.name,
                                     "requiresKey":requiresStoredCredential(item.resource)])
                }
            } catch {
                outcomes.append(["index":index + 1,"status":"invalid","reason":failure(error)["error"] ?? "无法导入资源"])
            }
        }
        if commit {
            try db.transaction {
                for item in accepted {
                    let uri = try field(item.resource,"uri")
                    if item.resource["provider"] as? String == manifestProvider {
                        try db.put("resource",uri,["uri":uri,"retired":true],insertOnly:true)
                        try db.put(manifestResourceKind,uri,item.resource,insertOnly:true)
                    } else {
                        try db.put("resource",uri,item.resource,insertOnly:true)
                    }
                    if !item.name.isEmpty { try db.put("presentation",uri,["displayName":item.name],insertOnly:true) }
                    if let access = item.access { try db.put("imported-access",uri,access,insertOnly:true) }
                }
            }
        }
        return ["importable":accepted.count,"items":outcomes]
    }

    private func parseArchiveResource(_ row: Object) throws -> (resource:Object,name:String,access:Object?) {
        try require(Set(row.keys).isSubset(of:["slug","provider","displayName","baseURL","endpoint","custom","manifest","access"]),
                    "配置含有未知字段")
        let slug = try field(row,"slug"), provider = try field(row,"provider")
        let name = row["displayName"] as? String ?? ""
        try require(matches(slug,slugPattern) && name.utf8.count <= 120 &&
                    !name.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains),"资源标识或名称无效")
        var resource: Object
        if provider == manifestProvider {
            guard let definition = row["manifest"] as? Object else { throw Failure("缺少 Manifest") }
            resource = try ResourceManifest(definition).resourceFields
        } else if usesCustomURL(provider) {
            guard var custom = row["custom"] as? Object,
                  Set(custom.keys).isSubset(of:["authLocation","header","bearer","docs","discoverModels","operations"]) else {
                throw Failure("自定义连接格式无效")
            }
            custom["origin"] = try field(row,"baseURL")
            custom["provider"] = provider
            resource = try validateCustom(custom)
        } else {
            let endpoint = try CustomEndpoint(field(row,"baseURL"))
            if provider == "vidu" {
                try require(["https://api.vidu.com","https://api.vidu.cn"].contains(endpoint.origin) &&
                            ["/","/ent/v2/text2video"].contains(endpoint.path),"旧版 Vidu 端点无效")
                resource = ["provider":provider,"version":1,"origin":endpoint.origin,"path":"/ent/v2/text2video",
                            "operation":"createVideo","header":"Authorization","prefix":"Token "]
            } else if provider == "quickchart" {
                try require(endpoint.origin == "https://quickchart.io" && ["/","/qr"].contains(endpoint.path),"旧版 QuickChart 端点无效")
                resource = ["provider":provider,"version":1,"origin":endpoint.origin,"path":"/qr","operation":"renderQR"]
            } else {
                resource = try loadTemplate(provider,endpoint:row["endpoint"] as? String)
                if endpoint.origin != resource["origin"] as? String || endpoint.path != resource["path"] as? String {
                    try require(ModelWire.forResource(resource) != nil && endpoint.origin.hasPrefix("https://"),
                                "配置中的地址已与预设不符，请在新建设备上重新核对")
                    resource["origin"] = endpoint.origin
                    resource["path"] = endpoint.path
                }
            }
        }
        resource["uri"] = "keyport://api/" + slug
        let access = try importAccessSettings(row["access"],resource:resource)
        return (resource,name,access)
    }

    private func importAccessSettings(_ raw: Any?,resource: Object) throws -> Object? {
        guard let raw else { return nil }
        guard let options = raw as? Object, Set(options.keys).isSubset(of:["operations","dailyLimit","tokenLimit","expiresAt"]),
              let names = options["operations"] as? [String], !names.isEmpty, Set(names).count == names.count else {
            throw Failure("授权设置格式无效")
        }
        let operations = (descriptor(resource)["operations"] as? [Object] ?? [])
            .compactMap { $0["name"] as? String }.filter { $0 != "createVideo" }
        try require(Set(names).isSubset(of:operations),"授权包含未定义的操作")
        var suggestions: Object = ["operations":names]
        for (field, maximum) in [("dailyLimit",dailyLimitCeiling),("tokenLimit",1_000_000_000),("expiresAt",Int.max)] {
            if let raw = options[field] {
                guard let number = archiveInteger(raw), (1...maximum).contains(number) else { throw Failure("授权数值无效") }
                suggestions[field] = number
            }
        }
        return suggestions
    }
}

private func archiveInteger(_ raw: Any?) -> Int? {
    guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
    return raw as? Int
}
