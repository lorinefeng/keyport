<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="poc/assets/brand/dark.webp">
    <source media="(prefers-color-scheme: light)" srcset="poc/assets/brand/light.webp">
    <img alt="KeyPort" src="poc/assets/brand/dark.webp" width="320">
  </picture>
</p>

<h3 align="center">给 AI Agent 一条资源链接，把密钥、作品与账单留在你的掌控里。</h3>

<p align="center">
  <strong>AI-native first, local-first 的个人 API 底座。</strong><br>
  配置一次，跨 Agent 复用 —— 让密钥隔离、新 API 接入、后台媒体生成与项目记账在你的 Mac 上形成完整闭环。
</p>

<p align="center">
  <strong>简体中文</strong> · <a href="README.en.md">English</a>
</p>

<p align="center">
  <a href="https://github.com/lorinefeng/keyport/releases/latest"><strong>下载最新 DMG</strong></a> ·
  <a href="docs/assets/keyport-product-promo.mp4">产品宣传视频（MP4）</a> ·
  <a href="#快速上手">快速上手</a> ·
  <a href="#工作原理">工作原理</a> ·
  <a href="#安全边界">安全边界</a> ·
  <a href="CHANGELOG.md">更新日志</a>
</p>

<p align="center">
  <sub>Apple Silicon Mac · macOS 13.5+ · MIT 免费开源 · 无需部署服务器，无需注册账号</sub>
</p>

<p align="center">
  <img src="docs/assets/hero-showcase-zh.gif" alt="KeyPort API 资源工作台：深色机械与浅色晴空主题演示" width="860">
</p>

---

## 为什么需要 KeyPort？

如果你每天都在用 Codex、Claude Code、OpenCode 等 Agent 写代码、做设计或批量生成内容，很可能已经厌倦了这套循环：

- 拿到新 API Key，先建 `.env` 或直接粘进对话框——密钥随时可能跟着文件读取和工具输出滑进模型上下文；
- 换一个项目，重新配一遍接口；换一个 Agent，重新装一遍工具；
- 遇到刚发布的新模型或非语言类 API（生图、视频、语音、向量化），还得自己啃文档、写胶水代码、盯异步轮询；
- 生成的素材散落在各个聊天记录里，月底还要去七八个供应商后台逐个对账。

KeyPort 把这些重复劳动收拢成你 Mac 上的一个原生应用。配置一次之后，你在任何 Agent 对话里只需发一条链接：

```text
用 keyport://api/seedream 给当前项目生成一组产品海报图，并保存到项目里。
```

Agent 自动读懂接口参数并发起调用，真实密钥由本地网关在发往上游的瞬间注入，全程不进入对话上下文；长耗时任务在后台跑完后自动收进项目图库，调用与开销直接记到对应项目名下。

---

## 你能获得什么

KeyPort 不只是“帮你藏好 API Key 的工具”，而是把 **密钥隔离、跨 Agent 复用、新接口自动接入、后台作品交付与项目记账** 串成一套开箱即用的本机工作台。

### 1. 密钥不进入 Agent 上下文，用什么、用多少你说了算

- **给 AI 使用权，不给它看密钥**：API Key 加密保存在 macOS 钥匙串中，仅由本机网关在向你登记的上游端点发请求时注入鉴权。密钥不会进入对话、工具参数或生成的代码。
- **复制一条链接，就能让 AI 调起对应能力**：`keyport://api/...` 链接同时关联了服务地址、参数说明与权限策略。日后轮换或更换 Key，旧链接和历史记录依然直接可用。
- **按接口、模型和额度设防线，随时叫停**：可选择逐次审批（后台通过 macOS Dock 弹跳提醒）或预授权；支持限制允许的操作、有效期、每日次数和 Token 阈值，还能在编辑页**一键取消勾选停用单个模型**，停用后在网关出站前直接拦截。

<p align="center">
  <img src="docs/assets/resource-edit-dark.jpg" alt="KeyPort 编辑资源：接口结构视图、单模型开关与细粒度授权" width="420">
</p>

### 2. 换 Agent 不重配，新 API 交给 AI 自己接

- **换个 Agent 工具，已配好的 API 直接接着用**：在「Agent 接入」一键同步配置到 **Codex、Claude Code、OpenCode、DeepSeek Harness**（Skill + 本机 CLI，其余四款同时支持本地 MCP）和 **WorkBuddy**；其他客户端可复制内置「安装提示词」接入。应用升级时自动维护托管的 Skill 与 MCP 配置。
- **生图、视频、语音和内网接口都能接，不只限于聊天模型**：内置 **12 家**常用服务商预设（OpenAI、Anthropic、Google Gemini、DeepSeek、Kimi、阿里云百炼、智谱 GLM、MiniMax、火山引擎、腾讯云、xAI、GitHub），支持本地自部署模型、公网/内网自定义 HTTP(S) 接口及 OpenAPI 3.x 导入——保留各家原生参数能力，不必强行套壳成 OpenAI 兼容格式。
- **新 API 今天发布？贴个文档链接，让 Agent 自己接好**：不用等软件更新预设，也不用自己写 MCP Server。打开「新建资源 → 让 Agent 接入」，贴上官方文档链接或服务商名称，Agent 会自动生成并校验声明式 Resource Manifest 提交申请；你只需在原生弹窗核对地址并填入凭证（同一 Base URL 与鉴权还能直接用 **Touch ID** 复用已有 Key），Agent 随即继续工作。
- **API 更新了？让 Agent 自己适配，不用重新配置**：上游新增了透明背景等参数，或语音接口返回了未声明的二进制文件？Agent 可在原授权范围内原地修订 Manifest（`resource revise`），补齐参数、操作或响应格式，原有链接、密钥和用量记录全部保留。

<p align="center">
  <img src="docs/assets/agent-integration-light.jpg" alt="KeyPort Agent 接入页：一键同步主流 Coding Agent 与通用安装提示词" width="860">
</p>

### 3. 关掉对话，任务照常跑完；作品按项目自动收好

- **不用盯着等，关掉对话也能把长视频和图片跑完**：视频和复杂媒体生成往往耗时几分钟，无需让 Agent 反复轮询消耗上下文。对声明了异步追踪规则的接口，本地网关会在后台自动轮询进度（重启后自动接续）并在完成后下载产物；即使上游生成成功但下载中断，也能凭原回执重取，避免重复花钱生成。
- **所有生成的图、视频和语音，自动归进对应项目文件夹**：直接文件响应、下载链接和 JSON 内嵌 Base64 都会自动分块落盘到本机。Agent 可按工作目录自动发现、创建并关联项目，把产物和调用记录收进对应的项目文件夹——直接在图库预览原图与视频首帧、一键在访达定位原文件，或把未归类作品放回项目。

<p align="center">
  <img src="docs/assets/assets-projects-dark.jpg" alt="KeyPort 生成状态与资产：磨砂项目文件夹图库与生成产物记录" width="860">
</p>

### 4. 每个项目花了多少钱一目了然，纯原生为 Mac 打造

- **不用挨个查厂商后台，按项目看清每一笔 AI 支出**：统一汇总调用次数、Token（拆分常规输入、缓存读写与输出）、流式首字延迟，以及按张数、视频秒数、字符数、积分或请求次数计价的多模态费用。支持同步公开模型价格、自定义操作单价、区分已确认/估算/预留/未知状态，并可为每个项目设置月度软预算预警（80% / 100%）。
- **不用部署服务器、不注册账号，装好即用**：纯原生 Swift / SwiftUI 打造，无 Docker、无云端中转；支持后台常驻网关、菜单栏驻留、Sparkle 应用内更新、不含密钥的 JSON 配置导出换机；内置五套原生主题（海盐、森雾、雾玫、晴空与机械深色）及简体中文、繁體中文、English 三语界面。

<p align="center">
  <img src="docs/assets/settings-themes-light.jpg" alt="KeyPort 设置页：五套原生主题配色与三语界面切换" width="860">
</p>

---

## 工作原理

```mermaid
flowchart TB
    subgraph caller["调用方（始终不接触密钥）"]
        A["AI Agent / 本机脚本<br/>Skill · MCP · CLI"]
    end

    subgraph mac["你的 Mac · KeyPort 本地底座"]
        G["KeyPort 本地网关<br/>权限校验 · 模型开关 · 限额 · 后台轮询"]
        K["macOS 钥匙串<br/>加密保存 API Key"]
        W["项目图库 & 用量统计<br/>媒体落盘 · 按项目记账"]
        G -.->|"按资源读取密钥"| K
        G -->|"保存产物与费用"| W
    end

    subgraph upstream["目标服务（仅限已登记端点）"]
        U["上游 API / 本地模型<br/>LLM · 图像 · 视频 · 语音 · HTTP"]
    end

    A <-->|"传 keyport:// 链接与参数<br/>收脱敏结果与本地路径"| G
    G <-->|"临出站注入鉴权并发起请求<br/>接收业务响应与异步产物"| U
```

关闭应用窗口后，后台网关依然持续响应调用、轮询异步任务并接收新的资源申请；你的业务脚本也可以通过 `keyport-cli` 沿用同一套凭证与授权策略。

---

## 快速上手

> **系统要求**：Apple Silicon Mac（M 系列），macOS 13.5 或更高版本。

### 第 1 步：安装并打开 KeyPort

1. 前往 [GitHub Releases](https://github.com/lorinefeng/keyport/releases/latest) 下载最新的 `-macOS-arm64-development.dmg`，打开后将 `KeyPort.app` 拖入「应用程序」并启动。
2. **首次打开说明**：当前 GitHub 开源开发预览版使用 ad-hoc 签名，尚未完成 Apple Developer ID 公证。如果 macOS 提示「无法验证开发者」或「Apple 无法检查是否包含恶意软件」，关闭弹窗后前往 **「系统设置 → 隐私与安全性」**，找到 KeyPort 点击 **「仍要打开」** 即可（[Apple 官方说明](https://support.apple.com/zh-cn/102445)）。
3. 启动后，若 macOS 提示后台服务权限，按应用指引前往 **「系统设置 → 通用 → 登录项与扩展」** 允许 KeyPort 后台运行。

<details>
<summary>可选：核对 DMG 的 SHA-256 校验和与应用签名完整性</summary>

从同一 Release 下载 `-macOS-arm64-development.dmg` 和 `SHA256SUMS.txt` 放入「下载」目录（其他版本请替换文件名）：

```sh
cd "$HOME/Downloads"
dmg='KeyPort-0.6.4-macOS-arm64-development.dmg'
awk -v dmg="$dmg" '$2 == dmg {print}' SHA256SUMS.txt | /usr/bin/shasum -a 256 -c -
```

看到文件名后显示 `OK` 即可继续。复制到「应用程序」后，也可以核验应用包签名完整性：

```sh
/usr/bin/codesign --verify --deep --strict --verbose=2 /Applications/KeyPort.app
```

</details>

### 第 2 步：免 API Key，先跑通一次本机闭环

1. 打开 KeyPort 的 **「Agent 接入」**，在你的客户端（如 Codex、Claude Code、OpenCode 等）旁边点击 **「同步」**。
2. 同步完成后，卡片会显示一条**免费本机试用回执**，确认客户端配置与本地网关已经打通。

### 第 3 步：接入你的第一个 API 并交给 Agent

- **预设 / 自定义接入**：打开 **「资源 → 新建资源」**，选择内置服务商预设、填写自部署/自定义 URL，或导入 OpenAPI 3.x JSON。点「测试连接」验证后保存并授权。
- **让 Agent 读文档接入**：打开 **「新建资源 → 让 Agent 接入」**，粘贴官方文档链接或输入服务商名称，复制提示词发给 Agent，在弹出的原生窗口录入 API Key 并批准即可。
- 复制资源的 `keyport://api/...` 链接，新开一个 Agent 会话，把链接和你想做的任务一起发给它。

---

## 在终端或脚本里使用

安装到 `/Applications` 后，业务脚本或终端命令可以直接通过随包 CLI 调用同一套已授权资源（[Node.js 调用示例](poc/examples/read-studio.mjs)）：

```sh
kp=/Applications/KeyPort.app/Contents/MacOS/keyport-cli

"$kp" doctor                                      # 发起免费本机连通测试
"$kp" list                                        # 列出已配置的资源与 URI
"$kp" describe keyport://api/my-service           # 查看操作、参数结构与计价
"$kp" invoke keyport://api/my-service readTask '{"path":{"id":"job-42"}}'
```

---

## 安全边界

KeyPort 强调透明的信任假设，不做脱离前提的“绝对安全”承诺：

- **密钥隔离与本地存储**：API Key 加密保存在 macOS 钥匙串，不会进入 Agent 对话上下文或生成代码；资源定义、调用审计、生成产物与用量统计均保存在本机，无云端账号与中转服务器。
- **出站与脱敏约束**：网关仅在向已登记端点发请求时注入鉴权，禁用跨主机重定向与代理继承，并拦截已知的响应凭证回显。
- **同账户共享范围**：开启直接授权后，同一 macOS 登录账户下能访问本机网关的程序共享该已批准范围；你可随时在资源编辑页收紧操作、停用模型、设限或撤销授权。若资源配置为明文 HTTP 端点，网关与上游间为明文传输。
- **当前阶段边界**：目前提供 Apple Silicon 开发预览版（尚未完成 Apple 公证）；Resource Manifest v1 覆盖 `none`、`bearer` 与 `apiKeyHeader` 鉴权以及常见 JSON/表单/媒体交付场景（OAuth、签名鉴权、multipart 文件上传等在后续扩展范围）；项目金额预算目前为软预警提示，硬拦截作用于资源级的每日次数、Token 阈值与单模型开关。

完整威胁模型与隔离边界请参阅 [安全说明](SECURITY.md) 与 [架构与威胁模型](docs/architecture.md)。

---

## 延伸文档

| 文档 | 内容 |
|---|---|
| [安装、升级与卸载](docs/install.md) | 完整安装、原位升级、回退、配置导入导出与卸载说明 |
| [Resource Builder 与 Manifest](docs/resource-manifest.md) | Agent 从文档创建与修订接口、异步任务及媒体交付规范 |
| [项目、计价与预算](docs/project-usage.md) | 工作目录项目归属、图库交互、多模态计费与月度预算说明 |
| [更新日志](CHANGELOG.md) | 各版本功能演进与修复记录 |
| [贡献与源码构建](CONTRIBUTING.md) | 本地编译、回归验收与添加服务商预设指南 |
| [文档索引](docs/README.md) | 架构设计、协议规范、实机验收与上游研究全量目录 |

---

## 致谢与许可

KeyPort 在开源生态基础上构建，部分能力集成或借鉴了以下项目，详见 [上游源码研究](docs/upstream.md) 与 [第三方归属](THIRD_PARTY_NOTICES.md)：

- [OneCLI](https://github.com/onecli/onecli)（Apache-2.0）：凭证注入变换、出站地址分类与响应脱敏规则
- [CC Switch](https://github.com/farion1231/cc-switch)（MIT）：服务商预设数据、MCP 局部合并适配与计费设计参考
- [Vercel Skills](https://github.com/vercel-labs/skills)（MIT）：本机 Agent Skill 探测与离线同步

本项目采用 [MIT License](LICENSE) 开源，完全免费。
