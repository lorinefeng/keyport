# KeyPort 研究索引

**0.1 开源交付进行中。** OneCLI、CC Switch 和 Vercel Skills 的代码已接入运行路径。安装包、受控模型、真实非语言调用与现有差距见[当前交付状态](release-status.md)。

目标用户是经常把新 API 交给本机 Agent 使用的开发者。最短的成功路径是选择服务、输入一次密钥、复制资源引用，再让 Agent 用自然语言目标完成业务调用。用户可以在导入时一次授权给本机 Agent，也可以保留逐次审批。

| 材料 | 对应问题 |
|---|---|
| [0.1 开源交付方案](open-source-release-plan.md) | 三条上游集成、实施顺序及 /goal 完成条件 |
| [当前交付状态](release-status.md) | 候选包、本机证据及仍需完成的验收 |
| [安装指南](install.md) | 如何安装、升级、还原和卸载？ |
| [macOS 分发与公证](distribution.md) | 如何制作磁盘映像、核验 Developer ID 并提交公证？ |
| [资源协议](resource-protocol.md) | Agent 如何发现、调用和读取结果？ |
| [Resource Builder 与 Manifest](resource-manifest.md) | 如何从 API 文档生成定义、批准资源并复验？ |
| [上游源码报告](upstream.md) | 哪些代码能带进产品，哪些只值得参考，各自受什么许可约束？ |
| [架构与威胁模型](architecture.md) | 资源、端点、凭证和授权如何关联？关闭应用后谁负责执行？ |
| [原始目标差距清单](gap-audit.md) | 哪些功能缺失、未完善或缺少真实验收？ |
| [验收与证据](validation.md) | 两个真实客户端、受控服务和真实生成分别到达哪一步？ |
| [决策与 MVP](decisions.md) | 下一阶段应按什么顺序开发，哪些决定仍需负责人确认？ |
| [运行方法](../README.md) | 如何编译、启动、提案并复测？ |
