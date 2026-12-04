# macOS 分发与公证

## 本地候选

按贡献指南构建 KeyPort 后，运行以下命令。在 `.build/disk-image/development/` 生成开发候选 DMG、校验和及验证回执。脚本以只读方式挂载映像，检查应用签名和 Applications 快捷方式，再复制应用并启动随包 Node 与 MCP 握手。

```sh
python3 poc/scripts/disk_image.py
```

可从 DMG 复制 `KeyPort.app` 到原先选择的安装路径。已安装旧版时，先按[原位升级步骤](install.md#在相同路径升级)保留表单和旧版备份。ZIP 继续用于脚本化原位替换。开发 DMG 使用本地 ad-hoc 构建，适用于开发验收。

CI 从同一份候选映像复制应用后验证隔离的网关和 Agent 配置。在已构建的仓库中可复验如下。

```sh
python3 poc/scripts/agent_resource_trial.py --probe-only \
  --dmg .build/disk-image/development/KeyPort-0.2.0-macOS-arm64-development.dmg \
  --evidence .build/gateway-probe.json
```

CI 使用同一份 macOS 26 构建的 DMG 和 ZIP，在 macOS 26 和 27 复验首次启动、同步 Codex 和一次本机调用。复验记录包含文件哈希、系统版本、签名应用内容一致性和随包程序运行结果。原位更新与换签另有隔离试验。macOS 15 继续跑现有 CI 回归。 [GitHub macOS 27 运行环境](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md)

2026 年 11 月 3 日至 12 月 3 日，macOS 26 和 27 合计占 Homebrew macOS 上报事件约 80%。旧系统按需复验，取消 13.5 专项验收。 [Homebrew 数据](https://formulae.brew.sh/analytics/os-version/30d/) · [构建 22 兼容性回执](evidence/build-22-macos-13.5.json)

```sh
python3 poc/scripts/disk_image.py --verify-image "$dmg" --archive "$zip"
```

## GitHub 更新通道

Sparkle 2.10.1 按官方归档 SHA-256 固定。应用内置发布公钥和 GitHub Appcast 地址。启动时只检查版本，点击下载图标后才开始安装。Sparkle 验证更新清单与 ZIP 签名，先校验再解包。进入重启前，网关等待已接受的调用处理完成，再停止后台进程。新应用恢复原已启用的后台项。

```sh
KEYPORT_STABLE_VAULT=1 \
KEYPORT_VAULT_BINARY="$HOME/Applications/KeyPort.app/Contents/MacOS/keyport-vault" \
KEYPORT_LAUNCHER_BINARY="$HOME/Applications/KeyPort.app/Contents/MacOS/keyport-launcher" \
bash poc/scripts/verify.sh
bash poc/scripts/candidate.sh
python3 poc/scripts/disk_image.py
python3 poc/tests/update_trial.py --stable-vault --evidence .build/stable-vault-upgrade.json
bash poc/scripts/release.sh
```

发布脚本复制候选 ZIP 和 DMG，重新核对校验和、构建号和包内签名文件，再用本机钥匙串中的 `org.keyport.release` 为原 ZIP 和 Appcast 生成签名。发布公钥须与应用内置公钥一致。发布验收和 GitHub 发布使用输出目录中的同一份 DMG 和 ZIP，以文件 SHA-256 对照验收回执。版本号与构建号递增，发布后核对 `releases/latest/download/appcast.xml` 和资产校验和。维护者应按组织约定备份更新签名身份。[Sparkle 发布说明](https://sparkle-project.org/documentation/publishing/)

公开开发预览在钥匙串中使用固定的 `keyport-vault` 组件。构建时核对 `poc/release/vault-v1.sha256`。如果当前编译器产出不同字节，使用 `KEYPORT_VAULT_BINARY` 指向以前验收过的同一组件。发布签名同时核准该组件、网关和桌面的代码摘要，组件仅通过私有进程管道和当前签名网关交换凭证。该授权随 `keyportd` 扩展属性进入 ZIP 和 DMG，打包时核对复制后的属性。Apple 对 ad-hoc 和普通自签名程序按代码摘要划分钥匙串访问，所以只更新桌面或网关时应复用同一组件。 [Apple Security 源码](https://github.com/apple-oss-distributions/Security/blob/main/securityd/src/clientid.cpp)

公开开发预览的后台任务运行固定的 `keyport-launcher`。它从发布签名验证网关后，在同一个进程和 Mach 服务上启动新版网关。构建与发布均核对 `poc/release/gateway-launcher-v1.sha256`。原位升级沿用上一份已验收的组件，按实际安装路径传入上述变量。正常升级验收由桌面经签名 Appcast 安装同一份候选 ZIP，从新版进程启动计时到桌面读取原资源，以及原资源取得只读上游回执。两项均须在 10 秒内完成。

ad-hoc 开发预览的桌面进程使用单独的库加载权利以载入随包的 Sparkle。网关、CLI、钥匙串组件和 Developer ID 应用继续启用库校验。 [Apple 库验证](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.cs.disable-library-validation)

## Developer ID 签名

准备有效的 Developer ID Application 签名身份和保存在本机钥匙串的 Notary Profile。将 `KEYPORT_SIGN_IDENTITY` 设置为本机证书的完整名称或 SHA-1，再执行以下命令。应用、网关、CLI、配置器与 Node 都启用 Hardened Runtime 并取得安全时间戳。生成签名 DMG 前会检查 Apple 证书链、同一 Team、时间戳和调试授权。签名 DMG 位于 `.build/disk-image/signed/`，状态为待公证。[Apple 的签名与打包要求](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution) · [时间戳和权限](https://developer.apple.com/documentation/security/resolving-common-notarization-issues)

```sh
KEYPORT_SIGN_TIMESTAMP=1 bash poc/scripts/build.sh
python3 poc/scripts/disk_image.py --developer-id "$KEYPORT_SIGN_IDENTITY"
```

## Apple 公证和发行前验收

由负责发行的账号提交最外层签名 DMG。将 `KEYPORT_NOTARY_PROFILE` 设为本机钥匙串中的配置名。保存提交返回的 ID，之后用同一个 ID 查询。收到 `Accepted` 后，将签名 DMG 复制到发布暂存目录，附加并验证公证票据，再计算最终文件哈希。[Apple 公证工作流](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow) · [磁盘映像的 Gatekeeper 检验](https://developer.apple.com/library/archive/technotes/tn2206/)

```sh
signed_image=.build/disk-image/signed/KeyPort-0.1.0-macOS-arm64-signed.dmg
xcrun notarytool submit "$signed_image" --no-wait --output-format json \
  --keychain-profile "$KEYPORT_NOTARY_PROFILE"
xcrun notarytool info "$KEYPORT_SUBMISSION_ID" --output-format json \
  --keychain-profile "$KEYPORT_NOTARY_PROFILE"
```

```sh
final_image=.build/release-staging/KeyPort-0.1.0-macOS-arm64.dmg
mkdir -p .build/release-staging &&
ditto "$signed_image" "$final_image" &&
xcrun stapler staple "$final_image" &&
xcrun stapler validate "$final_image" &&
spctl --assess --type open --context context:primary-signature --verbose=2 "$final_image" &&
shasum -a 256 "$final_image"
```

最终包在独立的 macOS 环境验证首次安装、Dock 图标、系统登录项、原位升级、关窗续用和卸载。公证回执、安装结果与候选验证分别记录。
