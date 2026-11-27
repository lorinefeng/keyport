# 源码复用研究

源码取样固定在 2026-11-27 获取的三个提交。下表中的上游测试用于定位设计依据。KeyPort 本机执行记录在[验收报告](validation.md)。

## OneCLI

提交 `90e874c0cf4e059401577f687bee93e9f376bc65`。根目录 Apache-2.0，四组目录依企业条款单列，包含 `apps/gateway/crates/ee/`。二进制清单声明双重组成，且直接依赖 EE。运行时不开某项企业功能仍会链接该代码。[NOTICE](https://github.com/onecli/onecli/blob/90e874c0cf4e059401577f687bee93e9f376bc65/NOTICE) · [企业路径清单](https://github.com/onecli/onecli/blob/90e874c0cf4e059401577f687bee93e9f376bc65/LICENSE-ENTERPRISE)

| 判断 | 文件（相对 apps/gateway/crates） | 源码证据与决定 |
|---|---|---|
| 可直接复用的小型数据 | `common/src/method_override.rs` | 方法覆盖头和参数的静态列表可单独审计。PoC 调用方只能选择操作，暂时无需复制。 |
| 抽离候选 | `proxy/src/egress.rs` | 它把检查放在解析器或真正拨号处，也处理直接 IP、嵌入 IPv4 的 IPv6 和本服务的数据存储。规则语料、地址分类和测试可以拆出。数据库自身地址、环境代理、TLS 与异步运行时接口需要重写。PoC 用系统 libcurl 的实际 socket 地址检查先验证 IPv4 子集。 |
| 抽离重构 | `inject/src/secret_inject.rs`、`inject/src/secret_choice.rs` | 包含头、查询、路径注入及同槽位凭证消歧；后者依赖工作空间和组织规则。前者同文件还处理 OAuth 更新，crate 直接依赖 sqlx、db、vault。KeyPort 在创建资源时选定凭证，先实现 Header 注入。 |
| 仅参考 | `proxy/src/forward.rs`、`proxy/src/log_redact.rs`、`policy-engine/src/evaluate.rs` | 转发与 ProxyContext、审批队列、响应变换耦合；日志函数针对已知查询参数；策略实现组织和工作空间优先级。KeyPort 只在结构化审计中写操作与状态。 |
| 排除 | `onecli-gateway/Cargo.toml`、`onecli-gateway/src/wiring.rs`、`proxy/Cargo.toml`、`policy-engine/Cargo.toml` | 二进制和关键 crate 链接 EE。Redis、组织授权、企业计费和团队托管均超出单机首版需要。 |

[Gateway 组合根](https://github.com/onecli/onecli/tree/90e874c0cf4e059401577f687bee93e9f376bc65/apps/gateway/crates/onecli-gateway) · [注入实现](https://github.com/onecli/onecli/blob/90e874c0cf4e059401577f687bee93e9f376bc65/apps/gateway/crates/inject/src/secret_inject.rs) · [出站守卫及测试](https://github.com/onecli/onecli/blob/90e874c0cf4e059401577f687bee93e9f376bc65/apps/gateway/crates/proxy/src/egress.rs)

独立部署适合已经使用 OneCLI 的团队，但安装链、数据库和许可检查都会进入用户路径。抽离 Rust 核心适合需要 IPv6、复杂鉴权和流式协议之后，再通过依赖图证明没有企业目录。首阶段采用显式操作网关，避免安装 CA 或接管系统代理。透明代理能兼容无法修改的旧 SDK，但会扩大可观察的流量范围，也无法自然表达“谁批准了哪个计价操作”。

## CC Switch

提交 `1963028ee162ac467e1b1a641e6be876e9a191ad`，MIT。直接复用 DeepSeek 的模型目录端点数据，打包时附[上游许可](../poc/registry/LICENSE-CC-Switch)。

| 判断 | 源码位置 | 采用方式 |
|---|---|---|
| 直接复用数据 | `src/config/claudeProviderPresets.ts` | 此文件能解析出 133 个 HTTPS 字面值、126 个主机。DeepSeek 同时有兼容前缀与独立 modelsUrl，转换器只取后者，逐项核对官方文档。固定输入 SHA-256，输出稳定排序 JSON，上游变化时要求重审。 |
| 仅参考 | `src/config/universalProviderPresets.ts` | 数据含 defaultApps 和分客户端 defaultModels。KeyPort 的主键是用户资源，社区模板只描述服务和操作。 |
| 仅参考 | `src-tauri/src/tray.rs` | 托盘拆成读取状态、菜单模型和挂载三个层次；菜单内容包含客户端、模板类型和用量缓存。PoC 按 Gateway 连通性生成菜单。 |
| 抽离候选 | `src-tauri/src/mcp/codex.rs`、`mcp/claude.rs`（同目录） | 能区分 stdio 与 HTTP，并处理 TOML、JSON 的不同字段。首阶段使用两款官方 CLI 局部增删 MCP；未来在必须直接合并文件时再抽离格式转换。 |
| 仅参考测试 | `src-tauri/src/services/skill.rs`、`src-tauri/tests/integration/skill_sync.rs` | 其目录选择、显式目标、孤立链接清理、卸载备份均有可定位实现。整体服务依赖自己的数据库和技能真源。 |

[Provider 文件](https://github.com/farion1231/cc-switch/blob/1963028ee162ac467e1b1a641e6be876e9a191ad/src/config/claudeProviderPresets.ts) · [同步测试](https://github.com/farion1231/cc-switch/blob/1963028ee162ac467e1b1a641e6be876e9a191ad/src-tauri/tests/integration/skill_sync.rs) · [DeepSeek 官方端点](https://api-docs.deepseek.com/api/list-models/)

## Vercel Skills

提交 `e7fd0e9e52f029fe87729d8185cb8caf7049f678`，MIT。npm 的 `skills@1.9.1` 的 gitHead 与该提交一致。本机实际安装 npm 包，用本地技能目录、关闭遥测的配置，分别执行复制、链接、更新和卸载。测试结束后直接读取磁盘核对。[源码入口](https://github.com/vercel-labs/skills/blob/e7fd0e9e52f029fe87729d8185cb8caf7049f678/src/index.ts) · [复制试验](evidence/vercel-copy.json) · [链接试验](evidence/vercel-symlink.json)

| 判断 | 源码位置 | 结果 |
|---|---|---|
| 采用路径事实 | `src/agents.ts` | Codex 项目与全局均使用 .agents/skills；检测还看 CODEX_HOME 或 /etc/codex。Claude Code 支持 CLAUDE_CONFIG_DIR。首发只维护这两条映射。 |
| 可直接调用 | `src/api/install.ts`、`src/api/config.ts` | 安装 API 支持离线本地来源，默认遥测开启。使用关闭遥测、限定两款客户端的测试后，两个目录内容均随更新改变。 |
| 仅参考行为 | `src/installer.ts`、`src/api/remove.ts`、`src/remove.ts` | 卸载 API 返回 removed 后，本机仍保留共享的 Codex 路径。源码会检查其他已检测客户端是否使用规范目录。这对通用安装器合理，但 KeyPort 需要自己验证托管文件的归属和卸载结果。 |
| 排除 | 远程搜索、下载、市场发现与遥测 | 单份随包 Skill 不需要这些依赖。程序包及依赖在本机安装约 5.8 MiB。PoC 用按需的本地同步脚本，网关不加载这个包。 |

没有将 OneCLI 或 Vercel 的运行时代码复制进产品。以后若引入 Apache 源文件，需连同来源、改动说明、适用许可和 NOTICE 一起审查；CC Switch 的 MIT 归属已经随应用打包。
