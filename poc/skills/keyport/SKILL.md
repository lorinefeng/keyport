---
name: keyport
description: 当用户给出 keyport://api/ 资源引用，或要求发现、调用本机 KeyPort API、为其编写程序时使用。解析链接、读取操作，再根据目标调用资源。
---

用 KeyPort 访问用户授权的本机 API。资源引用可以公开分享。密钥只由网关在出站时处理。

1. 调用 keyport_describe 工具，或从 shell 运行 "__KEYPORT_CLI__" describe '资源URI'。以返回的操作说明为准。
2. 调用 keyport_invoke，或运行 "__KEYPORT_CLI__" invoke '资源URI' '操作名' 'JSON对象'。操作带 requiresDiscovery=models 时先调用 models，再选择回执中的模型 ID。若资源未识别，依据实际文档补充操作定义。如果沙箱内 CLI 返回 gateway_unavailable，请使用会话中已授权的 KeyPort MCP 工具。返回 awaiting_approval 时提醒用户在桌面批准，然后用 result 和原 ticket 查询。付费任务结果不明时保留原任务。
3. describe 返回 access=localAgents 时直接 invoke，业务程序通过 CLI 的 JSON 接口调用即可。程序每次运行都调用该 URI，读取本次返回；Node.js 可使用 node:child_process 的 execFile，参数用数组传入。允许用环境变量 KEYPORT_CLI 覆盖 CLI 路径，缺省路径为 "__KEYPORT_CLI__"。沙箱受限时仍应保留真实调用的程序，说明它需要在能访问已授权网关的环境运行。资源所有者在导入时已经授权，无需提案或再确认。若返回 approval，用户要固定版本业务程序时生成单文件 Node ESM。仅使用内置模块，程序每次输出一行 JSON 请求，字段为 operation 和 input，然后从标准输入读一行 JSON 结果。示例见应用内 examples/read-studio.mjs。用 "__KEYPORT_CLI__" propose URI 操作名 '同一个输入对象' 程序.mjs 申请固定版本授权；程序、参数或运行时变化需重新批准。应用负责启动经批准的快照。
4. getVideo 查询该资源已有任务，成功时返回本机媒体路径和 SHA-256。使用本机媒体检查工具核实结果。
5. 如果操作清单包含 chatStream，可用 "__KEYPORT_CLI__" stream '资源URI' '{"model":"模型 ID","prompt":"用户消息"}' 读取逐行 JSON 输出，或通过 MCP 调用 chatStream 并按客户端支持接收进度通知。
