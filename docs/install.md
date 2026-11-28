# 安装、升级与卸载

## 安装和使用

在 Apple Silicon Mac 上解压候选包。将 `KeyPort.app` 放到 `~/Applications` 或 `/Applications`，只保留一个安装路径。打开应用后，在左下角启用后台服务。如系统要求批准，到「系统设置 → 通用 → 登录项与扩展」允许 KeyPort。

从「服务目录」选择服务商，或用「新建资源」输入自部署地址和 Token。「测试连接」会发一次只读请求。「保存并授权」后，在「资源」中复制 `keyport://api/…` 链接。「Agent 接入」可以按客户端同步 Skill 并选择是否配置 MCP。安装或更新后打开新的 Agent 会话。

开发候选包由本地构建和 ad-hoc 签名。公开发行包另需 Developer ID、公证和干净机器验证。仓库记录实测系统和相应证据。

## 在相同路径升级

先保存正在编辑的资源。保留旧版本应用和 `~/Library/Application Support/KeyPort-PoC` 的本地备份，退出 KeyPort 和旧后台项，再用新文件覆盖原路径。启动后验证网关连接、资源 URI 和一项只读调用。

ad-hoc 更新会改变代码身份。macOS 可能拒绝新版网关访问旧钥匙串条目。如发生此情况，在原资源的菜单里选择「更新凭证」，保存后复验相同 URI。原有固定程序和按资源授权以原绑定为准。更新失败时回到旧应用和其数据备份，避免用旧版继续写入新版的运行状态。

## 卸载

在「Agent 接入」里卸载 KeyPort 的 Skill 和 MCP 配置，核对客户程序中的 KeyPort 项已经移除。在系统设置禁用 KeyPort 后台项，退出应用，再移除原应用。需要保留资源或回滚时，保留应用支持目录和名为 KeyPort 的钥匙串条目。彻底清除前在应用内退役资源，或按实际资源逐项确认后清理本地数据和钥匙串。

## 验证下载

安装候选目录附带 `SHA256SUMS.txt` 和 `SBOM.json`。切到该目录运行 `shasum -a 256 -c SHA256SUMS.txt`，解压后可用 `codesign --verify --deep --strict KeyPort.app` 核对包签名完整性。
