import SwiftUI

enum KeyPortMotion {
    static let press = Animation.spring(response:0.26,dampingFraction:0.85)
    static let progress = Animation.interactiveSpring(response:0.38,dampingFraction:0.88,blendDuration:0.16)
}

struct KeyPortProgressTrack: View {
    let fraction: Double
    let accent: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let progress = fraction.isFinite ? min(max(fraction,0),1) : 0
        Capsule().fill(accent.opacity(0.17))
            .overlay {
                Capsule().fill(accent)
                    .scaleEffect(x:progress,anchor:.leading)
                    .animation(reduceMotion ? nil : KeyPortMotion.progress,value:progress)
            }
            .clipShape(Capsule()).frame(height:4)
            .accessibilityHidden(true)
    }
}

struct KeyPortProgressPercent: View {
    let fraction: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let percent = fraction.isFinite ? Int((min(max(fraction,0),1)*100).rounded()) : 0
        Group {
            if #available(macOS 14, *), !reduceMotion {
                Text("\(percent)%").contentTransition(.numericText(value:Double(percent)))
                    .animation(KeyPortMotion.progress,value:percent)
            } else {
                Text("\(percent)%")
            }
        }.monospacedDigit().frame(minWidth:32,alignment:.trailing)
    }
}
