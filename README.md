# KeyPort

**给 Agent 发一条资源链接，它就能调用你授权的付费 API。密钥留在你的 Mac。**

很多人把 API Key 直接粘进聊天，密钥就进了模型上下文。存进 `.env` 再让 Agent 读，密钥也可能跟着工具结果进入上下文。这并不安全，Agent 应当拥有使用密钥的能力，而不是拥有密钥本身。

你需要一个直接由你来管理的 Agent 密钥库凭证代理! 装好 KeyPort 后，你只需在应用里录入一次 API Key，由 macOS 钥匙串加密保存在本机。以后把任务和 `keyport://api/my-service` 这样的链接发给已接入的 Agent后，它们会通过 KeyPort CLI 或 MCP 调用接口。本地网关核对授权，在向配置好的 API 发请求时才加入密钥。Agent 会拿到调用结果，而密钥则不会进入对话、工具参数或生成的代码。

KeyPort 是一个免费、开源的本地优先 Mac 应用。你可以把自己订阅的 API、自部署模型和内部服务交给 Codex、Claude Code 或 OpenCode，在不同项目里复用同一条资源链接。

[下载最新 DMG](https://github.com/lorinefeng/keyport/releases/latest) · [安装与首次打开](#安装与首次打开) · [更新日志](CHANGELOG.md)

## 支持哪些 Mac？要付费吗？

GitHub 上的开发预览版面向 **Apple Silicon（M 系列）**。装好后，应用可以在启动时检查更新，发现新版后从窗口左下角安装。v0.4.5 起，网关更新会沿用已迁移的凭证和授权。 [升级验收](docs/evidence/build-26-stable-vault-upgrade.json)

**KeyPort 本身完全免费，采用 MIT 许可证，无需注册账号。** [许可证](LICENSE)

KeyPort 本地优先。API Key 由 macOS 钥匙串加密保存，资源配置、授权和调用记录放在你的 Mac 上。维护者也在自己的 Mac 上持续维护与使用这款应用，实测过 GitHub 安装、原位更新、关闭窗口后继续调用等等场景闭环。[验收记录](docs/validation.md) · [安全边界](SECURITY.md)

## 安装与首次打开

GitHub 上的开发预览版使用 ad-hoc 签名，因此首次打开时，macOS 可能提示「无法验证开发者」或「Apple 无法检查是否包含恶意软件」。这是这类安装包的预期拦截。确认下载来源并核对文件后，可以在系统设置里单独允许 KeyPort。[Apple 的打开说明](https://support.apple.com/zh-cn/102445)

### 核对下载的 DMG

从同一个 GitHub Release 下载 `-macOS-arm64-development.dmg` 和 `SHA256SUMS.txt`。把两个文件放在「下载」目录。如果下载的是其他版本，把下面的文件名换成实际下载的名称。[最新发布](https://github.com/lorinefeng/keyport/releases/latest)

```sh
cd "$HOME/Downloads"
dmg='KeyPort-0.6.2-macOS-arm64-development.dmg'
awk -v dmg="$dmg" '$2 == dmg {print}' SHA256SUMS.txt | /usr/bin/shasum -a 256 -c -
```

看到 DMG 文件名后跟着 `OK`，就可以继续。校验失败或找不到对应记录时，重新下载同一版本的两个文件。SHA-256 校验可以确认下载的文件与发布记录一致。

### 允许 KeyPort 打开

1. 打开 DMG，将 `KeyPort.app` 拖到「应用程序」，再从「应用程序」打开一次。也可以用终端发起第一次打开。

   ```sh
   open -a /Applications/KeyPort.app
   ```

2. 遇到上面两类提醒时，关闭提示，打开「系统设置 → 隐私与安全性」。向下找到 KeyPort，点击「仍要打开」，再确认「打开」。系统会为 KeyPort 保存单独的例外。若提示应用已损坏或会损坏电脑，先停止打开并核查安装包。

复制到「应用程序」后，也可以用下面的命令检查应用包的签名完整性。

```sh
/usr/bin/codesign --verify --deep --strict --verbose=2 /Applications/KeyPort.app
```

打开应用后，如果 macOS 另有后台服务权限提示，按 KeyPort 的提示前往「登录项与扩展」允许后台运行。[完整安装指南](docs/install.md)

## 先跑一次，不用准备 API Key

1. 按[安装步骤](#安装与首次打开)打开 KeyPort。
2. 打开 KeyPort 的「Agent 接入」，在你的客户端旁边点「同步」。同步完成后，卡片会显示一条免费本机试用回执，表示调用已通过该客户端配置和 KeyPort 网关。
3. 接入自己的 API 后，开一个新 Agent 会话，把资源链接和你想做的事一起发给它。

「Agent 接入」支持同步 **Codex、Claude Code、OpenCode、DeepSeek Harness 和 WorkBuddy**。DeepSeek Harness 使用 Skill 和本机 CLI，其余四款也支持同步本地 MCP。你的客户端没出现在列表里，可以点「安装提示词」，复制给它按自身的 Skill、MCP 或终端能力接入。[客户端验证记录](docs/validation.md)

## 接入你自己的 API

在「资源 → 新建资源」选一个服务商预设，例如 OpenAI、MiniMax、火山引擎、腾讯云、xAI 或 GitHub。预设会填好地址和鉴权方式。接自部署模型或内部服务时选「自定义 API」，填 URL 和 API Key。支持 HTTP 和 HTTPS，公网、内网、本机地址都能填。无需鉴权的服务可以把 Key 留空。

- 点「测试连接」先确认地址可用。OpenAI 兼容模型服务可以读取可用模型列表。自定义 API 可以在高级设置中添加操作，或导入 OpenAPI 3.x JSON 中支持的 GET 和 JSON POST 操作。
- 保存后复制资源链接。有固定用途的资源可以在保存时授权，也可以稍后调整允许的操作、有效期和每日调用次数。调用记录在本机可查，关掉窗口后网关仍可用。

做图、视频或语音时，可在「生成状态与资产」查看进度和产物。持续工作可由 Agent 按工作目录发现或申请创建项目。点项目文件夹可浏览图片和视频首帧，并在访达定位原文件。在「用量统计」可按项目查看费用、管理操作价格和设置月度预算预警。 [项目与用量说明](docs/project-usage.md)

遇到下载中断，从有任务编号的回执查询原任务即可。换机或分享配置时，在「资源 → 配置」导出 JSON。另一台 Mac 导入后保留资源链接、操作定义和授权设置，凭证在新设备的钥匙串录入。 [使用说明](docs/install.md)

## 网关怎么保护密钥？

资源链接用于在这台 Mac 上找到配置，真正的调用权限由你在 KeyPort 里设置。网关只向已登记的端点发请求，拒绝跨主机重定向，并拦截已识别的凭证回显。Agent 可以查看操作、参数和文档，业务脚本也可以调用 KeyPort CLI，沿用同一份授权。

开启直接调用后，同一 macOS 登录账户下、能访问本机网关的程序可以使用获准的操作。你可以在资源编辑页撤销授权。HTTP 端点与网关之间采用明文传输。[安全边界](SECURITY.md)

## 在终端或脚本里用

下面以安装到「应用程序」为例。`doctor` 发起免费本机调用。用 `list` 查看资源，再用 `describe` 查参数和操作。 [Node 脚本示例](poc/examples/read-studio.mjs)

```sh
kp=/Applications/KeyPort.app/Contents/MacOS/keyport-cli
"$kp" doctor
"$kp" list
"$kp" describe keyport://api/my-service
```

## 让 Agent 根据文档接入 API

打开「新建资源 → 让 Agent 接入」，贴上官方文档链接，或只写服务商名称。复制提示词到能访问这台 Mac 的 Agent。它会查文档、整理接口定义并提交，KeyPort 会弹出授权窗口。填入 API Key 并确认，Agent 就能继续。没有同步 Skill 的本机 Agent 也可按提示词调用 CLI。 [规范与复验](docs/resource-manifest.md)

继续阅读 [贡献与源码构建](CONTRIBUTING.md) · [文档索引](docs/README.md) · [上游源码研究](docs/upstream.md) · [第三方归属](THIRD_PARTY_NOTICES.md)
