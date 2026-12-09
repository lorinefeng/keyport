# 资源协议

## 寻址和操作

资源链接 `keyport://api/<slug>` 以本机为作用域。显示名称改动保留 slug，退役后同一 slug 停用。桌面链接打开匹配资源，Agent 通过 Skill、CLI 或 MCP 解析。

| CLI | MCP | 作用 |
|---|---|---|
| `list` | `keyport_list` | 发现本机可见资源 |
| `describe URI` | `keyport_describe` | 查询端点、协议、文档、计价和操作合同 |
| `invoke URI OP JSON` | `keyport_invoke` | 按定义调用操作 |
| `result TICKET` | `keyport_result` | 读取待批请求或固定程序结果 |
| `calls [URI]` | `keyport_calls` | 按资源查看正在调用和近期回执 |
| `call-status ID` | `keyport_call_status` | 查看原调用、上游任务进度和本机产物 |
| `call-refresh ID` | `keyport_call_refresh` | 重新查询已知的原任务，可恢复未保存的媒体 |
| `doctor [URI]` | `keyport_doctor` | 免费调用本机示例并返回回执。传入资源 URI 时检查钥匙串与配置。 |
| `stream URI JSON` | 调用 `keyport_invoke` 的 `chatStream` 操作 | 通过 CLI JSON Lines 或 MCP 进度取得文本和最终结果 |

`describe` 返回 `contractVersion`、URI、可用操作及每项的 `inputSchema` 和 `outputSchema`。旧版客户端仍可读取 `input` 和 `cost`。普通调用成功返回上游投影后的 JSON，并附加 `receiptID`。需批准时返回 `{"state":"awaiting_approval","ticket":"…"}`，同一 ticket 可查询结果。失败返回中文 `error`、机器可读 `code` 和故障环节 `stage`。调用方可通过 `--request-id UUID` 或 MCP 的 `requestID` 为调用指定稳定标识。保留原标识查询结果时不会新发请求。

桌面可以修改直接授权的操作、有效期和每日总次数。已授权但超出每日额度时返回 `quota_exceeded`。操作超出范围或授权到期后，按该操作的当次审批规则处理。授权变更时等待出站的调用会收到 `authorization_changed`，撤销时收到 `authorization_revoked`。已经出站的调用保留其原有结果。

连接失败仍使用 `gateway_unavailable`。CLI 和 MCP 附带 `registration`，值为 `not_registered`、`approval_required`、`registered`、`not_discovered`、`component_missing` 或 `unknown`。其中 `registered` 表示系统已登记后台服务，连接是否成功由本次 XPC 请求判定。`not_discovered` 表示组件已随应用打包，系统当前没有识别该服务。桌面使用同样的注册状态选择恢复入口。

直接授权默认不限次数。用户可在桌面为单个资源设置每日总次数（该资源所有操作合计，`chat` 与 `chatStream` 共用同一计数），不填则不限；已授权但超出这个数值时返回 `quota_exceeded`。单次付费视频保留独立阶段上限。上游由服务商计费，普通请求次数与 Token 限制提供本机使用边界。撤销时，同一资源的排队请求返回 `authorization_revoked`，且不会占用额度。重新发起的调用按当前权限进入审批。已开始出站的请求可能已到达上游。

[Node 调用示例](../poc/examples/query-model.mjs)通过资源 URI 查询模型文本。程序可用 `KEYPORT_CLI` 指定应用内 CLI 路径。业务程序从普通终端运行时，经当地网关访问已授权资源。

## 自定义服务

最简自定义入口只填 URL 和 Token，默认按 Bearer 鉴权并提供固定 GET。高级设置可声明多个固定操作。下例在基础 URL 之后追加已登记路径。GET 参数写入查询串，POST 参数形成 JSON 对象。所有声明字段在调用时必须提供。

```json
[
  {"name":"readStatus","method":"GET","path":"/status"},
  {"name":"updateCount","method":"POST","path":"/count","fields":{"id":"string","count":"integer","enabled":"boolean"}}
]
```

支持 `string`、`integer`、`boolean` 参数。Agent 只能调用登记操作。测试连接使用首个无参数的 GET。

## 凭证复用和轮换

从资源菜单选择「复用凭证添加资源」。系统比较服务、出站 origin、注入位置、字段名和前缀，验证相同后复用钥匙串条目。新资源独立授权。轮换某个资源的凭证只改变它的绑定，仍引用先前凭证的其他资源保留原凭证，最后一个引用退役后清理旧条目。

## 流式输出

自部署模型的 `chatStream` 使用上游 SSE。CLI 每个文本分块输出一行 `{"event":"text","text":"…"}`，完成时输出 `event=result`。MCP 在调用带 `_meta.progressToken` 时发送 `notifications/progress`，最终回复仍含完整文本。网关只投影文本分块，检测跨分块的已知凭证并停止该响应。
