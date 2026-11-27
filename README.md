# KeyPort

在 macOS 上把外部 API 保存为可授权的本地资源。导入时选择服务、录入凭证、勾选「最大授权范围」并保存。把形如 `keyport://api/vidu` 的引用交给 Agent 后，它就能查询操作说明并直接调用。关闭窗口后，本地网关继续服务。可以随时在资源卡上撤销授权。

这是首阶段研究原型。已验证的能力、开发构建限制和真实媒体验收记录在[研究索引](docs/README.md)。

## 本地运行

在 Apple Silicon Mac 上安装 Xcode Command Line Tools 与 Node 24 或更高版本。启动器目前识别 Homebrew 的两个标准路径。构建会使用系统 Swift、SQLite、Security 和 libcurl。

```sh
poc/scripts/build.sh
poc/scripts/test.sh
```

在「添加资源」中勾选「最大授权范围」，点击「保存并授权」一次。本机 Agent 和业务程序随后可用该 URI 直接调用限定操作。资源卡可以撤销授权；未勾选时沿用按请求审批。

从「新建 API 资源」选择「自定义 API」或「自部署模型（OpenAI 兼容）」，填写 API URL 和 Token 即可保存。资源标识从域名或 IP 自动生成，文档和自定义请求头在「高级设置」中选填。地址支持公网 HTTPS 和受信私网的 IPv4 HTTP/HTTPS。「测试连接」只查询数据，无需先保存。模型资源填基础地址，例如 `http://192.168.1.12:8080/v1`，测试会读取模型列表，保存后 Agent 可用 `models` 和 `chat`。

首次安装时将生成的 `.build/KeyPort.app` 复制到用户的 Applications 目录，启动后点击「启用后台服务」。macOS 如要求批准后台项，在系统设置中允许 KeyPort。保持安装路径稳定。本地 ad-hoc 签名会随二进制内容变化，更新前请阅读[签名与生命周期说明](docs/architecture.md)。

```sh
"$HOME/Applications/KeyPort.app/Contents/MacOS/keyport-cli" list
"$HOME/Applications/KeyPort.app/Contents/MacOS/keyport-cli" describe keyport://api/studio-demo
"$HOME/Applications/KeyPort.app/Contents/MacOS/keyport-cli" invoke keyport://api/studio-demo inspect
```

「Agent 接入」可以按客户端安装、更新、卸载 Skill，并可选择同步 MCP。演示资源使用每个 Gateway 进程单独生成的合成凭证。它会通过本机 Unix socket 连接独立的 HTTP 测试服务，返回该次请求的随机回执。Vidu 与 Custom 资源只从桌面录入凭证。

预授权资源可从业务程序直接调用 CLI。需要固定版本授权时，程序可参考 [Node 示例](poc/examples/read-studio.mjs)。提交后，桌面会显示程序源码、摘要、操作和参数供审阅。首次授权后约 8 秒由后台执行。可用返回的 ticket 查询处理结果。

```sh
"$HOME/Applications/KeyPort.app/Contents/MacOS/keyport-cli" propose keyport://api/studio-demo inspect '{}' poc/examples/read-studio.mjs
```

KeyPort 自有代码采用 MIT 许可证。上游材料及来源见[第三方说明](docs/upstream.md)。
