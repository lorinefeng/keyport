# 源码复用研究

源码取样固定在 2026-11-27 获取的三个提交。下表中的上游测试用于定位设计依据。KeyPort 本机执行记录在[验收报告](validation.md)。

上游核验脚本从固定提交校验文件哈希和许可，重新生成网关派生文件及 Provider Registry，并核对 Vercel Skills 的 npm 发布包。在线与离线运行产生了逐字节相同的报告。[核验结果](evidence/upstream-lock-audit.json)

## OneCLI

提交 `90e874c0cf4e059401577f687bee93e9f376bc65`。根目录 Apache-2.0，四组目录依企业条款单列，包含 `apps/gateway/crates/ee/`。二进制清单声明双重组成，且直接依赖 EE。运行时不开某项企业功能仍会链接该代码。[NOTICE](https://github.com/onecli/onecli/blob/90e874c0cf4e059401577f687bee93e9f376bc65/NOTICE) · [企业路径清单](https://github.com/onecli/onecli/blob/90e874c0cf4e059401577f687bee93e9f376bc65/LICENSE-ENTERPRISE)

| 判断 | 文件（相对 apps/gateway/crates） | 源码证据与决定 |
|---|---|---|
| 直接复用数据 | `common/src/method_override.rs` | 方法覆盖头和参数列表已经编入正式网关，在登记及请求构造时拒绝读取语义改变。 |
| 抽离重构 | `proxy/src/egress.rs` | 地址分类、IPv4/IPv6 归一化和上游地址测试的子集编入 Rust 静态库。libcurl 在实际拨号时调用 Rust；显式 HTTP、端口与本机地址由资源绑定。 |
| 抽离重构 | `inject/src/lib.rs`、`summary/src/redact.rs` | Keychain 由 KeyPort 管理。请求变换使用上游头、查询参数序列化及匹配代码。响应投影调用上游敏感字段谓词，并检查实际凭证回显。 |
| 仅参考 | `inject/src/secret_inject.rs`、`inject/src/secret_choice.rs`、`proxy/src/forward.rs`、`proxy/src/log_redact.rs`、`policy-engine/src/evaluate.rs` | OAuth 刷新、凭证消歧、转发状态和组织策略依赖原系统。KeyPort 记录资源、操作及状态等审计字段。 |
| 排除 | `onecli-gateway/Cargo.toml`、`onecli-gateway/src/wiring.rs`、`proxy/Cargo.toml`、`policy-engine/Cargo.toml` | 二进制和关键 crate 链接 EE。Redis、组织授权、企业计费和团队托管均超出单机首版需要。 |

[Gateway 组合根](https://github.com/onecli/onecli/tree/90e874c0cf4e059401577f687bee93e9f376bc65/apps/gateway/crates/onecli-gateway) · [注入实现](https://github.com/onecli/onecli/blob/90e874c0cf4e059401577f687bee93e9f376bc65/apps/gateway/crates/inject/src/secret_inject.rs) · [出站守卫及测试](https://github.com/onecli/onecli/blob/90e874c0cf4e059401577f687bee93e9f376bc65/apps/gateway/crates/proxy/src/egress.rs)

独立部署适合已经使用 OneCLI 的团队，但安装链、数据库和许可检查都会进入用户路径。KeyPort 当前使用 Rust 静态核心及显式网关；派生 crate 的依赖是 HTTP 和 URL 类型库。抽取命令见 [OneCLI 提取器](../integrations/onecli/extract.py)，应用随包提供 Apache-2.0 与 NOTICE。透明代理能兼容无法修改的旧 SDK，但会扩大可观察的流量范围，还需建立请求与计价操作之间的映射。

## CC Switch

提交 `1963028ee162ac467e1b1a641e6be876e9a191ad`，MIT。直接复用预设数据和九个服务商标识，打包时附[上游许可](../integrations/registry/cc-switch/LICENSE)。标识用于识别服务商，相关标识权利归各自权利人。

| 判断 | 源码位置 | 采用方式 |
|---|---|---|
| 直接复用数据 | `src/config/{claude,codex,gemini,claudeDesktop}ProviderPresets.ts` | TypeScript AST 静态校验四份输入及哈希，仅允许经过复核的服务与字段。生成了 12 家服务、17 个端点，8 家语言模型和 4 类非语言 API。桌面与运行时消费同一份目录，补全字段有来源记录。 |
| 仅参考 | `src/config/universalProviderPresets.ts` | 数据含 defaultApps 和分客户端 defaultModels。KeyPort 的主键是用户资源，社区模板只描述服务和操作。 |
| 仅参考 | `src-tauri/src/tray.rs` | 托盘拆成读取状态、菜单模型和挂载三个层次；菜单内容包含客户端、模板类型和用量缓存。PoC 按 Gateway 连通性生成菜单。 |
| 抽离重构 | `src-tauri/src/mcp/codex.rs`、`src-tauri/src/mcp/claude.rs` | Rust helper 生成局部变更，已有配置原子合并并由适配器只读核验。实测 Codex 的写命令会改动其他条目的显式默认值，Claude 的查询命令也会写配置，因此客户端 CLI 用于初次创建。两款客户端在隔离配置中能读回受管项。 |
| 仅参考测试 | `src-tauri/src/services/skill.rs`、`src-tauri/tests/integration/skill_sync.rs` | 其目录选择、显式目标、孤立链接清理、卸载备份均有可定位实现。整体服务依赖自己的数据库和技能真源。 |

[Provider 文件](https://github.com/farion1231/cc-switch/blob/1963028ee162ac467e1b1a641e6be876e9a191ad/src/config/claudeProviderPresets.ts) · [同步测试](https://github.com/farion1231/cc-switch/blob/1963028ee162ac467e1b1a641e6be876e9a191ad/src-tauri/tests/integration/skill_sync.rs) · [DeepSeek 官方端点](https://api-docs.deepseek.com/api/list-models/)

### 资源编辑和模型发现

另读了提交 `700ff619d950afd01e1c7e7231b13a37d63dbb4f` 的编辑流程。CC Switch 将编辑会话、提交状态、左右过渡和页脚分开，并按当前表单的请求序号处理模型结果。KeyPort 采用会话内草稿、固定页脚、右滑和旧回执隔离。连接输入和模型列表相邻，授权范围在同一侧栏内编辑。[编辑会话](https://github.com/farion1231/cc-switch/blob/700ff619d950afd01e1c7e7231b13a37d63dbb4f/src/components/providers/EditProviderDialog.tsx) · [过渡与滚动区](https://github.com/farion1231/cc-switch/blob/700ff619d950afd01e1c7e7231b13a37d63dbb4f/src/components/common/FullScreenPanel.tsx) · [模型结果](https://github.com/farion1231/cc-switch/blob/700ff619d950afd01e1c7e7231b13a37d63dbb4f/src/components/providers/forms/CodexFormFields.tsx)

CC Switch 支持模型列表地址覆盖和路径候选。KeyPort 的列表请求复用网关已声明的协议和出站规则。自部署 OpenAI 兼容资源使用 Base URL 加 `/models`，无路径时补 `/v1/models`。模型结果直接展示、支持搜索，调用使用资源原生的模型 ID。用量页面显示本机调用记录。[CC Switch 模型列表接口](https://github.com/farion1231/cc-switch/blob/700ff619d950afd01e1c7e7231b13a37d63dbb4f/src/lib/api/model-fetch.ts)

## Vercel Skills

提交 `e7fd0e9e52f029fe87729d8185cb8caf7049f678`，MIT。npm 的 `skills@1.9.1` 的 gitHead 与该提交一致。本机实际安装 npm 包，用本地技能目录、关闭遥测的配置，分别执行复制、链接、更新和卸载。测试结束后直接读取磁盘核对。[源码入口](https://github.com/vercel-labs/skills/blob/e7fd0e9e52f029fe87729d8185cb8caf7049f678/src/index.ts) · [复制试验](evidence/vercel-copy.json) · [链接试验](evidence/vercel-symlink.json)

| 判断 | 源码位置 | 结果 |
|---|---|---|
| 直接调用 | `src/agents.ts`、`src/api/agents.ts` | 桌面通过 SDK 检测 Codex 与 Claude Code，并获取客户端的安装路径。 |
| 直接调用 | `src/api/install.ts`、`src/api/config.ts` | 随应用打包的固定 Node 和 npm SDK 在隔离目录执行离线安装，关闭遥测。 |
| 抽离重构 | `src/installer.ts`、`src/api/remove.ts`、`src/remove.ts` | SDK 在临时目录完成移除和检查。KeyPort 用归属清单及摘要把改动提交到实际客户端目录，读回验证，保留用户的同名项目与修改。 |
| 排除 | 远程搜索、下载、市场发现与遥测 | 单份随包 Skill 不需要这些依赖。程序包及依赖在本机安装约 5.8 MiB。PoC 用按需的本地同步脚本，网关不加载这个包。 |

完整来源和 SHA-256 见[来源锁](../upstreams.lock.json)。[网关测试](../poc/scripts/test.sh)覆盖派生 Rust 单元测试和正常出站入口。[独立客户端配置测试](../poc/tests/integration.py)覆盖实际的 Skill 和 MCP 安装卸载。[发布验收](release-status.md)记录新会话、桌面安装和真实账户调用的各项证据。MiniMax 的国内和国际预设已核对现行 OpenAI 兼容文档。[国内文档](https://platform.minimax.cn/docs/api-reference/text-openai-api) · [国际文档](https://platform.minimax.io/docs/api-reference/text-openai-api)
