import Foundation

/// 核对词条查询和语言切换本身：带参数的文案、状态里保存的中文原文、切换后立即生效。
/// 和 poc/tests/localization.py 一起在 poc/scripts/test.sh 里运行。
@main struct LocalizationLookup {
    static var failures = 0

    static func check(_ label: String,_ actual: String,_ expected: String) {
        if actual == expected {
            print("  ok   \(label) -> \(actual)")
        } else {
            failures += 1
            print("  FAIL \(label): 实际「\(actual)」 期望「\(expected)」")
        }
    }

    @MainActor static func main() {
        KeyPortStrings.set(.english)
        check("直接键",L("资源"),"Resource")
        check("带参数 %d",L("可导入 %d 项操作",3),"Import 3 actions")
        check("带参数 %@",L("每日上限 %@ 次","1,000"),"Daily limit 1,000 times")
        check("带参数 %@ 版本",L("更新至 %@","0.5.3"),"Update to 0.5.3")
        check("状态·数字",L("已导入 3 条资源"),"Imported 3 resources")
        check("状态·版本号",L("可更新至 0.5.3"),"Update to 0.5.3")
        check("状态·HTTP",L("地址可达（HTTP 404）"),"Address reachable (HTTP 404)")
        check("状态·字母变量",L("已通过 MCP 本机试用 · 回执 a1b2c3d4"),"Local trial completed via MCP · Receipt a1b2c3d4")
        check("状态·模型数",L("连接成功，查询到 12 个模型"),"Connected successfully, found 12 models")
        check("状态·直接命中",L("7 天"),"7 days")
        check("状态·不翻译的报错",L("操作失败"),"操作失败")
        check("状态·不在表里的报错",L("上游拒绝凭证（HTTP 401）"),"上游拒绝凭证（HTTP 401）")
        check("英文引号词条",L("复用「%@」的 API Key","火山引擎"),"Reuse the API Key from \"火山引擎\"")

        // 编辑页「接口结构」里的计费说明和输入说明由网关写死，按运行时内容查表。
        check("计费·带数字",L("由已配置服务处理，输出上限 512 Token"),"Handled by configured service, output limit 512 Token")
        check("计费·固定",L("按服务商计费"),"Provider-Based Billing")
        check("计费·自定义操作",L("按上游计价"),"Use upstream pricing")
        check("输入说明",L("用户消息，最长 8000 字节"),"User message, up to 8000 bytes")
        check("输入说明·类型范围",L("string, 1…500"),"string, 1…500")

        // 英文在数量为 1 时用单数形式，句式与复数一致；繁體中文不分单复数。
        check("单数·参数",L("%d 项操作",1),"1 action")
        check("单数·参数·复数不变",L("%d 项操作",3),"3 actions")
        check("单数·参数·%@",L("已排除 %d 个模型",1),"1 model excluded")
        check("单数·状态",L("已归档 1 条记录"),"Archived 1 record")
        check("单数·状态·复数不变",L("已归档 5 条记录"),"Archived 5 records")
        check("单数·零",L("%d 项操作",0),"0 actions")
        check("计数后缀",L("个模型"),"Model")
        check("单数·表里没有单数形式",L("%d–%d 字符",1,1),"1–1 characters")

        KeyPortStrings.set(.traditional)
        check("繁體·直接键",L("设置"),"設定")
        check("繁體·单数",L("%d 项操作",1),"1 項操作")
        check("繁體·状态·单数",L("已归档 1 条记录"),"已封存 1 筆記錄")
        check("繁體·状态",L("已恢复 3 条记录"),"已恢復 3 筆記錄")
        check("繁體·HTTP",L("地址可达，凭证未确认（HTTP 403）"),"位址可連線，憑證未確認（HTTP 403）")

        let locale = KeyPortLocale.shared
        KeyPortStrings.set(.simplified)
        locale.select(.simplified)
        check("切换前",L("资源"),"资源")
        locale.select(.english)
        check("切换后·立即生效",L("资源"),"Resource")
        check("切换后·状态",L("已归档 5 条记录"),"Archived 5 records")
        check("切换后·不翻译的报错",L("保存失败"),"保存失败")
        locale.select(.traditional)
        check("再切繁體",L("资源"),"資源")
        locale.select(.simplified)
        check("切回简体",L("资源"),"资源")

        UserDefaults.standard.removeObject(forKey:KeyPortStrings.defaultsKey)
        print(failures == 0 ? "多语言查询：全部通过" : "多语言查询：\(failures) 项失败")
        exit(failures == 0 ? 0 : 1)
    }
}
