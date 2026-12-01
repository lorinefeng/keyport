# KeyPort

在 macOS 上把外部 API 保存为可授权的本地资源。导入时选择服务、录入凭证并保存授权。把形如 `keyport://api/vidu` 的引用交给 Agent，它就能查询操作说明并在授权范围内调用。关闭窗口后，本地网关继续服务，授权可在资源编辑栏撤销。

KeyPort 0.2 面向 Apple Silicon macOS 13 或更新版本。首次安装或从 0.1 升级时下载开发预览 DMG，将应用放在同一个安装路径。0.2 起可以从设置管理版本检查。开发预览尚未通过 Apple 公证。[GitHub Releases](https://github.com/lorinefeng/keyport/releases) · [文档索引](docs/README.md)

## 本地运行

源码构建需要 Xcode Command Line Tools、Rust/Cargo、Node 24 与 npm、Python 3.11 或更新版本。应用包已包含 Agent 同步所用运行时。

```sh
bash poc/scripts/verify.sh
bash poc/scripts/candidate.sh
```

在「新建资源」中勾选「允许本机 Agent 直接调用」，点击「保存并授权」一次。已同步的 Agent 和同一登录用户下的程序可以调用许可操作。日额度按资源和操作计算。

从「新建资源」选择「自定义 API」或「自部署模型（OpenAI 兼容）」，填写 API URL 和 Token 即可保存。资源标识从域名或 IP 自动生成。文档和其他鉴权方式在「高级设置」中选填。地址支持 HTTP、HTTPS、显式端口、公网、私网或本机地址。「测试连接」只查询数据，无需先保存。模型资源填基础地址，例如 `http://192.168.1.12:8080/v1`，测试会读取模型列表，保存后 Agent 可用 `models` 和 `chat`。服务目录提供厂商和地区预设。

首次安装、后台授权、更新及卸载见[安装指南](docs/install.md)。应用保持同一路径与名称，以便系统关联 Dock 图标、后台项和钥匙串。

```sh
"$HOME/Applications/KeyPort.app/Contents/MacOS/keyport-cli" list
"$HOME/Applications/KeyPort.app/Contents/MacOS/keyport-cli" describe keyport://api/studio-demo
"$HOME/Applications/KeyPort.app/Contents/MacOS/keyport-cli" invoke keyport://api/studio-demo inspect
```

「Agent 接入」可为检测到的 Codex、Claude Code、OpenCode、DeepSeek Harness 和 WorkBuddy 安装、更新或卸载 Skill，并同步已适配的 MCP。其他客户端可复制安装提示词交给 Agent。演示资源使用每个 Gateway 进程单独生成的合成凭证，通过本机 Unix socket 调用独立的 HTTP 测试服务并返回随机回执。

预授权资源可从业务程序直接调用 CLI。需要固定版本授权时，程序可参考 [Node 示例](poc/examples/read-studio.mjs)。提交后，桌面会显示程序源码、摘要、操作和参数供审阅。首次授权后约 8 秒由后台执行。可用返回的 ticket 查询处理结果。

```sh
"$HOME/Applications/KeyPort.app/Contents/MacOS/keyport-cli" propose keyport://api/studio-demo inspect '{}' poc/examples/read-studio.mjs
```

KeyPort 自有代码采用 MIT 许可证。[第三方归属](THIRD_PARTY_NOTICES.md) · [源码复用报告](docs/upstream.md) · [贡献指南](CONTRIBUTING.md) · [安全边界](SECURITY.md)
