# KeyPort 本机验收

## v0.5.3 界面语言、接口结构与模型勾选

| 验收项 | 通过条件 | 本轮结果 |
|---|---|---|
| 旧功能 | 资源、授权与额度、Agent 同步、任务回执和产物链路无回归 | `verify.sh` 53 项全部通过，0 项失败。 |
| 界面语言 | 简体中文、繁體中文、English 三种语言各自完整、互不混用，切换后立即生效 | 词条 466 条、英文单数 19 条，全部由 DeepSeek Flash 翻译。`localization.py` 核对每个词条都有两种译文、繁體译文无简体字、占位符一致、界面里没有未归类的中文文案；变异测试确认它能抓到词条表和单数表的 5 种错误。`LocalizationLookup` 核对三种语言下的查询结果。隔离应用在三种语言下各截图一次。 |
| 接口结构 | 同一服务商的不同渠道，能力差异能从编辑页看到 | 隔离网关接入同一服务商的文本、图像两个 Manifest 渠道和一个内置渠道。编辑页显示服务名、Base URL、文档、鉴权、结构版本和每项操作；图片操作显示文件来源 `内嵌 /data/*/b64_json · image/png`、大小上限和枚举字段。 |
| 模型勾选 | 默认全选；取消勾选并保存后下一次调用即被拦截；重新勾选后恢复 | 界面取消两个模型并保存后，对话调用返回 `model_excluded`，未取消的模型照常调用，图片操作里被停用的模型同样被拦截。重新打开保持取消；重新勾选一个并保存后立即可用，另一个继续被拦截。 |
| 恢复通道 | 模型列表读不到时，已停用的模型仍能重新勾选 | 上游模型列表返回 503 时，编辑页只列出已停用的模型并说明原因，勾选框可用。 |
| 测试连接 | 行内「测试连接」固定探测 Base URL，与 Manifest 结构无关 | Agent 修订 Manifest（把模型列表操作改成写操作、新增一项探测操作）后，行内测试仍显示「连接成功」，上游只收到一次对 Base URL 的 GET。凭证错误时显示「地址可达，凭证未确认（HTTP 401）」。 |

实机试验用独立的 bundle id、launchd 作业和数据目录，界面操作由试验包内的辅助功能树完成（与用户点击走同一条路径），不读取也不改动已安装的 KeyPort。试验结束后没有遗留进程、作业或钥匙串条目。证据在 `docs/evidence/build-43-structure-models.json` 和同名的五张截图。

复验命令如下。

```sh
KEYPORT_STABLE_VAULT=1 KEYPORT_VAULT_BINARY="$HOME/Applications/KeyPort.app/Contents/MacOS/keyport-vault" KEYPORT_LAUNCHER_BINARY="$HOME/Applications/KeyPort.app/Contents/MacOS/keyport-launcher" bash poc/scripts/verify.sh
python3 poc/tests/structure_trial.py
```

实机试验脚本是 `poc/tests/structure_trial.py`，驱动是 `poc/tests/StructureTrialDriver.swift`；证据和截图输出到 `.build/structure-trial/evidence/`。正式安装包的原位升级、DMG 复制启动和付费出图仍需在发版时复验。

## v0.5.2 凭证复用与产物落盘候选

| 验收项 | 通过条件 | 本轮结果 |
|---|---|---|
| 旧功能 | 资源、授权与额度、Agent 同步、任务回执和产物链路无回归 | v0.5.1 基线与候选各通过 48 项。正式安装的 v0.5.1 用原火山凭证读到 50 个模型，含 Seedream 5.5。 |
| 凭证连续性 | 同一 Base URL 和鉴权复用已保存凭证。拒绝不同路径、不同鉴权和过期的来源快照，维持原引用及授权 | 隔离 CLI、MCP 与管理 XPC 回归通过。原生面板显示「验证身份并授权」，隐藏密钥输入框，取消后关闭。新资源跨网关重启保留，票据清理也保留已就绪资源。 |
| 图片交付 | 透明 PNG 可解码，回执、资产页与本机文件一致。工具回复省略 Base64 | 5,262,776 字节 Base64 解码为 3,947,080 字节 PNG。文件哈希与原字节一致，macOS 生成的缩略图保留 Alpha。另一个 21,772,896 字节 PNG 也通过。 |
| 大文件与失败路径 | 大文件写入磁盘，原任务不重复提交；普通 JSON 仍限 1 MiB | 513 MiB 视频下载与 SHA-256 通过。原任务仅查询和下载；私有链接 403、异常编码和单操作显式限额均有诊断。 |
| 安装包 | 从 DMG 复制应用后实际组件可启动 | 开发 DMG 通过只读挂载、复制、MCP、固定启动组件和钥匙串组件检查。 |

隔离试验的强制网关重启耗时 10.05 秒，重启后的 30 次资源读取 p95 为 12.71 毫秒。本机曾报告消失的方舟 `-2` 与 `-3` 记录均已退役，`-3` 仍有就绪申请回执。本轮实网上游验证了火山模型列表。付费 Seedream 出图、Touch ID 或登录密码的本人确认，以及正式版原地升级耗时仍需复验。

复验命令如下。

```sh
bash poc/scripts/verify.sh
python3 poc/scripts/agent_resource_trial.py --probe-only \
  --dmg .build/disk-image/development/KeyPort-0.5.2-macOS-arm64-development.dmg \
  --evidence .build/v052-regression.json
python3 poc/scripts/provisioning_trial.py --credential-reuse --evidence .build/v052-provisioning-ui.json
```

## v0.5.1 界面与动效

- **主题。** 深色外观固定为机械配色，浅色外观可在设置里选海盐、森雾、雾玫、晴空。五个主题下逐页截图核对六个页面；990×671 和 1440×900 两种窗口尺寸下，标题、操作按钮、筛选轨道、搜索框与表格的左右缘相差不超过 1.5 点。页头高度内，侧栏和页头之间只有一条细线，侧栏右上角为直角。
- **减少动态效果。** 用启动参数 `-KeyPortReduceMotion YES` 走这条路径：编辑栏直接出现在最终位置，选中底直接落在「设置」上，没有位移和过冲。
- **换页过渡。** 起初的写法让新页带位移淡入，整页在动画的每一帧重排。改为由页面自身状态驱动、只动透明度和渲染变换后，画面经切换瞬间的连续截图核对正确。
- **性能。** 用同一份数据、同一窗口位置，按每 0.6 秒一次的固定节奏测量主线程帧间隔超过 1.5 帧的比例。数字来自各一个进程内探针的一次测量，没有重复取样。

  | 操作 | v0.4.8（构建 40） | v0.5.1（构建 41） |
  |---|---|---|
  | 换页 | 3.90% | 5.22% |
  | 明暗互换 | 6.07% | 5.64% |
  | 浅色互换 | 没有这项功能 | 8.75% |
  | 空闲 | 0.32% | 0.60% |

- **未达到的目标。** 浅色之间互换配色时，同为浅色，SwiftUI 不会重新解析动态颜色，只能按房间编号重建整窗视图树，每次切换有一帧约 200 毫秒的停顿（p95 帧间隔 49.5 毫秒，最大 212.8 毫秒），由 0.28 秒的交叉淡化盖住。试过不重建视图树、让窗口直接重画和给每间房一个命名外观三种做法，前两种切换后颜色没有变化，第三种没有编译通过，都没有采用。1% 的卡顿目标没有达到，v0.4.8 本身也没有达到。
- **无障碍与回归。** 26 个无障碍名称和快捷键仍在源码里。回归脚本按名称查找「连接并授权」「取消申请」「接入 API 资源」，并确认界面不出现「确认更新」。单元测试、集成测试和重定向测试全部通过。

## v0.4.7 回归

- 调用回执使用 24 组固定种子的组合，涵盖状态、渠道、旧版单产物、最新产物和轮询。核对筛选、同一渠道多批归档、单条恢复、归档重试及撤销。归档前后比对原始回执、幂等标识以及累计 Token 和预留。历史明细清理须保留已归档和刚恢复的记录。
- 连接测试等待上游时，逐一读取五种资产快照，以及网关健康状态、公共回执和原任务。收紧权限或撤销后，已排队的请求须在出站前拦截。
- Sparkle 使用隔离的签名清单和实际 ZIP。覆盖进度、断线重试、编辑中等待、原位更新和签名错误。另用限速签名更新检查原生胶囊的填充、滚动数字和取消动作。
- 从签名候选 DMG 复制并启动实际随包组件。针对 Issue #1，原地修订 Manifest 后，经 CLI 和 MCP 取得相同的可播放音频。另验证下载失败只查询原任务、结果未确认时避免重复出站，以及产物下载请求的凭证隔离。
- 本机隔离桌面用三条真实回环响应确认了图片、视频首帧、音频时长和另存入口。失败筛选可展开原因，归档及找回保留了同一批回执和文件。

## 资产页刷新与等待动效

本机用原渠道复验刷新。手动点击后约 0.54 秒读到新增回执并显示「已刷新」。空闲和有任务时分别在约 15.85 秒和 2.30 秒观察到新回执，采样时间包含桌面无障碍快照。切出再返回时仍显示已有记录。

使用限速的签名更新源验证了实际字节百分比。下载按钮在原位置展开成胶囊，数字位于填充层中央，随填充经过切换前景色。右侧圆形按钮取消后返回下载入口，更新源确认只传输了部分包。隔离签名试验通过下载、原位安装和启动，也覆盖清单篡改拒绝及断线重试。八点 Loader 的来源及 MIT 许可同时保存在源码和应用包。 [回执](evidence/build-38-asset-refresh-motion.json)

## 慢连接测试与资产页

用已安装的构建 31 在「资源」对 API 103-238 点「测试连接」，随后切到「生成状态与资产」。此前显示的 4 组记录消失。CLI 的资源列表和调用记录分别在 5.07 秒及 5.09 秒超时，侧栏显示网关失联。测试使用真实渠道的同一个只读连接探测。

构建 32 将探测的网络等待移出串行队列，调用回执使用独立的只读连接，网关存活通过独立 XPC 探针确认。资产页从桌面模型取得最近一次成功读取的记录。切页、读取失败以及恢复期间沿用同一份记录和展开状态。

通过应用内更新安装构建 32，首次读到资源用时 1.11 秒。复做同一流程，在 103-238 仍等待上游的 17 秒内连续观察，4 组记录和网关连接状态一直可见。CLI 在 26 毫秒读到调用记录，在 78 毫秒读到资源列表，DeepSeek 同时在 1.17 秒读回 2 个真实模型。103-238 最终仅在自己的资源行报告上游错误。短暂暂停网关进程后再次切页，资产页保留记录并提示正在显示上次记录，恢复后自动刷新。46 项回归通过。 [复验回执](evidence/build-32-slow-probe-isolation.json)

## v0.4.6 网关重连

构建 29 的旧后台任务配置仍指向会换签的 `keyportd`。原位替换后，旧后台条目沿用原启动约束，`launchd` 在 28 毫秒内拒绝新版进程。桌面随后重试到约 67 秒才重新取得资源列表。隔离试验分别修改了后台任务配置和程序路径，两种改动在同一任务标识下都未恢复首次启动。保留同一启动程序签名后，同一后台任务在包替换后首次注册即成功。 [Apple 启动约束](https://developer.apple.com/documentation/security/applying-launch-environment-and-library-constraints)

构建 30 首次用新任务标识迁移到固定启动组件。以后应用更新保持该组件的文件和签名一致，进入新版时验证网关的发布授权，再沿用原 Mach 服务。实际经过应用里的 Sparkle 下载和重启，构建 29 到 30 在 0.84 秒拿到资源列表。构建 30 到 31 的网关签名发生变化，首次资源列表用时 0.97 秒，原 DeepSeek 引用在 1.15 秒读回 2 个模型。组件和钥匙串身份跨更新保持一致。

构建 31 额外在关闭应用、移除其后台任务后重新启动。原资源在 2.68 秒取得真实模型列表，桌面在 5.01 秒的外部快照确认已连接。两次更新均使用回环服务提供签名 Appcast 和真实候选包。完成后已恢复默认更新源。45 项回归通过。 [部署与计时回执](evidence/build-31-gateway-reconnect.json)

## v0.4.6 本机故障复验

已安装的 v0.4.5 网关可以启动，随包的钥匙串组件因缺少 `LC_UUID` 被 dyld 终止。隔离 Sparkle 试验此前使用了带 `LC_UUID` 的测试组件。现在候选包验证从 DMG 和 ZIP 复制出的实际组件，网关必须完成组件握手。同一检查已对 v0.4.5 包复现缺少 `LC_UUID` 的错误。

在原安装路径备份并替换成构建 27，重新启动后取得免费本机调用回执。六个已有资源的诊断均返回 `keychain_access_denied`，没有组件启动错误。桌面显示旧条目的恢复状态，原凭证引用和授权记录仍在。历史条目仍待系统许可后实测上游调用。合成记录的隔离升级、回滚和撤销回归均已通过。

构建 28 沿用同一个固定钥匙串组件，资源页和编辑页移除了恢复按钮。重新从安装路径启动后，一条已有资源继续读取原凭证并按原授权发出模型列表请求，上游返回 HTTP 503。五条历史资源仍处于系统拒绝后台访问的状态。合成旧条目用例证明，后台在无权限时及时返回错误并保留授权，不会等待系统交互。

构建 28 到 29 使用实际候选 ZIP 原位换包，DMG 和 ZIP 均验证随包钥匙串组件可以运行。换包后的网关签名变化，钥匙串组件 SHA-256 相同。升级前已保存的 DeepSeek 资源沿用原引用和授权，查询得到真实上游返回的两个模型。自部署模型的凭证和授权也继续可读，本次只读请求遇到网络传输错误。五个历史条目仍受旧钥匙串访问控制。本次手工移除旧后台登记再换包，重启后约 67 秒自动连接。 [本机复验回执](evidence/build-29-installed-credential-upgrade.json)

另用隔离环境重现旧条目不可读的情况。录入一次合成 Key、确认操作与限额后，同一引用在重启后取得上游回执，先前四次调用继续计入额度，第六次在本地被拦截。旧授权已变更时拒绝保存过期草案。以不同网关签名再次运行固定组件，原授权、撤销和删除均跨重启有效。构建 29 通过 45 项回归。 [一次录入复验](evidence/build-29-legacy-credential-replacement.json) · [固定组件升级复验](evidence/build-29-stable-vault-upgrade.json)

## 结论

**按负责人最新决定，改用其他真实 API 验证。** NLR 的带鉴权站点查询成功。QuickChart 的双 Agent 公网调用成功，PNG 经系统 Vision 解码得到 `keyport://api/studio-demo`。原定付费视频未交付，Vidu 查询返回 401，当前暂停。

## v0.4.5 钥匙串连续性

在 Apple Silicon macOS 26.5.1 用合成钥匙串记录复验。先建立旧格式凭证和受限授权，在旧条目已有访问许可时移入固定钥匙串组件。随后通过 Sparkle 中断下载并重试。新版网关的签名已变化，钥匙串组件逐字节一致。用原 URI 取得受控 HTTP 回执，全程无需系统确认。回滚后原授权范围、有效期和累计调用次数保留，第五次调用被拦截。撤销和删除在重启后仍有效。普通进程直接启动组件时无法取得回执。隔离网关从启动到可列出资源用时约 0.10 秒。 [隔离复验回执](evidence/build-26-stable-vault-upgrade.json)

当前候选通过 45 项回归。新版 DMG 和 ZIP 复验包内签名及钥匙串授权元数据。历史记录的首次系统许可由旧条目的访问控制决定。

## v0.4.4 开发候选

构建 25 在 macOS 26.5.1 通过 45 项回归。签名 DMG 与 ZIP 解出的应用、文件及链接一致。从候选 DMG 复制出的独立网关复验了 Codex 和 Claude Code 配置读回，两个客户端的 MCP 均取得受控上游的模型列表。构建 22 的干净系统首次启动回执仅对应历史包。 [构建 22 历史回执](evidence/build-22-macos-13.5.json)

同一份 GitHub 候选 DMG 在干净的 macOS 26.7.2 与 27.0.1 测试账户完成首次启动。网关自动连接，安装 Codex Skill 和 MCP 后由 Codex 原生命令读回配置。CLI 和该配置启动的 MCP 各取得一个本机 HTTP 回执。两台机器核对到同一份 DMG 和 ZIP 哈希。 [安装回执](evidence/build-25-hosted-release.json) · [托管验收](https://github.com/lorinefeng/keyport/actions/runs/47048018154)

在从候选 DMG 复制出的独立试验环境中，CLI 和 MCP 的试用各取得不同的免费本机回执。四个同资源请求同时到达受控上游，撤销后被排队的下一笔未出站。断开网关并重启后，通过同一请求 ID 读回原记录。带合成鉴权的视频 API 先报告 42% 进度，再报告完成。首次下载模拟失败，经只读查询原任务后保存 100 MiB 文件，哈希一致。网关只提交了一次生成，独立下载请求没有上游鉴权。另一笔在提交后断开，回执显示结果待确认，复查没有重复提交。诊断回执未包含凭证、资源 URI、任务编号、下载参数或本机文件路径。

构建 22 同源的隔离桌面展示了「生成状态与资产」。通过 MCP 提交一次合成视频任务，在资源抽屉内读到 42% 进度。原任务查询完成后，同一行显示已完成、落盘位置、预览和访达入口。落盘文件与上游字节一致，操作期间前台应用焦点保持不变。

构建 24 同源的隔离桌面用 MCP 取回 PNG 和 MP4。进入页面直接看到两条调用右侧的图片和视频首帧。视频测试文件首帧带零时刻时间码，播放后切换到下一段画面，关闭播放器后恢复首帧。全程只有一个 KeyPort 窗口，未切换实际前台应用。构建 24 通过 45 项回归。

独立 Sparkle 测试用签名清单和真实 ZIP 下载复验原位更新。服务器只发送 ZIP 的前 4096 字节后断开，旧构建保持原地运行且签名校验通过。错误由应用显示为「更新未完成，可重试」。恢复下载后同一路径更新并重启。试验应用与更新签名独立于公开通道。

### TTS 二进制响应

在 macOS 26.5.1 用构建 22 候选 DMG 复验 Issue #1 的 `POST /v1/audio/speech` 契约。上游是回环 HTTP 和合成凭证。原 JSON 定义收到 `audio/mpeg` 时返回可据以修订的明确错误。原地修订后沿用同一 URI、凭证和授权，CLI 得到 MP3，MCP 通过 `application/octet-stream` 得到相同哈希的文件。系统将交付文件解码为 24 kHz PCM。文件超限会报告上限和响应大小，错误的媒体类型不会留下产物。 [问题报告](https://github.com/lorinefeng/keyport/issues/1)

### 更新、钥匙串和历史保留

隔离试验使用公开版 v0.4.3 的网关源码 `cf53ad5` 和构建 25 的候选源码。在 macOS 26.5.1 通过管理 XPC 保存合成 Key、资源 URI、操作范围、有效期和四次累计调用额度。Sparkle 下载中断时旧网关继续调用。新签名暂时无法读取旧条目时，应用标记受影响资源，并拒绝会改写原授权的凭证保存。用户在系统弹窗恢复许可后，新网关用原 URI 取得上游回执。回滚后原授权继续有效，累计额度跨版本保留，第五次请求未到达上游。 [换签和回滚回执](evidence/build-25-keychain-upgrade.json)

历史回归覆盖了 90 天明细到期、额度与未确认预留精确保留、相同请求 ID 持续去重，以及待确认任务继续可查。

## v0.4.0 Resource Builder

火山方舟实测使用通用 Manifest 调用多模态向量化接口。用户在原生面板录入凭证并确认，CLI 读到 `ready`，MCP 发送一次包含文本对象数组的请求。服务器返回 `doubao-embedding-vision-251215` 的 1024 维向量，回执保留前五项和完整向量的 SHA-256。此次只使用一条短文本，没有发送图片或视频。该次验收由复验脚本驱动，没有加入火山方舟专属 Adapter。 [接口文档](https://docs.volcengine.com/docs/ark/multimodal-vectorization-api?lang=zh) · [构建 16 验收回执](evidence/build-16-resource-builder.json)

全新 Codex 会话曾自主读取 Tavily 官方文档，经 MCP 读取规范、校验并提交 Manifest，原生面板出现，Agent 查到待批准状态。该草案在提供凭证前取消。切换到火山方舟后，独立通用链路已取得真实结果，Codex 在同一新会话内从官方文档到拿到真实上游结果的试验遇到客户端请求超时。Claude Code 的独立新会话多次收到模型服务 HTTP 503，尚未到达资源提交。

通过 41 项回归。独立原生窗口覆盖了前台未运行时自动唤醒、原有焦点保留、前台驻留时接收及取消申请。受控 HTTP 上游验证了嵌套 JSON、动态路径、查询数组、表单与各 HTTP 方法、响应类型检查、重定向拒绝和凭证回显阻断。DMG 通过挂载、包签名与随包 MCP 工具校验。用 v0.3.1 安装包在隔离目录完成文件级原位替换和回退。正式安装的原有钥匙串项在升级后的访问仍待校验。

## v0.3.2 用量与额度

经隔离 XPC 网关调用回环 HTTP 上的 Qwen2.5-0.5B-Instruct。CLI 与 MCP 两笔流式请求分别回报 42 个输入 Token 和 32 个输出 Token，同时记录到上游返回的缓存命中、网关实测首字和生成速度。把累计额度设置为已计量的 222 Token，重启网关后再次调用，CLI 返回 `token_quota_exceeded`，上游生成计数无变化。受控回归覆盖了跨日期与模型的额度累计、未确认额度的预留、日期筛选、定价及演示资源删除和撤销。

用量统计以本机时区筛选日期。Token 额度按资源累计所有模型和文本操作的输入与输出，换日、重启和重新授权都保留累计值。达到阈值后，网关拒绝下一笔请求。剩余额度还会限制该次请求的输出上限，输入在请求完成后由上游计量，因此最后一笔可能越过阈值。已发出的请求若缺少完整用量，网关保留该次请求预留的额度。调整上限时会同时计入实测用量和这部分预留。先前版本只记录状态的调用继续计入次数，缺失的用量保持空值。

费用只在官方 DeepSeek 端点的已知模型与用量字段可以匹配时估算，采用官网峰值单价，缓存输入和普通输入分别计价，金额仅作参考。其余渠道无匹配单价时留空。[DeepSeek 官方价格](https://api-docs.deepseek.com/quick_start/pricing/)

阅读了 CC Switch 提交 `0663c0dadf0a86274c88fdd2421044c713ec5d37` 的请求日志表、模型协议计量解析和后端汇总代码。KeyPort 采用相同的逐笔计量与查询聚合分离原则，按 API Resource 分层，并归一化各协议的缓存口径。[请求日志表源码](https://github.com/farion1231/cc-switch/blob/0663c0dadf0a86274c88fdd2421044c713ec5d37/src/components/usage/RequestLogTable.tsx) · [解析源码](https://github.com/farion1231/cc-switch/blob/0663c0dadf0a86274c88fdd2421044c713ec5d37/src-tauri/src/proxy/usage/parser.rs) · [汇总代码](https://github.com/farion1231/cc-switch/blob/0663c0dadf0a86274c88fdd2421044c713ec5d37/src-tauri/src/services/usage_stats.rs)

40 项回归通过。隔离桌面验证了渠道分组、模型明细、日期筛选、累计额度表单和删除演示资源。开发 DMG 通过只读挂载、复制和包签名校验。用公开 v0.3.1 安装包在临时目录完成原位替换、失败恢复和回退。正式网关的签名身份与既有钥匙串条目在升级后的兼容性仍待验证。[构建 15 验收记录](evidence/build-15-usage.json)

## v0.3.1 Agent 接入与网关恢复

在独立应用标识、XPC 命名空间和数据目录中运行两代桌面。旧网关在原位替换后保持运行，新窗口在 4.93 秒内恢复资源列表。直接用 CLI 调用受控上游，确认升级前保存的合成钥匙串凭证及授权仍可用。再次移除隔离后台项并重开窗口，资源自动恢复。公开 v0.3.0 与候选 v0.3.1 的网关可执行文件逐字节一致。该开发预览同时避免了本轮只改桌面时重新签出后台身份。单独替换临时签名的后台可执行文件时曾触发 macOS 启动约束拒绝，后续变更网关需要重新验证签名和钥匙串。[Apple 对后台签名的说明](https://developer.apple.com/forums/thread/799910)

实际窗口显示 Codex、Claude Code、OpenCode、DeepSeek Harness 和 WorkBuddy，可打开通用安装提示词。隔离测试验证三款新增客户端的 Skill 安装、更新和卸载，OpenCode 与 WorkBuddy 的用户配置局部合并及冲突保护。OpenCode 1.19.5 实际读回 Skill，连接 KeyPort stdio MCP。DeepSeek Harness 的一键同步使用 Skill 和本机 CLI。DeepSeek Harness 与 WorkBuddy 尚未完成真实对话内调用验证。[OpenCode 技能文档](https://opencode.ai/docs/skills/) · [DeepSeek Harness 技能发现](https://github.com/deepseek-ai/deepseek-harness/blob/master/docs/subsystems/skills.zh.md) · [WorkBuddy 技能文档](https://open.workbuddy.cn/en/docs/skill)

通过 39 项回归。使用公开 v0.3.0 应用包和 v0.3.1 候选 ZIP 完成隔离原位替换和回退，数据与产物文件保持完整。独立 Sparkle 试验通过签名清单校验、下载、原位替换、重启和拒绝篡改清单。[构建 14 回执](evidence/build-14-desktop-recovery.json)

## v0.3.0 候选验收

从候选 DMG 挂载复制，并校验整个应用包签名。三张新增厂商卡片在实际「新建资源」窗口可见。火山方舟、腾讯云 TokenHub 的两个站点及 xAI 使用官方地址，受控上游验证了 Bearer 注入、只读模型列表和各自的文本请求格式。[火山方舟](https://docs.volcengine.com/docs/ark/base-url-and-authentication) · [腾讯云 TokenHub](https://cloud.tencent.com/document/product/1823/130078) · [xAI Responses](https://docs.x.ai/developers/rest-api-reference/inference/responses)

在隔离 macOS 窗口中验证了服务商入口、自定义表单、编辑栏收起后重开、删除后撤销、主题选择以及关闭窗口后网关可访问。在 800 点宽的窗口复查了界面。后台无障碍自动化未能完成文本输入和 Esc 收起的验收，表单提交与首次发现另由独立网关使用合成 Key 复验。应用图标在 32、64 像素渲染中均测得外圈水平偏差为 0 像素。

Codex、Claude Code 在两次独立的实测中经仅该次会话允许的 KeyPort MCP 工具，调用本机带认证的 Qwen 服务。两端生成的程序均收到新的模型结果，并可在独立进程重跑。Codex 首轮未进入 MCP，复验使用从已同步配置中读回的同一 MCP 入口。最终候选 DMG 跑通了仅由网关和客户端配置组成的复验，撤销后生成量没有增长。

复制实际 v0.2.0 应用包，在临时目录完成原位替换和回退，核对数据库及产物。另用隔离签名源验证了下载完成后等待编辑结束、原位安装、重新启动和篡改拒绝。[构建 13 验收摘要](evidence/build-13-candidate.json)

## 本机真实模型

在隔离的 XPC 命名空间内，将 `keyport://api/stock-room-model` 接入带 Bearer 认证的 Qwen2.5-0.5B-Instruct 实际推理服务。模型按官方发布的 Q4_0 文件校验，运行时使用 llama.cpp b12830，均仅用于本地验收。缺失和错误的 Bearer 对文本生成均返回 HTTP 401。网关经 Keychain 取用合成 Token，启动后恢复访问，CLI 与 MCP 均交付 SSE 文本，随包示例返回实际生成的回复。撤销后生成计数保持不变。此测试在本机回环完成，用户提供的公网自部署地址仍待端到端测试。[模型发布](https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct-GGUF) · [运行时发布](https://github.com/ggml-org/llama.cpp/releases/tag/b12830)

Codex CLI 0.171.0 和 Claude Code 2.1.330 的两个新会话均产出 `report.mjs` 和 `report.json`。独立 Node 回放通过隔离转发器和实际签名 CLI 调网关，两次分别产生 73 和 24 个新 Token。报告中的文本与各次模型回复一致。Codex 沙箱内的直接 CLI 调用失败，获准的 MCP 路径成功。文件、输出和捕获的会话事件均通过本次合成凭证扫描。[双端回放和来源哈希](evidence/local-model-trial.json)

构建 7 重跑同一链路，两款客户端的新会话和独立回放均成功。回放分别新增 19 和 22 个生成 Token。实测先收紧授权，验证原先的模型列表读取计入新的累计上限，恢复后再运行两个客户端。撤销后模型的生成计数保持不变。[构建 7 双端实测](evidence/build-7-local-model.json)

先执行 `bash poc/scripts/verify.sh`。下载对应的 Apple Silicon 运行时和 GGUF 文件后执行下列命令。可加 `--probe-only` 跳过客户端。试验只同步独立项目的 Skill，对 Codex 的调用许可限本次沙箱会话和两项工具。

```sh
python3 poc/scripts/agent_resource_trial.py --mcp-codex \
  --llama-server /path/to/llama-server \
  --model-file /path/to/qwen2.5-0.5b-instruct-q4_0.gguf \
  --evidence .build/local-model-trial.json
```

构建 8 的常规探测先在临时用户主目录用随包同步程序写入配置。随后按配置启动 MCP，完成初始化、工具列表和模型列表读取。本机两款客户端的原生 `mcp get` 也读回了两条记录。实际客户端可用时，添加 `--mcp-claude` 可与 Codex 一起验证按同步生成的配置调用。具体工具批准限在试验会话内。

对 Codex 还可单独以 `--probe-only --codex-app-server` 验证同步后的生效配置。在隔离的 `CODEX_HOME` 启动本机 App Server，用协议读取生效配置、建立临时会话、列出 MCP 工具并执行只读模型查询。指定本机模型时再检查实际生成回复和上游计数。此项覆盖客户端工具链，Codex 自主会话的业务结果单独记录。[Codex App Server 协议](https://learn.chatgpt.com/docs/app-server)

在同一隔离模型服务上，同步生成的配置使 Codex App Server 直接请求文本对话并新增 221 个生成 Token，Claude Code 的独立程序回放取得新增 22 个生成 Token，文件内容与模型回复匹配。另一次 Codex 自主会话在重连、额度提示和超时后退出。[构建 8 实测与未通过回执](evidence/build-8-mcp-effective.json)

## 后台首次启用和恢复

构建 9 区分 macOS 的后台注册状态与网关的 XPC 连通状态。隔离测试先验证缺失后台清单时，CLI、桌面通信层及 MCP 返回相同诊断。放入清单和可执行组件后，系统可能仍未识别该服务，此时界面提供首次启用入口。只有用户明确选择重新注册，且后台已启用但仍连不上时，桌面才会尝试注销并重建后台项。[Apple 后台注册状态](https://developer.apple.com/documentation/servicemanagement/smappservice/status-swift.enum)

本机原版构建 4 的签名 CLI 仍能读取资源。构建 9 候选 CLI 对该后台执行只读连接时返回已注册、暂不可达，原进程持续运行。隔离试验另走过启动、强制重启、工具读回和撤销。正式安装后的系统禁用和注销重登仍待验收。[构建 9 记录](evidence/build-9-background.json)

构建 9 的隔离网关重启后，Codex App Server 经同步写入的配置调用同一本机 Qwen 资源并取得实际文本。撤销后的生成计数保持不变。AppKit 从候选包解析到白底品牌图标，现有 Dock 通过无障碍列表读到一个名为 KeyPort 的条目。原位升级后再确认真实 Dock 图标。[推理及安装检查](evidence/build-9-background.json)

## 安装、原位替换与回退

在临时目录复制真实构建 4 的签名应用包，使用构建 9 候选 ZIP 原位替换，再从升级时保存的旧包退回构建 4。试验核对同一路径、旧版及新版可执行文件哈希、SQLite 快照、模拟校验失败后恢复和媒体文件保留。CI 使用临时重签的旧版本号包复跑同一流程。正式目录只执行过预检，当前仍检测到前台和已加载的后台。[签名包实测](evidence/in-place-upgrade.json)

## 发行映像与安装副本

构建 9 的候选 ZIP 和 DMG 来自相同应用内容。开发 DMG 实际挂载，检查 Applications 快捷方式，将 App 复制到包含空格的临时路径，再校验 736 个文件和链接及完整签名。复制后的 Node 与 MCP 都能启动。隔离网关使用该副本资源完成启动、强制重启和真实模型调用，撤销后没有产生新推理。正式系统登录项注册仍待安装验收。[DMG、签名预检与调用记录](evidence/build-9-disk-image.json)

## 构建 10 钥匙串恢复

两个不同签名的进程验证旧式钥匙串条目的无交互访问边界。受控测试验证公共接口拒绝恢复，管理接口保留旧格式的资源与授权摘要，共享凭证继续使用原条目，恢复过程未发送上游请求。针对系统确认结果，自动测试使用合成返回值覆盖持久许可、仅允许一次、取消、缺失与损坏。

从构建 10 的开发 DMG 复制应用后，隔离 XPC 网关在重启后重新核对合成资源的凭证及直接授权。CLI、MCP 和 Codex App Server 取得真实本机模型结果，撤销后生成计数无增量。该轮试验期间本机仍使用构建 4。[试验与安装包校验](evidence/build-10-keychain-recovery.json)

## 构建 10 本机卸载、DMG 重装及用户模型

2026-11-30 卸载本机构建 4 应用与运行中的后台服务，保留本地数据和钥匙串。核验 DMG 哈希后，从只读挂载复制构建 10 到原路径，逐一校验包内 736 个文件和链接及签名。Dock 只显示一个 KeyPort，现场截图可见白底 KP 图标。新版网关读取到旧版保存的资源记录。

重装后首次连接失败。实际的 launchd 日志记录 `EX_CONFIG` 和 `copy_bundle_path` 失败，文件校验确认 `Contents/MacOS/keyportd` 可执行。将仓库构建副本从 Launch Services 注销、刷新原安装路径的登记后，在 KeyPort 内重新注册后台服务。此后后台启动，CLI 和桌面均连通。该次重装需要恢复操作，自动恢复与跨签名读回旧凭证仍待验证。[Apple 对此类启动错误的解释](https://developer.apple.com/forums/thread/799910)

用户在桌面保存自部署 HTTP 模型并授予本机调用权限。正式安装 CLI 从该服务读到一项模型，流式返回预期测试文本。关闭 KeyPort 窗口后，随包 Node 程序使用相同资源取得新的文本结果。两款客户端在真实桌面同步 Skill 和 MCP，原生命令回读均指向本次安装的 CLI。

Codex 和 Claude Code 分别在新的 CLI 会话通过 MCP 调用该模型，生成的两个 Node 程序均可在独立目录重跑。首轮 Codex 的测试记录解析遇到格式差异，随后在短会话重新观察到工具调用和上游文本；独立 App Server 调用也通过。强制重启网关后，正式 CLI 继续读到相同模型列表。另用临时共享凭证资源实测撤销，调用转入待批且无新的出站记录。试验提案已拒绝，临时资源已清理，原资源的授权继续生效。[本机验收](evidence/build-10-installed-e2e.json) · [Dock 截图](evidence/build-10-installed-dock.png)

## 构建 11 资源编辑与模型列表

深浅两套 macOS 原生离屏渲染核对了右侧编辑栏、固定的取消与保存按钮和三项资源菜单。红色「删除」会请求确认。固定端点服务的地址随模板，可自定义的地址和 Token 在同一栏编辑。

回归验证了只改名称时保留授权、模型列表去重和分页、预览不修改现有资源、换地址时使用新 Token 并停用原地址授权，以及资源级用量过滤。从开发 DMG 复制应用后，隔离 XPC 使用带鉴权的真实本机 Qwen 服务读取模型列表、生成文本及查询用量，撤销后的生成计数无增量。真实用户安装与新凭证仍在构建 10 上使用。[构建 11 回执](evidence/build-11-resource-editor.json)

## v0.2.0 公开发布与远端 DMG 重装

在 Apple Silicon、macOS 26.5.1 上从 GitHub Releases 下载公开的 v0.2.0 DMG。核验 SHA-256 后，卸载构建 10 并从只读挂载安装构建 12 到原路径。核对包内文件、应用签名和本地配置备份。Dock 现场只显示一个 KeyPort，图标为白底深色钥匙门。新版设置可读到版本、主题、登录启动、关窗进入菜单栏及更新选项，实际联网检查显示「已是最新版本」。[公开发布](https://github.com/lorinefeng/keyport/releases/tag/v0.2.0)

重装后系统登记了网关，首次启动仍出现 `EX_CONFIG` 和 `copy_bundle_path`。刷新该安装路径的 Launch Services 登记，再从 KeyPort 重新注册后恢复。原资源和授权在库中保留，用户在 macOS 对旧钥匙串条目选择「始终允许」后，新网关恢复了原授权。关闭窗口后，经同一安装包的 MCP 读取到 1 个模型，流式返回 `KEYPORT_REMOTE_OK`。Codex 和 Claude Code 的原生配置回读均指向该安装的 MCP 入口。[远端安装和调用回执](evidence/build-12-remote-release.json)

实际下载、原位替换、退出重启与篡改拒绝在使用隔离更新签名的 Sparkle 试验中通过。公开版 v0.2.0 验证了真实版本检查。下一公开版的一键升级、重新登录后的自启和 Developer ID 公证包仍待实测。安装链回归通过 GitHub 的 macOS 15 和 macOS 26 作业。[CI 记录](https://github.com/lorinefeng/keyport/actions/runs/46378859856)

## 2026-11-28 构建 5

新版移除了自定义 HTTP 地址必须为私网 IPv4 的入口限制。实际调用用户提供的公网服务的 `/v1/models`，通过新版网关使用的同一 C 传输实现，连接和 HTTP 往返成功。未发送 Token 时，上游返回 401，因此此项仅能证明传输路径和鉴权响应，带凭证的真实会话另行验收。

本机回归共通过 14 项网关检测、独立 302 测试及两款客户端配置同步测试。资源页和导入页用测试数据进行了明暗两套原生离屏渲染。App 包经严格签名检查，Dock 实际图标以正式安装后的截图为准。

## 2026-11-27 构建 2 至 4

| 用例 | 结果与证据 |
|---|---|
| 替代服务，真实鉴权 | NLR 公共交通数据接口。同一 URL 缺少密钥或使用无效占位均返回 403。通过原生 Gateway 创建 Custom 资源，使用官方公开演示密钥，勾选导入授权的同一管理接口，再从新 Engine 实例经公共 invoke 调用。返回 Montgomery 的 Spire 站，编号 17，燃料 CNG，待批请求为零。这项实测使用隔离目录、真实 Keychain 和公网 HTTPS。当前已安装桌面的两款真实 Agent 证据来自 QuickChart。NLR 回执只保存站点字段和状态。[脱敏回执](evidence/live-station.json) · [服务商接口](https://developer.nlr.gov/docs/transportation/alt-fuel-stations-v1/get/) |
| 真实公网输出 | 用 `keyport://api/quickchart` 调用固定 HTTPS 操作 renderQR。返回 320×320、4,131 字节 PNG。原始文件 SHA-256 为 `77cbccfdd7f95e60c939ec2e3a058e2d0ba2deed9fd8e6cc7421decdded2e36e`。[图片](evidence/quickchart.png) · [CLI 回执](evidence/direct-image.json) |
| 两个 Agent 使用同一预授权资源生成图片 | 两个新会话都只收到资源 URI、二维码内容和交付目标。Codex 经 MCP，Claude Code 经 Skill 和 CLI。两者返回的哈希均与工具输出和磁盘文件一致。加上直接 CLI 验证，该资源共有三条成功调用、一条持久授权、零个待批提案和零个固定程序授权。[Codex](evidence/codex-image.json) · [Claude Code](evidence/claude-image.json) · [网关计数](evidence/import-access.json) |
| 一次授权 | 导入资源时打开本机 Agent 最大授权。实测该资源有有效的持久授权，业务调用未产生待批提案或固定程序授权。带合成密钥的 Custom 测试也经过同样入口，验证另一个 Gateway 实例可以调用，撤销后回到待批。[授权记录计数](evidence/import-access.json) · [边界测试](evidence/boundary.txt) |
| Claude Code 2.1.330 | 新会话只收到 URI 和业务目标。隔离项目的 Skill 路径观察到 Skill 触发及真实 Bash 调用。另一会话通过 stdio MCP 执行 describe 与 invoke。最终回答中的随机回执均与实际工具输出匹配。[Skill](evidence/claude-skill.json) · [MCP](evidence/claude-mcp.json) |
| Codex CLI 0.171.0 | 在已有受信任项目、仅对此轮准许两项 KeyPort MCP 工具的条件下，describe 与 invoke 成功，随机回执相符。只读 shell 的纯 Skill 试验发现了 Skill，但内核拒绝了 CLI 对公开 Mach 服务的 lookup。默认非交互 MCP 策略也曾拒绝调用。安装 Skill 成功不能代表默认环境能调用。[成功条件](evidence/codex-approved-mcp.json) · [客户端审批返回](evidence/codex-explicit-trust.json) · [纯 Skill](evidence/codex-skill.json) |
| 客户端安装与卸载 | 两款实际 CLI 在独立配置目录中能安装、幂等更新、保护手动修改、卸载并重复卸载。上游 Vercel API 成功安装更新，但在此机器上保留共享规范路径。[本机测试](evidence/integration.txt) · [上游对照](evidence/vercel-copy.json) |
| Gateway 与系统生命周期 | 已在本机通过 SMAppService 注册。退出整个前台进程后另一个 CLI 仍拿到新回执。无待执行任务时向该服务发送 SIGKILL，观察到新 PID 和成功的首次 describe，随后受控上游继续返回新回执。详细计时见 JSON。[实测](evidence/lifecycle.json) |
| 性能 | 此次 macOS 26.5.1 arm64 样本中，测试构建包含约 0.96 MB 文件，重启后 Gateway RSS 约 10.3 MiB。启用演示 HTTP 服务后需另计测试用 Node 子进程，单次采样约 51 MiB。热 Gateway 下启动新 CLI 并完成合成请求的七次样本约 13–16 ms。Node 外部运行时及依赖不计入应用包。这些数值只代表记录中的构建与机器。[CLI 样本](evidence/protocol.json) |
| 安全与故障 | 两个不同签名的进程验证钥匙串无交互拒读与 XPC 管理权限；合成测试覆盖错误主机、回显、真实拨号阶段私网拒绝、302 不跟随、媒体下载脱离上游鉴权、篡改、撤销、重启及提交结果未知后不重复 POST。[检查清单](evidence/boundary.txt) |

## Vidu 实际发生了什么

用户在桌面录入凭证并批准 Q1、5 秒、1080p、静音的程序。北京时间 16:55:27 创建了全阶段唯一预算占位。首次请求没有留下可用任务号；后续本地执行遇到已存在的占位。旧版本将这一情形显示为“无法写入本机钥匙串”，也没有保留第一次上游失败的详细状态。现有证据只能确定付费转发最多一次，无法倒推出第一次请求的 HTTP 状态或实际费用。

新版移除了已批准付费程序的重跑按钮，提供“仅查询原任务”。macOS 在 ad-hoc 签名变化后拒绝后台静默读取旧条目。经用户在系统界面确认后，网关按原主机、时间窗口读取 Vidu 任务列表，该接口返回 HTTP 401。原任务维持未核实状态，全程保留预算占位。没有生成可交付的 Vidu 视频文件。现在导入 Vidu 时先在所选签发站点执行一次只读验权，失败会在保存环节直接提示。现有资源可在同一站点更新凭证。中国站和国际站分别绑定主机。[本机回执](evidence/vidu.json) · [任务列表](https://platform.vidu.com/docs/api-reference/task-management/task-list) · [官方计价](https://platform.vidu.com/docs/overview/pricing)

## 如何复验

构建 4 在独立的桌面和网关实例验证了两字段模型导入。启动一个真实回环 HTTP 测试服务，桌面填入带端口和 `/v1` 路径的 URL 和合成 Token。点击「测试连接」显示 1 个模型，资源数仍为零。勾选一次授权后保存，CLI 的 `models` 和 `chat` 都取得预期响应。默认测试同时检查原样 URL、Bearer 规范化、固定私网端点和重定向拒绝。用户自己的部署通过「测试连接」单独验证。

仓库开发构建 3 修复了「仅查询原任务」在找回任务号后停止的问题。取得唯一匹配或已有任务号后，网关查询任务详情，排队或处理中每 30 秒继续 GET，重启后接续。终态停止轮询。上游返回的任务号须与原任务一致，成功响应须含媒体地址。下载后用系统 AVFoundation 完整解码视频，验证后才原子发布文件。最终结果含 SHA-256、时长、宽高与解码帧数，桌面可从原授权卡打开文件。旧的公网实测安装保留构建 2，避免开发包换签在原任务恢复期间影响钥匙串。

测试服务提供的 H.264 样片为本地生成，1920×1080、5 秒、60 帧。已用 ffprobe 独立读取，Swift 回归验证了相同的尺寸、时长和解码帧数，并检查未知任务、空产物、伪 MP4、后台重启和终态停止。复验命令如下。[受控样片](../poc/tests/fixtures/controlled.mp4) · [回归记录](evidence/video-recovery.txt)

```sh
ffprobe -v error -count_frames -select_streams v:0 -show_entries stream=codec_name,width,height,duration,nb_read_frames -of json poc/tests/fixtures/controlled.mp4
```

```sh
poc/scripts/build.sh
poc/scripts/test.sh
python3 poc/tests/redirect.py
python3 poc/tests/integration.py
python3 poc/tests/protocol.py "$HOME/Applications/KeyPort.app/Contents/MacOS/keyport-cli"
```

NLR 的实网复验可在运行上述构建与边界测试后单独执行 `.build/checks/MacOS/boundary --live-station`。测试使用服务商公开演示凭证，结束时清理测试资源和临时数据。

Agent 试验驱动需要 Python 3.11+。运行前安装并登录相应客户端，确认测试资源可用。驱动只保存事件类型、相关工具名、状态、业务回执和产物摘要；不保存整段会话或第三方配置。Codex 的按工具批准只对该命令生效。生产环境的客户端权限仍由用户掌握。

复验公网图片时，用桌面导入 QuickChart、勾选最大授权并保存一次，再给以下命令增加 `--image`。Codex 试验在受信任项目中仅准许本轮使用 describe 和 invoke。Claude Code 试验通过客户端参数准许 Skill 和匹配 KeyPort CLI 的 Bash 命令。客户端工具需要可用，资源本身的授权在导入时完成。最终安装的构建 2 包内文件合计 1,025,746 字节。

```sh
python3 poc/scripts/agent_trial.py claude skill --evidence .build/claude.json
python3 poc/scripts/agent_trial.py codex mcp --trusted-repo "$PWD" --approve-demo-tools --evidence .build/codex.json
```

复现数据转换时获取 CC Switch 固定 commit 的 `src/config/claudeProviderPresets.ts`，执行下列命令。两次输出均与仓库内 JSON 逐字节相同，输出 SHA-256 为 `726e4d26caba8d9ed295eebb8e517ddc9c98a2b40e3da49d5761ecfa3b19d501`。

```sh
python3 poc/scripts/convert_registry.py .build/upstream/claudeProviderPresets.ts | cmp - poc/registry/deepseek.json
npm install --ignore-scripts --no-audit --no-fund --prefix .build/skills-ref skills@1.9.1
node poc/tests/skills-api.mjs
node poc/tests/skills-api.mjs copy
```

## 尚未取得的证据

真实 Vidu 视频、对应文件的 ffprobe 和内容哈希仍缺失。未在第二台 Mac、干净用户、系统设置持久禁用、退出登录后重新登录或已公证安装环境上验收。当前机器有效代码签名身份数量为 0。签名严格验证通过的开发包与 Developer ID 签名分发是两个不同的验收环节。
