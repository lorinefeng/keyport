# Resource Builder 与 Resource Manifest v1

把官方 API 文档和任务交给已同步 KeyPort Skill 的 Agent。Agent 提交资源申请后，KeyPort 会显示目标地址和操作。凭证填在 KeyPort 弹窗里，点一次「连接并授权」即可继续。应用保存的是资源配置、授权和本机钥匙串引用。Agent 得到资源 URI 和可调用操作。

在「新建资源 → 让 Agent 接入」可以生成完整提示词。填文档链接或服务商名称，用途可选。将提示词粘贴给能访问该 Mac 的 Agent，由它把官方文档或示例转换为 Manifest。提示词同时包含 MCP 与当前应用的 CLI 入口。

## 从规范到调用

```sh
keyport resource spec
keyport resource capabilities
keyport resource validate manifest.json
request_id=$(uuidgen)
keyport resource submit manifest.json --request-id "$request_id"
keyport resource status TICKET
keyport describe keyport://api/api-example-com
keyport invoke keyport://api/api-example-com readTask '{"path":{"id":"job-42"}}'
```

CLI 可以用 `-` 从标准输入读取 Manifest。MCP 工具使用 `keyport_resource_` 加命令名。两个入口读取同一份网关规范和能力报告，校验失败时返回 `valid: false` 和诊断。诊断包括错误码、字段路径和修正说明。MCP 提交字段为 `manifest` 和 UUID 格式的 `requestID`，状态和取消使用 `ticket`。

用原请求 ID 和同一 Manifest 重试即可恢复回执。两次相同定义的待批草案会合并。票据可查询和取消待批草案，资源 URI 在 `ready` 时发出。待批期限为 15 分钟，结束状态保留 24 小时。KeyPort 关闭前台后，已注册的后台网关仍会接收申请。弹窗一次显示一份申请。

## 在原资源上补充能力

先用 `describe URI` 取得 `manifest` 和 `manifestRevision`，按官方文档补充原 Manifest，再校验和提交。CLI 写法如下。MCP 使用 `keyport_resource_revise`，传入 `uri`、`manifest`、`revision` 和 `requestID`。

```sh
keyport resource revise "$uri" manifest.json --revision "$manifest_revision" --request-id "$(uuidgen)"
keyport invoke "$uri" generateImage --input input.json
```

- 在原授权下修改参数或操作会立即返回原 URI 和 `ready`。批准所有操作的资源允许在同一 Base URL 下补充接口或调整路径和方法。用户明确限定为部分接口时，原方法、路径和操作授权范围继续生效。授权撤销或到期时，修订会被拒绝。
- Base URL、鉴权、服务信息和原操作名称须保留。对于 Manifest 在顶层 `body`、`query` 或 `path` 中用 `model` 枚举明确声明的模型，修订必须保留相应限制。原 Key、授权期限和用量继续有效。
- 若另一会话先更新了资源，重新读取当前 Manifest，合并后以新请求 ID 重试。修订与授权同时落库，重试沿用相同请求 ID。
- 图片等较大的 JSON 输入可以从文件或标准输入传给 CLI。JSON 请求体字符串默认最多 16,384 字符，单字段可显式声明至 524,288 字符。CLI、MCP 整条调用消息上限为 1 MiB。超过 32 KiB 的输入须事先获准调用。

## 最小示例

```json
{
  "version": 1,
  "name": "任务 API",
  "docsURL": "https://docs.example.com/tasks",
  "baseURL": "https://api.example.com/v1",
  "authentication": { "type": "bearer" },
  "operations": [{
    "name": "readTask",
    "method": "GET",
    "path": "/tasks/{id}",
    "requestEncoding": "none",
    "responseFormat": "json",
    "inputSchema": {
      "type": "object",
      "properties": {
        "path": {
          "type": "object",
          "properties": { "id": { "type": "string" } },
          "required": ["id"],
          "additionalProperties": false
        }
      },
      "required": ["path"],
      "additionalProperties": false
    }
  }]
}
```

| 能力 | v1 规则 |
|---|---|
| 端点 | 一个固定的 HTTP 或 HTTPS Base URL。操作路径拼到 Base URL 的路径前缀下。动态路径参数独占一段，限 ASCII URL 非保留字符，排除空段、点与双点。自部署使用已有端点规则。 |
| 鉴权 | `none`、`bearer` 或 `apiKeyHeader`。最后一项声明 `name`，支持 `api-key`、`apikey` 和专用 `X-…Key/Token` 请求头。 |
| 请求 | GET、HEAD、POST、PUT、PATCH、DELETE。编码为 `none`、`json` 或 `form`。查询和表单数组使用重复键。JSON 保留对象、数组和标量。 |
| 输入 | 顶层为对象，属性限 `path`、`query`、`body`。所有对象明确关闭额外属性。支持必填、可选、标量枚举、数值和长度限制。每份定义最多 12 个操作、24 KiB，Schema 最多 10 层。 |
| 响应 | `json` 支持 JSON，`text` 支持 UTF-8 的 `text/plain`，`empty` 要求无响应体，`file` 将已声明的媒体响应保存为本机文件。结果保留 `data` 字段。 |
| 后续扩展 | OAuth、签名鉴权、文件上传、通用流式响应、运行时跳转和远程 Schema 引用。Agent 可根据诊断识别不支持的定义。 |

## 异步任务与媒体

提交操作可声明 `"task": {"kind":"submit","idPointer":"/job/id","statusOperation":"readJob"}`。KeyPort 从 JSON 提取上游任务编号，将查询绑定到原资源和查询定义。查询操作使用 GET，可声明 `"task": {"kind":"status","idInput":"/path/id","statePointer":"/job/status","states":{"pending":"submitted","working":"running","done":"succeeded","error":"failed"},"progressPointer":"/job/percent"}`。查询输入只要求任务编号，它可以放在 `path` 或 `query`。百分比是可选字段，只有上游返回 0 至 100 的数值时才显示。

已有持续查询权限时，网关每 15 秒查询原任务，持续最多 24 小时。查询使用资源的现有调用额度，失败会延长间隔，重启后从存档接续。撤销授权、替换端点或改变查询定义会停止出站查询。Agent 可通过 `call-status` 和 `keyport_call_status` 查看上游任务、进度及文件。对支持幂等的上游，写操作可声明 `idempotencyHeader` 为 `Idempotency-Key` 或 `X-Idempotency-Key`。用原 UUID 调用会返回已经保存的回执。结果待确认时，网关不会自动重发写请求。

直接接收文件时用 `responseFormat: "file"` 与 `mediaType`。JSON 返回的媒体地址使用 `assetLinks`，例如 `{"pointer":"/output/*/url","mediaType":"video/mp4","hosts":["cdn.example.com"]}`。也可以用 `same-origin` 指定 Base URL 下的文件。网关会先确认域名或同源路径，再单独下载。下载请求省略上游凭证，回执保留本机路径、大小和 SHA-256，签名查询参数不进入回执。每次最多提取 8 个地址，每个文件最高 512 MiB。异步状态操作只有在上游报告成功后才读取媒体地址。格式不符或检测到凭证回显时，网关清除未完成文件并返回状态。

例如 OpenAI 兼容的 `POST /audio/speech` 若返回 MP3，将原操作的 `responseFormat` 改为 `file`，并声明 `mediaType: "audio/mpeg"`。`data` 包含本机 `file`、`bytes`、`sha256` 和 `contentType`。`application/octet-stream` 也可落盘，网关会检查内容是否符合声明的格式。需要限制单个文件时给操作设置 `maxResponseBytes`。超过限制返回 `asset_too_large`，提示上限和上游声明的大小，或已收到的字节数。在旧资源上通过 `resource revise` 更新响应格式，可以沿用现有 URI 和钥匙串凭证。 [Issue #1](https://github.com/lorinefeng/keyport/issues/1)

## 授权与兼容

弹窗的目标地址、方法和选择项是授权范围。当前 macOS 登录账户下的本机程序可调用已批准的操作，沿用网关的默认每日调用限制，可从资源编辑页收紧范围或撤销。通用 Manifest 无法推算供应商扣费。服务商凭证的真实性在真实调用时由上游确认。如果收到鉴权错误，可在现有资源编辑栏更换凭证，授权留在原资源上。Base URL 或鉴权变化需要单独接入。

网关校验后才拼接参数，使用现有 libcurl 出站地址约束，关闭重定向和代理，凭证在临出站时注入。响应中的凭证回显会阻止返回，审计只保存摘要。草案及票据没有凭证。旧版网关在回滚时只看到已退役的 URI 占位，原有资源和 OpenAPI 导入继续可用。

## 复验

```sh
bash poc/scripts/verify.sh
python3 poc/scripts/agent_resource_trial.py --probe-only --evidence .build/gateway-probe.json
python3 poc/scripts/provisioning_trial.py --evidence .build/provisioning-smoke.json
python3 poc/scripts/provisioning_trial.py --client claude --evidence .build/provisioning-claude.json
python3 poc/scripts/provisioning_trial.py --client codex --evidence .build/provisioning-codex.json
python3 poc/scripts/provisioning_trial.py --client ark --evidence .build/provisioning-ark.json
```

前两项使用回环上游，覆盖增补 `background`、载入约 112 KiB 的参考图字符串、复用钥匙串凭证和无感新增接口。最后两项使用火山方舟的多模态向量化接口，通过通用 Manifest 发送一次嵌套文本参数。选用 `doubao-embedding-vision-251215` 的文本输入，回执核对向量维数和文件内容。`codex` 从文档开始测试。`ark` 用固定测试定义验证原生授权与调用。两种方式都只在原生 KeyPort 弹窗输入真实凭证。候选试验使用独立的 XPC、钥匙串服务和资源目录，结束后清理隔离进程和条目。 [火山方舟接口说明](https://docs.volcengine.com/docs/ark/multimodal-vectorization-api?lang=zh) · [官方价格](https://docs.volcengine.com/docs/ark/model-pricing?lang=zh)
