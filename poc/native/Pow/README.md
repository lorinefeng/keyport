# Pow（Emerge Tools）

来源：https://github.com/EmergeTools/Pow ，提交 `1b4b1dda28c50b95f0872927ee2226fe8b58950e`，MIT 许可，Copyright (c) 2023 Emerge Tools, Inc.

只取「shine」效果及其依赖，共 8 个文件。相比上游有两处改动，`LICENSE` 为原许可全文：

- `ShineEffect.swift`、`OnChangeEffect.swift` 末尾的 iOS 预览段（`#if os(iOS) && DEBUG`）已删除。预览用到 iOS 专属的 API，桌面目标不需要。
- `ShineEffect.swift`、`OnChangeEffect.swift`、`AnyViewModifier.swift`、`Simulative.swift` 里 `ViewModifier` 的 `Content` 写成 `Self.Content`。KeyPort 模块里有一个顶层 `Content` 视图，不加限定会遮蔽协议的关联类型，编译不过。

其余内容未改动。

| 文件 | 原路径 |
| --- | --- |
| `ShineEffect.swift` | `Sources/Pow/Effects/ShineEffect.swift` |
| `AnyChangeEffect.swift` | `Sources/Pow/Infrastructure/AnyChangeEffect.swift` |
| `OnChangeEffect.swift` | `Sources/Pow/Infrastructure/OnChangeEffect.swift` |
| `AnyViewModifier.swift` | `Sources/Pow/Infrastructure/AnyViewModifier.swift` |
| `Simulative.swift` | `Sources/Pow/Infrastructure/Simulative.swift` |
| `CGRect+Utilities.swift` | `Sources/Pow/Extensions/CGRect+Utilities.swift` |
| `CGPoint+Utilities.swift` | `Sources/Pow/Extensions/CGPoint+Utilities.swift` |
| `CGSize+Utilities.swift` | `Sources/Pow/Extensions/CGSize+Utilities.swift` |

构建时许可复制到应用包的 `Contents/Resources/ThirdParty/Pow/LICENSE`。
