# KeyPort 0.1 开源交付方案

本方案已进入 /goal 执行。确认时的代码基线为 KeyPort `8b6ce0d`。实际进度与环境差异见[当前交付状态](release-status.md)。需求以用户在「Agent密钥管理方案」中的最初发言和本项目后续明确修订为准。

## 交付的产品

用户在 macOS 的 KeyPort 选择服务、录入一次凭证、授权、复制形如 `keyport://api/kimi` 的引用。已同步的 Agent 在新会话中收到引用和业务目标，就能找出操作说明、调用资源，并写出调用同一资源的业务程序。关闭窗口后网关继续服务。用户选择导入即授权时，KeyPort 在已批准范围内执行，无需再确认。客户端自身的首次工具授权通过客户端正常界面处理。

产品以 API Resource 为核心。模型、搜索、媒体和 SaaS 使用相同的发现、引用和授权入口，并保留上游原生 API 的参数和语义。点选预设自动匹配区域、协议、Base URL、鉴权和文档。自部署和自定义资源可从 URL 与 Token 开始，资源标识自动生成，高级设置和测试连接按需使用。资源 URI 只负责寻址，密钥由 Keychain 和网关持有。

## 确认方案时的基线

| 模块 | 已有证据 | 0.1 要补齐 |
|---|---|---|
| OneCLI | 有源码报告。当前网关运行仍由 Swift/C 自行实现，未调用 OneCLI 派生代码。 | 把可分离的注入、地址分类和脱敏逻辑接入正式请求路径。 |
| CC Switch | 当前生成器只从一个文件转换 DeepSeek 的一个端点，桌面服务商选项仍写死。 | 导入多个客户端的预设数据，生成真实桌面目录，接入可独立复用的 MCP 配置合并逻辑。 |
| Vercel Skills | 隔离安装与更新通过。两种模式的卸载 API 都曾报告成功却保留共享路径。当前桌面用自写 Python 和两条映射。 | 正式桌面调用上游 SDK，接管归属、回滚与卸载验证。 |
| 真实调用 | 合成凭证、受控自部署模型、外部鉴权读取、双 Agent 的 QuickChart PNG 分别有证据。Codex 成功样本使用过本轮专用许可。用户给出的模型地址仅验证到未带 Token 的 401。 | 从普通桌面导入和同步开始，用同一个有鉴权的服务验证两个客户端、业务程序、关窗和撤销。 |
| Mac 安装与发布 | 本机已安装构建 4。源码构建 5 已测试并离屏渲染，实际 Dock 图标待测。本机无可用代码签名身份，本地仓库无远端。 | 干净安装、稳定升级、单应用身份、Dock 与生命周期验证，以及可公开复建的源码和发布候选包。 |

本轮重新读取了三个固定版本的实际源码，重跑了 14 项现有网关检查、302 测试、两款客户端隔离配置测试和 Vercel SDK 安装卸载。查询到的 OneCLI 和 Vercel Skills 主分支与核对的 commit 一致，CC Switch 当时的主分支为 `ff0a51a3713eb13f9b63f9ad2034858c85d9cf61`。生成器以已审查的提交作为起点，升级通过显式 diff 复核。Rust 派生模块还处于方案阶段。 [源码历史](upstream.md) · [本机证据](validation.md) · [原目标差距清单](gap-audit.md)

## 三个上游集成

为每个上游建立来源锁，记录仓库、完整 commit、源文件 Git blob 或 SHA-256、许可证、派生目标、更新命令与对应测试。应用和 CI 都消费这些产物。上游升级先生成差异，复核 Host、权限、传输和许可证变化后随 KeyPort 发布。

### OneCLI 进入网关生产路径

固定 `90e874c0cf4e059401577f687bee93e9f376bc65`。当前完整 Gateway 构建链接企业 `ee`；`proxy`、`policy-engine` 也直接依赖它。`inject` 整个 crate 链接数据库、Vault 和 SQLx，内部仍有独立于凭证解析的请求变换。 [Gateway 构建清单](https://github.com/onecli/onecli/blob/90e874c0cf4e059401577f687bee93e9f376bc65/apps/gateway/crates/onecli-gateway/Cargo.toml) · [企业许可范围](https://github.com/onecli/onecli/blob/90e874c0cf4e059401577f687bee93e9f376bc65/LICENSE-ENTERPRISE)

| 源码边界 | 0.1 生产用途 | 验证 |
|---|---|---|
| `apps/gateway/crates/inject/src/lib.rs` 的 `apply_injections`、注入指令和匹配辅助逻辑 | 抽取请求头覆盖、固定查询字段注入与编码；入口凭证在 Keychain 中解析，由 KeyPort 策略决定是否生成指令。 | 正式出站路径调用提取模块，原注入用例与 KeyPort canary 均通过。 |
| `apps/gateway/crates/proxy/src/egress.rs` 的地址归一化、分类及测试 | 抽出纯规则，由 KeyPort 绑定登记端点与实际拨号地址。KeyPort 持有显式 HTTP、私网、系统特殊地址、重定向和媒体地址策略。 | 地址分类语料与受控传输覆盖 IPv4/IPv6、端点绑定、解析后地址、重定向、代理环境与媒体下载。 |
| `apps/gateway/crates/summary/src/redact.rs`、`proxy/src/log_redact.rs` | 抽取敏感字段和 URL 参数识别、脱敏及其测试。按操作的响应投影、凭证 canary 和审计字段由 KeyPort 管理。 | 自动扫描 CLI、MCP、错误、调用历史、样例程序和产物中的合成凭证。 |
| `common/src/method_override.rs`、`policy/src/condition_match.rs` | 前者复用可独立审计的标签与用例，后者参考规则测试。KeyPort 独立定义 Resource、Grant 与预算约束，未知条件拒绝。 | 客户端可传参数无法改变已授权方法、主机或操作。 |

默认以小型 Rust 静态库经窄 C ABI 接入 Swift Gateway。正式请求通过集成库后，迁出 Swift/C 中重复的注入、地址和脱敏代码。保留 Swift 的 XPC、Keychain、目录和生命周期编排。抽取时缩小到有效源文件和回归语料，跟踪改动。复用验收要求正式运行路径确实调用上游派生实现，不能只增加第三方文件或测试。 [注入核心](https://github.com/onecli/onecli/blob/90e874c0cf4e059401577f687bee93e9f376bc65/apps/gateway/crates/inject/src/lib.rs) · [地址判断](https://github.com/onecli/onecli/blob/90e874c0cf4e059401577f687bee93e9f376bc65/apps/gateway/crates/proxy/src/egress.rs) · [脱敏](https://github.com/onecli/onecli/blob/90e874c0cf4e059401577f687bee93e9f376bc65/apps/gateway/crates/summary/src/redact.rs)

对照了 v1.44.0 `c1668eb1fa67a06072958a2aa5b9c709f7de0ccd`。其 Gateway 清单标注 Apache-2.0，仍链接带 PostgreSQL 功能的 SQLx，入口在启动时连接 PostgreSQL，定位是 MITM 网关。它证明 v1 和 v2 的许可与依赖判断需分开，也支持首发采用抽取核心的路线。兼容旧 SDK 的透明代理以后以真实需求单独评审。 [v1 Gateway 清单](https://github.com/onecli/onecli/blob/c1668eb1fa67a06072958a2aa5b9c709f7de0ccd/apps/gateway/Cargo.toml) · [v1 入口](https://github.com/onecli/onecli/blob/c1668eb1fa67a06072958a2aa5b9c709f7de0ccd/apps/gateway/src/main.rs)

### CC Switch 进入资源目录和 MCP 配置

固定 `1963028ee162ac467e1b1a641e6be876e9a191ad`。输入是 `src/config/` 下 Claude、Codex、Gemini 和 Claude Desktop 的四份预设。Claude 和 Gemini 一类直接声明候选端点；Codex 文件包含配置生成函数及内嵌 TOML；同一厂商可能出现多种地区和协议。使用 TypeScript AST 与静态规则抽取允许字段，内嵌 TOML 用受控解析器，动态表达式进入审核清单。生成的 Registry 直接驱动桌面选择器。 [Claude 数据](https://github.com/farion1231/cc-switch/blob/1963028ee162ac467e1b1a641e6be876e9a191ad/src/config/claudeProviderPresets.ts) · [Codex 数据](https://github.com/farion1231/cc-switch/blob/1963028ee162ac467e1b1a641e6be876e9a191ad/src/config/codexProviderPresets.ts) · [Gemini 数据](https://github.com/farion1231/cc-switch/blob/1963028ee162ac467e1b1a641e6be876e9a191ad/src/config/geminiProviderPresets.ts) · [Claude Desktop 数据](https://github.com/farion1231/cc-switch/blob/1963028ee162ac467e1b1a641e6be876e9a191ad/src/config/claudeDesktopProviderPresets.ts)

- 首发选择目录至少 8 家语言模型厂商和 4 类非语言 API。模型候选为 OpenAI、Anthropic、Google、DeepSeek、Kimi、阿里云百炼、智谱、MiniMax；非语言优先覆盖图像、视频、搜索/公开数据和 SaaS。各个实际收录的端点按官方文档核对来源、区域、鉴权和协议。官方补全与上游导入分别有归属。公开目录覆盖与真实账户实测按不同状态标注，至少一种有鉴权的非语言服务真实调用通过。
- 生成关系包含厂商、端点、协议、鉴权、文档和来源。筛除推广信息、默认模型与客户端环境字段。现有资源保留绑定的端点版本。CI 检查生成两次结果逐字节相同，端点和鉴权改变要生成差异供审。
- 抽出 `src-tauri/src/mcp/codex.rs` 的 transport 检查、TOML 局部合并和移除逻辑及对应回归测试，用于 MCP 安装预览、差异核对和需要直接编辑文件时的适配。Claude 沿用其 JSON 条目读写和归属测试。客户端原生命令可用时优先委托实际写入，并读回 KeyPort 自己的条目。现成托盘交互、配置事务和迁移测试作为原生桌面参考。 [Codex MCP 合并](https://github.com/farion1231/cc-switch/blob/1963028ee162ac467e1b1a641e6be876e9a191ad/src-tauri/src/mcp/codex.rs) · [Claude MCP](https://github.com/farion1231/cc-switch/blob/1963028ee162ac467e1b1a641e6be876e9a191ad/src-tauri/src/mcp/claude.rs) · [同步测试](https://github.com/farion1231/cc-switch/blob/1963028ee162ac467e1b1a641e6be876e9a191ad/src-tauri/tests/integration/skill_sync.rs)

### Vercel Skills 进入 Agent 接入

锁定 `skills@1.9.1` 和 `e7fd0e9e52f029fe87729d8185cb8caf7049f678`。桌面调用实际 `detectAgents`、`installSkills`、`listSkills`、`removeSkills`。使用随包发布、只在同步时启动的固定 Node helper，操作离线并关闭遥测。包体预算不达标时，从同一上游在构建时生成探测和目录适配，并以实际 SDK 做安装结果的合同对照。既有两条手工路径不作为最终来源。 [公共 API](https://github.com/vercel-labs/skills/blob/e7fd0e9e52f029fe87729d8185cb8caf7049f678/src/index.ts) · [安装 API](https://github.com/vercel-labs/skills/blob/e7fd0e9e52f029fe87729d8185cb8caf7049f678/src/api/install.ts) · [卸载 API](https://github.com/vercel-labs/skills/blob/e7fd0e9e52f029fe87729d8185cb8caf7049f678/src/api/remove.ts)

- KeyPort 只维护一个 Universal Skill，按已检测的客户端真实安装。Codex、Claude Code 是强制验收客户端。通用 CLI 和 stdio MCP 提供其他框架的接入入口。
- KeyPort 保存托管路径、版本、摘要和引用关系。更新中断能回滚。卸载基于归属核验并读回最终磁盘和 MCP 状态，共享副本仅在无剩余引用且确属 KeyPort 时清理。用户修改与同名条目进入冲突流程。
- 首次使用矩阵区分客户端存在、Skill 安装、Skill 在新会话触发、MCP 调用四类证据。上游探测通过之后仍需用真实客户端确认。

## KeyPort 自己的架构

- **Resource 与 URI。** Provider 可以有多地区、多协议 Endpoint。Resource 绑定 Endpoint、版本、Credential 引用与 Operation 集合。Credential 可显式共享及轮换。Policy、Grant 绑定实际操作、参数、调用者类别、期限和配额。URI 只在本机解析；显示名可改，slug 保持可用，退役后保留占位。更新 Host、账号或权限范围时显式验证和重新批准。
- **自描述。** 版本化 Registry 与操作输入输出 JSON Schema。声明操作、错误、费用、文档与异步/产物规则。Custom 用固定端点定义多项 GET/POST、结构化参数、JSON 及受控请求头/查询鉴权。预设适配专有 API。自部署模型支持 HTTP/HTTPS、显式端口、模型查询、对话与流式文本。完整 OAuth、多媒体流、3D 等能力随具体适配器扩展，首发兼容范围有文档和验收。
- **调用面。** Universal Skill 解释 URI。CLI、stdio MCP 和业务代码示例共享 `list/describe/invoke/result` 及结构化错误。业务程序通过受保护的本机入口，无需获得上游密钥。对外部分只暴露操作契约。在有真实 SDK 需求时再确定本地 HTTP 接入。
- **权限、成本和生命周期。** 保留导入即授权，支持同登录用户的资源级权限和可选固定程序授权，随时撤销。限并发、频次、期限、次数与明确费用范围。Keychain/XPC 处理凭证和管理身份，记录更高权限本机对手的安全边界。HTTP 使用用户登记的目标，测试按钮报告真实成功或失败，其传输边界写入文档。
- **完整链路。** 用户登记资源和授权，桌面经管理 XPC 保存钥匙串引用。Agent 经 Skill/CLI/MCP 获取描述并请求已登记操作。网关校验权限、端点与额度，预留费用，调用 OneCLI 派生模块注入凭证再出站。结果按操作投影，媒体独立受限下载，调用记录保留最少必要字段。
- **桌面。** 原生 SwiftUI/AppKit，正式包维持一个应用名和 bundle ID。资源能按名称、厂商、权限和操作查找；复制链接是主要动作。新建只显示必要字段，连接测试靠近保存。授权、撤销、失败恢复、审计、Agent 安装和同步都能在同一个 App 完成。验证 Dock、Finder、窄窗、明暗色、键盘、VoiceOver 与可理解的错误提示。

## 里程碑与验收

| 顺序 | 可交付结果 | 完成证据 |
|---|---|---|
| 1. 三条真实上游集成 | 来源锁和许可证清单、OneCLI Rust 内核、CC Switch Registry 与 MCP 适配、Vercel 同步 helper。 | 三条均进入默认运行路径或其确定的构建输入。能从锁定版本更新、重复生成并展示变更。Cargo 依赖图和发布包扫描证实无 OneCLI 企业路径。各上游独立回归与跨语言边界测试可复验。 |
| 2. 资源协议与数据升级 | 稳定 Resource 契约、操作 Schema 与 CLI/MCP、Keychain 与旧资源升级/回滚、URI 生命周期。 | 授权、超时、恢复、并发、撤销、换密钥与扩大权限均通过。完成有界费用账本。已有资源数据和引用在升级与回滚中按迁移表核对。 |
| 3. 桌面与 Agent 接入 | 服务搜索、预设选择、简洁导入、测试连接、一次授权、复制、审计、后台和两款客户端同步。 | 从干净环境安装一个 KeyPort，Dock 显示正式图标，正常启动不要求用户手装 Node、Python 或 Cargo。关窗后仍能调，后台崩溃重启，用户禁用和卸载受系统设置控制。同步前后验证仅变更 KeyPort 自有配置。 |
| 4. 同一资源跨 Agent 验收 | 两个真实客户端用同一个有鉴权的模型。再验证一个有鉴权的非 LLM 服务和真实业务结果。 | 从普通桌面导入和同步开始，两款客户端的新会话分别只拿到 URI 和业务目标。都能发现、实际调用、编写并运行样例，关窗后调用成功，撤销立即拒绝。保存脱敏工具回执、调用计数和产物校验。CI 用受控服务与 canary 复跑同一链路。 |
| 5. 开源交付 | 可复建源码、macOS 发布候选包、安装/升级/卸载说明、中英上手、协议和社区模板规范、CHANGELOG、SECURITY、CONTRIBUTING、归属文件、SBOM 和精简证据。 | 干净 checkout 按 README 构建、测试并得到 App 包、校验和及 SBOM。CI 跑合成安全用例、目录生成、客户端配置合同、资源迁移与签名检查。发布清单中每项均有可点开的证据。 |

在三条上游接入完成前，桌面工作限于支撑集成验收所需的入口。复用的来源、派生差异、运行位置和测试都要可追；遇到确实无法直接使用的代码，ADR 要指出具体许可、接口、依赖或运行问题，并保留可用的上游算法、测试或数据。

建议仓库按原生 App 与网关、派生核心、Registry、Agent 接入和验收分目录，旧 `poc/` 与已验证产物保留历史记录。提供统一开发入口，分别执行来源更新、目录生成、全量检测、开发包构建和候选发布。CI 报告应能从上游文件和断言一路追到运行模块、应用入口及实测证据。

## 发布范围和外部条件

- 首发 Apple Silicon macOS，版本支持表只列验证过的组合。开发先覆盖当前系统及一档较早的受支持系统。预算暂定后台空闲 RSS 小于 30 MiB，热网关本机 `describe` P95 小于 100 ms，带安装 helper 的压缩包不超过 90 MiB。阶段 1 测量后记录硬件、样本数、构建编号、容量与调整依据。日常使用时 Node helper 仅在同步任务运行。
- 自部署真实验收优先使用用户已提供的模型。真实 Token 只录入正式应用。缺有效账户时完成受控演示、公开真实非 LLM 鉴权和所有可独立发布的工作，将该账户的实测标为待补。原 Vidu 试验保留历史占位和回执；新增付费提交需要明确授权。公开可分享的 canary 和双 Agent 回执均不包含真实凭证。
- 本地交付完整开源源码和可复验发布候选包。正式对公众分发的安装包另外验证 Developer ID、公证、干净安装、第二个独立环境与升级回滚。有签名身份时跑完整发布路径。公开 GitHub 仓库创建、推送和正式发布以明确授权为准。
- 安全保证采用可验证的范围。覆盖正常工作流中的密钥隔离、普通未授权调用、目标绑定、回显、审计和费用滥用防护。威胁模型说明同登录用户预授权的共享边界，以及高权限本机攻击者和 HTTP 明文传输的剩余风险。

## 本次确认与后续 /goal

确认的是产品主线、三项真实上游集成、首发范围、外部依赖边界和表中的完成条件。我会在确认后创建 `/goal`，以文档为目标基线，按里程碑迭代直到有可核验的交付。上游抽取细节、依赖替换、测试组织、实现路线和缺陷修复由执行者自主完成，关键变动记入 ADR。

只有确实需要账户所有者操作、系统授权、付费或公开发布决定，或改变已冻结的发行范围时，才集中提请负责人处理。其他部分继续推进。完成后提供仓库提交、发布候选产物、复验命令和证据索引。实测账户、公证或分发仍受外部条件限制时，保留对应的未验收状态。
