# 贡献指南

## 本机验证

在 Apple Silicon Mac 安装 Xcode Command Line Tools、Rust 1.100.1、Node 24、npm 和 Python 3.11 或更新版本。运行 `bash poc/scripts/verify.sh` 验证目录生成、Rust 与 Swift 单元边界、真实本机回环、签名和 Agent 配置合同。运行 `bash poc/scripts/candidate.sh` 验证压缩、解压及 SBOM。

打包后，运行 `python3 poc/tests/upgrade_trial.py .build/candidate/KeyPort-0.1.0-macOS-arm64.zip --evidence .build/upgrade-probe.json` 验证候选包原位替换及回退。可加 `--previous-app` 指向真实历史构建。试验只复制历史应用包，在临时目录安装，并使用合成数据库与媒体。

运行 `python3 poc/scripts/disk_image.py` 生成开发候选 DMG，并验证只读挂载、随包组件和 Applications 快捷方式。受控网关试验接受 `--app`，也可用 `--dmg` 从映像复制应用后运行。签名和公证独立验收，步骤见[macOS 分发与公证](docs/distribution.md)。

要验证隔离 XPC 生命周期和随包示例，运行 `python3 poc/scripts/agent_resource_trial.py --probe-only --evidence .build/gateway-probe.json`。已有 Codex 或 Claude Code 测试账户时，可移除 `--probe-only` 并按需给本轮 Codex MCP 工具预授权 `--mcp-codex`。试验验证程序回放是否真的取得新上游回执，原始会话与凭证不进入证据文件。

需要实际推理时，可为同一脚本增加 `--llama-server /path/to/llama-server --model-file /path/to/model.gguf`。脚本临时启动回环服务，使用合成 Token，核对上游拒绝无效凭证及每次业务回放新增生成 Token。保留 `--probe-only` 可独立验证网关和随包示例。测试服务和模型不随 App 打包。

提交中请注明用户行为变化、已有数据的兼容行为、所跑测试和未复验的环境。真实账户证据只上传经人工核对的字段白名单。真实 Token、签名媒体地址、原始会话和账户配置留在本机。

## 添加服务商或更新上游

[来源锁](upstreams.lock.json) 固定源码版本、许可和输入哈希。[服务目录规则](integrations/registry/sources.mjs) 仅接收显式允许的数据。添加地区、协议和 Base URL 时，在提交中提供正式文档、鉴权类型、模型列表或只读验证可用性。上游主机、鉴权或可执行依赖改变时附差异，重新核对许可范围。

运行 `python3 poc/scripts/check-upstreams.py` 从官方固定地址校验 OneCLI 和 CC Switch 文件、重放派生代码和目录生成，并核对 Vercel Skills npm 元数据与发布包哈希。首次运行需要联网，之后可用 `--offline` 从本机缓存重复核对。CI 保存同一命令的 JSON 输出。

无需编写接入代码的固定 GET 服务可提交到[声明式模板目录](integrations/registry/templates/)。从 GitHub 示例和 [JSON Schema](integrations/registry/template.schema.json) 开始。编译时还会检查 HTTPS 主机、鉴权名称和固定路径。

新增目录项后经 `npm ci --prefix integrations/registry` 安装生成依赖，再运行 `node integrations/registry/generate.mjs`。两次运行须产生相同内容。图标使用可归属的静态矢量素材，同时保留来源和许可证。第三方仓库的访问凭证、环境配置和推广数据不进入生成目录。

从锁定 OneCLI 源码根目录复查派生文件，用 `python3 integrations/onecli/extract.py /path/to/onecli --check`。修改 CC Switch 配置适配时同时验证同名条目、实际路径、用户配置并发修改和卸载范围。[源码证据](docs/upstream.md)
