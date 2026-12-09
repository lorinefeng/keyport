# 项目、计价与预算

持续工作先通过 MCP 或 CLI 列出项目，按任务复用已有文件夹。需要新项目时，创建后立即获得可用 ID。MCP 调用 `keyport_project_use` 选择一次会话项目，CLI 调用传 `--project ID`。当前工作目录只有一个匹配项目时，CLI 也能自动归类。项目按真实目录识别，支持同卷重命名和子目录回溯。一次性任务可显式设为 `unassigned`。

网关在创建回执时解析项目归属。已关联的操作仍走原资源许可和额度。上游任务状态、自动轮询、下载与恢复继承原回执。项目文件夹使用已有 ImageIO 和 AVFoundation 缩略图缓存，使用最近的图片或视频首帧作为封面。点击打开项目图库，滚动可继续加载较早的资产，点图片用系统快速查看打开原文件，也可以在访达定位实际产物。图库关闭后仍可接着浏览原来的调用列表。

右键项目文件夹可删除分类，并从资产页撤销。调用记录与实际文件仍可在原位置查看。已经有产物的未归类调用可在行内「归入项目」，或由 Agent 使用准确的调用回执归类。

## 计价与预算

可在 Manifest 的操作声明 `metering`。例如按生成张数估算美元费用。

```json
{
  "unit": "image",
  "currency": "USD",
  "unitPrice": "0.04",
  "quantityPointer": "/body/n",
  "responseQuantityPointer": "/usage/generated_images"
}
```

支持请求次数、图片、视频秒数、字符数和积分。请求数量字段相对于原调用输入。响应数量字段相对于业务返回的 `data`。字符输入用 Unicode 标量计数，服务商采用其他口径时可改用上游返回的计数。服务商响应缺少数量时沿用已有请求估算，仍缺数量则为未知。清晰的公开单价可以随 Manifest 保存。用户可在「管理价格」覆盖同一资源的操作单价，并选择上游响应实际扣费字段，金额按选定币种归集。

费用使用十进制数计算。已发送的调用在有计量依据时先显示预留，异步提交直到终态才归为估算、上游回报的已确认金额或未知。失败或丢失回执时保留未知状态。同一任务的状态查询和文件重取沿用原结算，定义为独立计费操作的查询有自己的用量。历史汇总保留币种和费用状态，不会因后来修改单价重算。在「费用与预算」选中项目即可设置月度预算，80% 提示接近，100% 提示已达到。预算按本机日历月和同币种的已确认、估算、预留合计，未定价与其他币种单独展示。

Project ID 用于本机分类。后续硬预算需要独立的可信执行主体、不可绕过的资源级入口、并发资金预留和异常结算对账。

## 上游复用范围

核对了 CC Switch 提交 `4dc4bdc636a186b5ff8287674cea2f28a78162ae` 的 MIT 许可源码。解析层继续复用 KeyPort 已有的 Swift Token 归一化。按 CC Switch 同口径拆开一般输入、读取缓存、写入缓存和输出，分别用 Decimal 计价。同步同一个 models.dev 数据源，将公开价和自定义操作价分库存放，仅为完全匹配的直连官方资源和模型提供零售价估算。保留当前原生 SQLite 查询、日界线与用量过滤，历史压缩在同一事务留存费用字段。沿用 CC Switch 各模块的职责分工和验证场景，无新增 Tauri、Rust 或 JavaScript 执行依赖。

- [解析器](https://github.com/farion1231/cc-switch/blob/4dc4bdc636a186b5ff8287674cea2f28a78162ae/src-tauri/src/proxy/usage/parser.rs)
- [十进制计价](https://github.com/farion1231/cc-switch/blob/4dc4bdc636a186b5ff8287674cea2f28a78162ae/src-tauri/src/proxy/usage/calculator.rs)
- [价格同步](https://github.com/farion1231/cc-switch/blob/4dc4bdc636a186b5ff8287674cea2f28a78162ae/src-tauri/src/services/model_pricing.rs)
- [日汇总](https://github.com/farion1231/cc-switch/blob/4dc4bdc636a186b5ff8287674cea2f28a78162ae/src-tauri/src/database/dao/usage_rollup.rs)
- [统计](https://github.com/farion1231/cc-switch/blob/4dc4bdc636a186b5ff8287674cea2f28a78162ae/src-tauri/src/services/usage_stats.rs)

## 复验

- `bash poc/scripts/verify.sh` 验证现有 API 调用、授权、安装集成和用量回归。
- `python3 poc/tests/project_ui_trial.py` 验证即时建项目、原回执补归、删除撤销、图库和月度预警。试验使用独立网关和回环上游。加 `--dark` 复验深色界面，加 `--dock` 验证后台应用为三类审批向 AppKit 发出并取消 Dock 提醒，加 `--sync-prices` 可同时验证在线价格目录。
- `python3 poc/scripts/agent_resource_trial.py --dmg PATH --client codex --mcp-codex --evidence PATH.json` 从候选 DMG 复验真实 Codex 的项目解析、会话归属和调用，并检查异步任务重启、下载及结算。
