# 安装、升级与卸载

## 安装和使用

v0.4.4 开发预览适用于 Apple Silicon Mac，发布包已在 macOS 26 和 27 复验首次启动和 Agent 接入。将 `KeyPort.app` 放到 `~/Applications` 或 `/Applications`，只保留一个安装路径。打开后，KeyPort 会自动连接后台服务。如系统要求批准，到「系统设置 → 通用 → 登录项与扩展」允许 KeyPort。 [安装验收](evidence/build-25-hosted-release.json)

使用 DMG 时，挂载后将应用拖到 Applications 快捷方式，或者复制到先前使用的安装路径，再从该路径打开。签名与公证的发行流程见[macOS 分发与公证](distribution.md)。

每次启动和原位更新后，KeyPort 都会自动确认网关可用。已保存的资源会在连接成功后出现。若 macOS 显示后台服务待允许，侧栏会提供登录项设置入口。

开发预览原位重装后，若 launchd 报 `EX_CONFIG` 且日志有 `copy_bundle_path`，可刷新已安装应用的 Launch Services 登记并重新打开 KeyPort。以下命令以用户目录安装为例，安装在 `/Applications` 时改用实际路径。[v0.2.0 实测](evidence/build-12-remote-release.json)

```sh
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$lsregister" -u "$HOME/Applications/KeyPort.app"
"$lsregister" -f "$HOME/Applications/KeyPort.app"
```

在「新建资源」选择服务商，或填入自部署地址和 Token。「测试连接」发送一次只读请求。「保存并授权」后，在「资源」中复制 `keyport://api/…` 链接。「Agent 接入」可以同步 Skill 和已适配的 MCP。找不到客户端时，点「安装提示词」并复制给该 Agent。安装或更新后打开新的 Agent 会话。

「Agent 接入」分别显示 Skill 和 MCP 的状态。Codex 在受限会话中可通过 MCP 访问网关。客户端自己的工具许可由该客户端处理。发现同名 MCP 配置时，KeyPort 会将冲突显示在对应客户端卡片内，并在卸载时保留用户的配置。

同步完成后可查看免费本机试用回执。进一步排查时，`keyport doctor` 或 `keyport_doctor` 会调用本机示例，附上资源 URI 则检查该资源的连接和钥匙串状态。「设置 → 关于」可导出脱敏诊断。「设置 → 本机历史」列出历史留存和待批期限。逐笔调用明细保留 90 天，到期后保留额度汇总和重复调用识别。待确认的请求仍可查询。

「生成状态与资产」按资源展示调用进度和产物。视频点击首帧即可在原位播放。需要文件时点「在访达显示」。带上游任务编号的调用可从原回执继续查询。

换机或分享时，在「资源 → 配置」导出全部资源，可在资源编辑页单独导出。新设备导入时先确认列表，原有同名资源会跳过。导入保存 URI、接口定义和授权设置，之后在新 Mac 录入本机 API Key 并启用所需授权。

从 0.4.3 起，KeyPort 启动时会自动更新原先由它同步的 Skill，并核对已配置的 MCP。同一路径升级后，MCP 客户端连接的是这里的新版 CLI。已运行的会话何时加载更新由客户端决定。手动修改的 Skill、未接入的 Agent、客户端里已关闭或自行配置的 MCP 保留原状。

构建 11 中，点击资源行的铅笔打开右侧编辑栏。可修改显示名称和受支持资源的 Base URL，也可更新 Token。Token 留空时沿用已保存的凭证。模型资源打开编辑栏后自动获取模型，修改连接信息后刷新列表，也可手动点击「获取模型列表」。修改地址需为新地址填写 Token，保存后在编辑栏重新设置授权范围。

可以在同一侧栏选择允许的操作、有效期及每日总次数，或撤销直接授权。资源行的省略号菜单提供「测试连接」「查询用量」和红色「删除」。查询用量打开该资源的本机调用记录。删除会停用原资源引用，该标识不可复用。

GitHub 上的开发预览使用 ad-hoc 签名。Apple 公证发行另需 Developer ID 和干净机器验证。仓库记录实测系统和相应证据。

0.2.0 起，设置中可选择主题、管理登录时启动及关闭窗口后的菜单栏行为，或关闭自动检查版本。默认在启动时检查。检测到新版本后，左下角显示圆形下载按钮，点击后安装并重启。首次安装 0.2.0 或从 0.1 迁移时使用同一路径替换应用。

0.3.0 候选版将服务商候选放进「资源 → 新建资源」。自定义资源可用 URL 和可选 Key 保存，「测试连接」在同一侧栏显示结果。要为自定义 API 补充固定操作，展开高级设置，或在已保存资源的编辑栏导入 OpenAPI 3.x JSON。导入界面会列出可导入的固定 GET 与 JSON POST 操作，并说明跳过的项目。

## 在相同路径升级

先保存正在编辑的资源。保留旧版本应用和 `~/Library/Application Support/KeyPort-PoC` 的本地备份，退出 KeyPort 和旧后台项，再用新文件覆盖原路径。启动后验证网关连接、资源 URI 和一项只读调用。

从仓库进行候选验收时，可用 Python 3.11 及以上运行以下预检。预检校验压缩包的 SHA-256、应用签名和 bundle ID，并报告前台与后台状态。默认目标为 `~/Applications/KeyPort.app`。安装位置为 `/Applications` 时，加 `--system`。

```sh
python3 poc/scripts/upgrade.py .build/candidate/KeyPort-0.1.0-macOS-arm64.zip
```

保留表单数据并退出前台，在系统登录项设置停止后台。预检通过后，加 `--apply` 原位替换。替换前会在 `~/Library/Application Support/KeyPort-Upgrade` 保留旧应用 ZIP、校验和及现有 SQLite 快照。替换后的应用校验失败时会恢复旧包。替换成功后，手动打开同一路径的 KeyPort。

需要退回旧应用时，选择对应备份中的 ZIP，用 `--apply --rollback` 执行同一原位操作。应用包回退保留当前数据库与媒体。需要恢复旧数据库时，使用备份中的 SQLite 快照，并重新核对钥匙串条目和资源授权。

`v0.3.1 → v0.4.0` 原位更新后，如果 KeyPort 持续显示「正在连接网关」，可以保留窗口开启，运行下面的命令卸载当前用户会话里的旧网关登记。等 KeyPort 自动重新注册，状态应恢复为「网关已连接」。该命令只作用于 KeyPort 的后台进程登记。

```sh
launchctl bootout "gui/$(id -u)/org.keyport.poc.gateway"
```

ad-hoc 更新会改变代码身份。macOS 拒绝新版网关访问旧条目时，在资源编辑栏选择「恢复钥匙串访问」。系统若提供「始终允许」，可选择它以便网关在后台继续读取。KeyPort 会复查资源凭证与原有直接授权能否后台读取，并保留 URI、操作范围和用量。每个受保护条目由系统单独处理。 [Apple 钥匙串访问说明](https://support.apple.com/en-gb/guide/mac-help/kychn002/26/mac/26)

条目缺失时使用「更新凭证」，按需重新设置授权。旧版批准的固定程序使用独立钥匙串条目，升级后如受系统限制，需在桌面重新批准所需程序。

构建 4 和早期构建 6 的资源格式经过兼容回归。换凭证沿用原 URI，保留当天用量。新增的操作按其权限单独处理。测试使用隔离的合成钥匙串记录，正式安装仍涉及系统对新签名的确认。

构建 7 写入的直接授权使用新版钥匙串格式，旧网关会拒绝按旧规则放行。回滚时用对应版本的数据备份，逐项复验直接授权。需要在旧版继续使用某项资源时，按该版本的授权界面确认权限。

## 卸载

在「Agent 接入」里卸载 KeyPort 的 Skill 和 MCP 配置，核对客户程序中的 KeyPort 项已经移除。在系统设置禁用 KeyPort 后台项，退出应用，再移除原应用。需要保留资源或回滚时，保留应用支持目录和名为 KeyPort 的钥匙串条目。彻底清除前在应用内删除资源，或按实际资源逐项确认后清理本地数据和钥匙串。

## 验证下载

安装候选目录附带 `SHA256SUMS.txt` 和 `SBOM.json`。切到该目录运行 `shasum -a 256 -c SHA256SUMS.txt`，解压后可用 `codesign --verify --deep --strict KeyPort.app` 核对包签名完整性。
