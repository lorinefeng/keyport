// From Uiverse.io by abrahamcalsin - https://uiverse.io/abrahamcalsin/serious-turkey-52
// MIT License, Copyright (c) abrahamcalsin (Abraham Calsin)
//
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
//
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
//
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

import SwiftUI

struct KeyPortDotSpinner: View {
    let size: CGFloat
    let label: String?
    /// 画在墨色填充上时反相，例如下载胶囊的完成态。
    let inverted: Bool
    @Environment(\.colorScheme) private var appearance
    @ObservedObject private var rooms = KeyPortRoom.shared
    @ReducedMotion private var reduceMotion
    @State private var startedAt = Date()

    init(size: CGFloat = 44.8, label: String? = nil, inverted: Bool = false) {
        self.size = size
        self.label = label
        self.inverted = inverted
    }

    private static let speed = 0.9
    private static let cycle = speed * 1.111

    var body: some View {
        TimelineView(.animation(minimumInterval:1.0/30,paused:reduceMotion)) { frame in
            // 点用当前房间的墨色，变大的点过渡到信号色。画在主按钮色上时改用按钮上的文字色。
            let room = rooms.spec(appearance)
            let palette = inverted
                ? Palette(ink:room.rgb(\.onPrimary),signal:room.dark ? room.rgb(\.onPrimary) : room.rgb(\.accent))
                : Palette(ink:room.rgb(\.ink),signal:room.rgb(\.signal))
            let elapsed = max(0,frame.date.timeIntervalSince(startedAt))
            Canvas { context, surface in
                drawDots(in:context,surface:surface,elapsed:elapsed,palette:palette)
            }
        }
        .frame(width:size,height:size)
        .allowsHitTesting(false)
        .accessibilityLabel(label ?? "")
        .accessibilityHidden(label == nil)
    }

    private struct Palette {
        let ink: (Double,Double,Double)
        let signal: (Double,Double,Double)

        func color(_ warmth: Double,opacity: Double) -> Color {
            func mix(_ a: Double,_ b: Double) -> Double { (a + (b-a)*warmth) / 255 }
            return Color(.sRGB,red:mix(ink.0,signal.0),green:mix(ink.1,signal.1),blue:mix(ink.2,signal.2),opacity:opacity)
        }
    }

    private func drawDots(in context: GraphicsContext,surface: CGSize,elapsed: Double,palette: Palette) {
        let center = CGPoint(x:surface.width/2,y:surface.height/2)
        let distance = size*0.4
        for index in 0..<8 {
            let offset = Double((8-index)%8) * Self.speed / 8
            let position = (elapsed+offset).truncatingRemainder(dividingBy:Self.cycle) / Self.cycle
            let scale = reduceMotion ? 0.74 : Self.easeInOut(1 - abs(2*position-1))
            let diameter = size * 0.2 * CGFloat(scale)
            let angle = Double(index) * Double.pi / 4
            let x = center.x - CGFloat(cos(angle))*distance - diameter/2
            let y = center.y - CGFloat(sin(angle))*distance - diameter/2
            let box = CGRect(x:x,y:y,width:diameter,height:diameter)
            let warmth = reduceMotion ? 0 : min(1,max(0,(scale-0.5)/0.5))
            context.fill(Path(ellipseIn:box),with:.color(palette.color(warmth,opacity:0.5 + scale*0.5)))
        }
    }

    // 求 CSS ease-in-out 曲线的横坐标参数，再取对应的纵坐标。
    private static func easeInOut(_ progress: Double) -> Double {
        var t = progress
        for _ in 0..<4 {
            let inverse = 1 - t
            let x = 3*inverse*inverse*t*0.42 + 3*inverse*t*t*0.58 + t*t*t
            let slope = 3*(inverse*inverse*0.42 + 2*inverse*t*0.16 + t*t*0.42)
            t = min(1,max(0,t - (x-progress)/slope))
        }
        return t*t*(3-2*t)
    }
}

/// 等待动画放在发起操作的控件内。传入 reserve 时按最长文案预留宽度，切换时不挤动旁边的控件。
struct KeyPortWaitingLabel: View {
    let title: String
    let waiting: Bool
    let reserve: [String]
    @ReducedMotion private var reduceMotion

    init(_ title: String, waiting: Bool = true, reserve: [String] = []) {
        self.title = title
        self.waiting = waiting
        self.reserve = reserve
    }

    var body: some View {
        ZStack {
            ForEach(reserve,id:\.self) { text in
                HStack(spacing:6) { Color.clear.frame(width:14,height:14); Text(text) }
                    .hidden().accessibilityHidden(true)
            }
            HStack(spacing:6) {
                if waiting {
                    KeyPortDotSpinner(size:14)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with:.scale(scale:0.5)))
                }
                Text(title).contentTransition(.opacity)
            }
        }
        .animation(KeyPortMotion.resolve(KeyPortMotion.swap,reduced:reduceMotion),value:waiting)
        .animation(KeyPortMotion.resolve(KeyPortMotion.swap,reduced:reduceMotion),value:title)
    }
}
