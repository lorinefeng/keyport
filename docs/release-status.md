# KeyPort 0.1 当前交付状态

## 已有实测

| 里程碑 | 当前证据 |
|---|---|
| 三个真实上游 | OneCLI 派生 Rust 核心进入原生网关。CC Switch 四份预设生成 12 家服务、17 个端点，九个厂商标识进入桌面，配置适配器做 MCP 变更计划与局部合并。Vercel Skills SDK 由桌面调用。在线和离线复验报告相同，篡改测试缓存中的 OneCLI 输入会被拒绝。同一核验命令已进入 macOS CI。[源码研究](upstream.md) · [固定来源核验](evidence/upstream-lock-audit.json) |
| 真实非语言服务 | 新版用目录中的 NLR 预设查询站点，缺失和无效凭证都返回 403，公开演示凭证取得真实站点数据。旧版本也有公网 QuickChart PNG 文件。[新版 NLR](evidence/catalog-authenticated-data.json) · [QuickChart PNG](evidence/quickchart.png) |
| 同一受控鉴权模型 | 最新网关下，两款真实客户端在各自的新项目和新会话使用同一个资源。Claude Code 走 Skill 和 CLI。Codex 在沙箱内使用经明确许可的试验 MCP 工具。两端都产出了业务程序，同一轮内独立回放各取得一次新回执。上游使用回环地址和合成凭证。[最新双端回执](evidence/gateway-agent-regression.json) · [仅 Skill 历史对照](evidence/build-6-agent-skill.json) |
| 同一真实鉴权模型 | 构建 7 上两款客户端使用同一个本机 Qwen 资源，分别在新会话生成 Node 程序。独立回放产生 19 和 22 个新 Token，结果文本均匹配实际模型回复。上游拒绝缺失或错误凭证，撤销后没有新增推理。使用隔离网关和测试 Token，用户已提供的公网服务尚待验收。[构建 7 双端复验](evidence/build-7-local-model.json) · [构建 6 样本](evidence/local-model-trial.json) |
| 同步生成的 MCP 配置 | 构建 8 上，Codex App Server 从同步的全局配置发现工具并直接调用本机 Qwen。Claude Code 从同步配置调用同一资源，独立重跑生成程序取得匹配回复。Codex 自主复验的会话出现重连、超时和额度提示，未产出程序。[构建 8 双端配置实测](evidence/build-8-mcp-effective.json) |
| 后台与资源协议 | 构建 9 统一桌面通信层、CLI 和 MCP 的连接诊断。首次启用、待系统允许和已启用但未连通有各自入口。隔离 XPC 启动和异常重启后同一 URI 可用，两款客户端能继续从同步配置启动 MCP。对原版的只读检查确认后台进程持续运行。[构建 9 后台证据](evidence/build-9-background.json) |
| 调用期间的撤销 | 隔离 XPC 实测中，上游仍在等待时撤销约 15 ms 返回，同一资源的已排队请求没有出站。独立回归还验证了取消排队不消耗额度、不影响其他资源，以及停止尚未出站的固定程序。[实测回执](evidence/gateway-queue-revocation.json) |
| 限定直接授权 | 资源菜单可设置操作、有效期及每日总次数。签名 CLI 经过真实 XPC，验证超出范围转入当次审批，且收紧额度继续计算此前调用。构建 4 网关源码的隔离试验拒绝按旧规则执行新版授权。[构建 7 回执](evidence/build-7-access.json) |
| 本地安装候选 | 构建 9 候选包通过本机全量验证、嵌套签名、架构、系统动态库依赖和校验和检查。干净检出复建后，两份包内的 736 个 App 文件及 SBOM 逐字节一致。系统可从该包读取白底品牌图标。两档 macOS 的 CI 配置待托管运行。[构建 9 校验](evidence/build-9-background.json) |
| 候选磁盘映像 | 构建 9 开发 DMG 可只读挂载，包含 App 和 Applications 快捷方式。复制后的资源用于隔离网关验证，重启后取得本机 Qwen 回复，撤销后推理计数保持不变。CI 加入从映像复制后启动隔离网关的步骤。[磁盘映像实测](evidence/build-9-disk-image.json) |
| 原位应用替换与回退 | 历史签名构建 4 与构建 9 候选包在临时目录走通安装、替换和回退。实测备份校验成功，模拟替换后校验失败能恢复旧包，数据库和媒体保留。[原位试验](evidence/in-place-upgrade.json) |
| 本机卸载与 DMG 重装 | 原路径从构建 4 换为构建 10，保留资源目录和钥匙串。现场确认一个 Dock 条目和白底 KP 图标。首次后台连接因 launchd 包路径解析失败，刷新本机登记并重新注册后正常。实际自部署模型已通过一次桌面授权完成流式调用和关窗后的 Node 调用。[本机回执](evidence/build-10-installed-e2e.json) · [Dock 截图](evidence/build-10-installed-dock.png) |
| 资源编辑与模型发现 | 构建 11 使用右侧编辑栏和三项快捷菜单。原生离屏复查、用量过滤、多页模型、地址重绑和隔离 DMG 推理已通过。真实账号继续使用已装的构建 10，构建 11 的正式安装和旧凭证读取单独验收。[编辑回执](evidence/build-11-resource-editor.json) |
| 升级与同步回归 | 构建 4 和早期构建 6 的历史授权通过兼容检查，同一 URI 与当天额度保留。构建 8 分别显示 Skill 与 MCP 状态。两款客户端的隔离全局配置通过原生读回、MCP 启动、更新和卸载，用户的同名 MCP 保留。[构建 8 同步回执](evidence/build-8-agent-sync.json) |
| 钥匙串恢复 | 构建 10 提供桌面原地恢复。异签名进程仍被系统无交互拒绝。开发 DMG 复制出的原生网关在重启后读回隔离资源和原直接授权，Codex App Server 通过 MCP 得到实际 Qwen 文本。撤销后上游新增零个 Token。升级后的系统持久许可仍需在正式安装中验证。[构建 10 回执](evidence/build-10-keychain-recovery.json) |
| 生成程序的独立回放 | Codex 和 Claude Code 的程序在各自隔离复验中取得新的上游回执。试验助手只转发合成资源的描述、模型列表和普通对话，再由真实签名 CLI 向网关发起调用。产品的 Codex 沙箱仍需 MCP。[Codex 回放](evidence/codex-program-replay.json) · [Claude Code 回放](evidence/agent-program-replay.json) |

构建 9 在 macOS 26.5.1 arm64 隔离环境执行了 30 次 CLI describe，P95 为 13.39 ms，网关空闲 RSS 为 15.33 MiB。launchd 强制重启至首次成功 describe 约 10.07 秒。随包 Node 业务示例独立执行并取得新回执。[原始摘要](evidence/build-9-background.json)

## 剩余验收

- **客户端权限。** 开发验收在两款 CLI 的临时会话用显式工具许可。仍需验证另一用户环境首次链接使用、Codex 默认工具批准体验及从正常受限会话启动生成程序的路径。
- **安装与升级。** 已实测原位重装、真实 Dock 和后台恢复。仍需验证全新用户的首次安装、系统禁用后台、注销重登、Finder 外观、VoiceOver、窄窗口及第二台支持设备。旧签名的钥匙串条目需要另验，在原位重装中保留了条目和引用。
- **签名与发行。** 本机没有有效 Developer ID 身份，实际预检已拒绝生成签名版。Developer ID、跨签名钥匙串迁移、Apple 公证、Gatekeeper 及双环境升级回退待实测。仓库当前无远端，托管 CI 及公开发布待执行。[分发与公证步骤](distribution.md)
- **服务与成本。** 其他厂商预设有源码和类型合同证据，各账户、地区及额度均需实测。OpenAI 兼容自部署支持流式文本，专有协议目前以普通请求为主。Vidu 历史任务在 401 后仍未核实，本次真实非语言替代结果来自 NLR。

发行验收以独立环境的干净安装、系统生命周期、托管 CI 和签名结果为准。
