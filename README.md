# KeyPort

**给 Agent 发一条资源链接，它就能调用你授权的付费 API。密钥留在你的 Mac。**

很多人把 API Key 直接粘进聊天，密钥就进了模型上下文。存进 `.env` 再让 Agent 读，密钥也可能跟着工具结果进入上下文。这并不安全，Agent 应当拥有使用密钥的能力，而不是拥有密钥本身。

你需要一个直接由你来管理的 Agent 密钥库凭证代理! 装好 KeyPort 后，你只需在应用里录入一次 API Key，由 macOS 钥匙串加密保存在本机。以后把任务和 `keyport://api/my-service` 这样的链接发给已接入的 Agent。

Agent 会通过 KeyPort CLI 或 MCP 调用接口。本地网关核对授权，在向配置好的 API 发请求时才加入密钥。Agent 拿到调用结果，密钥无需进入对话、工具参数或生成的代码。

KeyPort 是一个免费、开源的本地优先 Mac 应用。你可以把自己订阅的 API、自部署模型和内部服务交给 Codex、Claude Code 或 OpenCode，在不同项目里复用同一条资源链接。

[下载最新 DMG](https://github.com/lorinefeng/keyport/releases/latest) · [安装指南](docs/install.md) · [更新日志](CHANGELOG.md)

## 支持哪些 Mac？要付费吗？

目前提供 **Apple Silicon（M 系列）** 的开发预览版，要求 **macOS 13 或更新版本**。安装包尚未通过 Apple 公证。装好后，应用可以在启动时检查更新，发现新版后从窗口左下角安装。

KeyPort 本身免费，采用 MIT 许可证，无需注册账号。外部 API 可能按用量计费，Agent 客户端的订阅也由各自的提供方管理。[许可证](LICENSE)

## 先跑一次，不用准备 API Key

1. 在发布页下载文件名以 `-macOS-arm64-development.dmg` 结尾的安装包，把 KeyPort 拖到「应用程序」并打开。如果 macOS 要求允许后台服务，按应用提示打开「登录项与扩展」。[最新发布](https://github.com/lorinefeng/keyport/releases/latest)
2. 打开 KeyPort 的「Agent 接入」，在你的客户端旁边点「同步」。客户端装好或更新 Skill 后，建议开一个新会话。
3. 从「资源」页复制内置的 `keyport://api/studio-demo`，发给 Agent。

   > 用 `keyport://api/studio-demo` 读取演示目录，告诉我返回了什么。

演示资源在本机运行。如果看到工作室信息和一条回执，调用已经经过 KeyPort 网关。

「Agent 接入」支持同步 **Codex、Claude Code、OpenCode、DeepSeek Harness 和 WorkBuddy**。DeepSeek Harness 使用 Skill 和本机 CLI，其余四款也支持同步本地 MCP。你的客户端没出现在列表里，可以点「安装提示词」，复制给它按自身的 Skill、MCP 或终端能力接入。[客户端验证记录](docs/validation.md)

## 接入你自己的 API

在「资源 → 新建资源」选一个服务商预设，例如 OpenAI、MiniMax、火山引擎、腾讯云、xAI 或 GitHub。预设会填好地址和鉴权方式。接自部署模型或内部服务时选「自定义 API」，填 URL 和 API Key。支持 HTTP 和 HTTPS，公网、内网、本机地址都能填。无需鉴权的服务可以把 Key 留空。

- 点「测试连接」先确认地址可用。OpenAI 兼容模型服务可以读取可用模型列表。自定义 API 可以在高级设置中添加操作，或导入 OpenAPI 3.x JSON 中支持的 GET 和 JSON POST 操作。
- 保存后复制资源链接。有固定用途的资源可以在保存时授权，也可以稍后调整允许的操作、有效期和每日调用次数。调用记录在本机可查，关掉窗口后网关仍可用。

## 网关怎么保护密钥？

资源链接用于在这台 Mac 上找到配置，真正的调用权限由你在 KeyPort 里设置。网关只向已登记的端点发请求，拒绝跨主机重定向，并拦截已识别的凭证回显。Agent 可以查看操作、参数和文档，业务脚本也可以调用 KeyPort CLI，沿用同一份授权。

开启直接调用后，同一 macOS 登录账户下、能访问本机网关的程序可以使用获准的操作。你可以在资源编辑页撤销授权。HTTP 端点与网关之间采用明文传输。[安全边界](SECURITY.md)

## 在终端或脚本里用

下面以安装到「应用程序」为例。用 `list` 查看资源，再用 `describe` 查参数和操作。[Node 脚本示例](poc/examples/read-studio.mjs)

```sh
kp=/Applications/KeyPort.app/Contents/MacOS/keyport-cli
"$kp" list
"$kp" describe keyport://api/studio-demo
"$kp" invoke keyport://api/studio-demo inspect
```

继续阅读 [贡献与源码构建](CONTRIBUTING.md) · [文档索引](docs/README.md) · [上游源码研究](docs/upstream.md) · [第三方归属](THIRD_PARTY_NOTICES.md)
