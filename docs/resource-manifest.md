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
| 响应 | `json` 读取 JSON，`text` 读取 UTF-8 的 `text/plain`，`empty` 要求无响应体。统一返回 `{"data": ...}`。两个独立操作可以分别提交和查询异步任务。 |
| 后续扩展 | OAuth、签名鉴权、上传下载、流式响应、运行时跳转和远程 Schema 引用。Agent 可根据诊断识别不支持的定义。 |

## 授权与兼容

弹窗的目标地址、方法和选择项是授权范围。当前 macOS 登录账户下的本机程序可调用已批准的操作，沿用网关的默认每日调用限制，可从资源编辑页收紧范围或撤销。通用 Manifest 无法推算供应商扣费。服务商凭证的真实性在真实调用时由上游确认。如果收到鉴权错误，可在现有资源编辑栏更换凭证，授权留在原资源上。更换地址、鉴权类型或操作定义需要新的 Manifest 和桌面批准。

网关校验后才拼接参数，使用现有 libcurl 出站地址约束，关闭重定向和代理，凭证在临出站时注入。响应中的凭证回显会阻止返回，审计只保存摘要。草案及票据没有凭证。旧版网关在回滚时只看到已退役的 URI 占位，原有资源和 OpenAPI 导入继续可用。

## 复验

```sh
bash poc/scripts/verify.sh
python3 poc/scripts/provisioning_trial.py --evidence .build/provisioning-smoke.json
python3 poc/scripts/provisioning_trial.py --client claude --evidence .build/provisioning-claude.json
python3 poc/scripts/provisioning_trial.py --client codex --evidence .build/provisioning-codex.json
python3 poc/scripts/provisioning_trial.py --client ark --evidence .build/provisioning-ark.json
```

前两项使用回环上游。最后两项使用火山方舟的多模态向量化接口，通过通用 Manifest 发送一次嵌套文本参数。选用 `doubao-embedding-vision-251215` 的文本输入，回执核对向量维数和文件内容。`codex` 从文档开始测试；`ark` 用固定测试定义独立验证原生授权与真实调用。两种方式都只在原生 KeyPort 弹窗输入真实凭证。候选试验使用独立的 XPC、钥匙串服务和资源目录，结束后清理隔离进程和条目。 [火山方舟接口说明](https://docs.volcengine.com/docs/ark/multimodal-vectorization-api?lang=zh) · [官方价格](https://docs.volcengine.com/docs/ark/model-pricing?lang=zh)
