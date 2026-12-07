import SwiftUI

// 状态变好时扫过的一道光。效果来自随包的 Pow（poc/native/Pow），这里只做两件事：
// 选一个克制的时长，以及尊重系统的「减少动态效果」。
// 这个文件只进桌面目标的编译清单；update_trial 编译的 Release.swift 不带 Pow，所以封装不能放进 KeyPortStyle.swift。

extension View {
    /// 值变化时扫过一道光。减少动态效果时不触发。
    func keyportShine<Value: Equatable>(_ value: Value,duration: Double = 0.9) -> some View {
        changeEffect(.shine(duration:duration),value:value,
                     isEnabled:!KeyPortMotion.prefersReducedMotion)
    }
}
