# 随包字体

两套字体都以 SIL Open Font License 1.1 发布，未声明保留字体名。文件取自 google/fonts 仓库，未作修改。

| 文件 | 来源 | 提交 | SHA-256 |
| --- | --- | --- | --- |
| `InstrumentSerif-Regular.ttf` | `ofl/instrumentserif/InstrumentSerif-Regular.ttf` | `a313704ad294d2cf73bba5b12a3ce91464d1e520` | `498efd461f6ddfcb7a111bf9a565709d2085d48201d501ead960d93e84ffbb88` |
| `InstrumentSerif-Italic.ttf` | `ofl/instrumentserif/InstrumentSerif-Italic.ttf` | `a313704ad294d2cf73bba5b12a3ce91464d1e520` | `08939b8bdf534afec24ae0ef5e03f948940cd9a8fe08e7fecbad040e62327385` |
| `Doto.ttf` | `ofl/doto/Doto[ROND,wght].ttf` | `638909beadb2b3ed442b5c248750684d1ef91263` | `6f4fe7d37853b91df3698daa84cde2dbe1c9695d88c986e6510134910337d426` |

- Instrument Serif：Copyright 2022 The Instrument Serif Project Authors（https://github.com/Instrument/instrument-serif），许可见 `OFL-InstrumentSerif.txt`。用于页面标题、面板标题和展示数字，中文回退到系统宋体细体。
- Doto：Copyright 2024 The Doto Project Authors（https://github.com/oliverlalan/Doto），许可见 `OFL-Doto.txt`。可变字体，轴为粗细 100–900、圆度 0–100，只用于机械主题的点阵数字。

构建时字体复制到应用包的 `Contents/Resources/Fonts`，许可复制到 `Contents/Resources/ThirdParty/InstrumentSerif` 与 `ThirdParty/Doto`。应用在进程内注册这些字体，不安装到系统。
