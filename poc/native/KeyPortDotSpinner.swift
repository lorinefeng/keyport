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
    @Environment(\.colorScheme) private var appearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var startedAt = Date()

    init(size: CGFloat = 44.8, label: String? = nil) {
        self.size = size
        self.label = label
    }

    private static let speed = 0.9
    private static let cycle = speed * 1.111

    var body: some View {
        let ink = appearance == .dark
            ? Color(red:154/255,green:183/255,blue:221/255)
            : Color(red:24/255,green:49/255,blue:83/255)
        TimelineView(.animation(minimumInterval:1.0/30,paused:reduceMotion)) { frame in
            let elapsed = max(0,frame.date.timeIntervalSince(startedAt))
            Canvas { context, surface in
                drawDots(in:context,surface:surface,elapsed:elapsed,ink:ink)
            }
        }
        .frame(width:size,height:size)
        .allowsHitTesting(false)
        .accessibilityLabel(label ?? "")
        .accessibilityHidden(label == nil)
    }

    private func drawDots(in context: GraphicsContext,surface: CGSize,elapsed: Double,ink: Color) {
        let center = CGPoint(x:surface.width/2,y:surface.height/2)
        let distance = size*0.4
        let shadow = Color(red:18.0/255,green:31.0/255,blue:53.0/255,opacity:0.3)
        for index in 0..<8 {
            let offset = Double((8-index)%8) * Self.speed / 8
            let position = (elapsed+offset).truncatingRemainder(dividingBy:Self.cycle) / Self.cycle
            let scale = reduceMotion ? 0.74 : Self.easeInOut(1 - abs(2*position-1))
            let diameter = size * 0.2 * CGFloat(scale)
            let angle = Double(index) * Double.pi / 4
            let x = center.x - CGFloat(cos(angle))*distance - diameter/2
            let y = center.y - CGFloat(sin(angle))*distance - diameter/2
            let box = CGRect(x:x,y:y,width:diameter,height:diameter)
            var dot = context
            dot.addFilter(.shadow(color:shadow,radius:size/44.8*20*CGFloat(scale)))
            dot.fill(Path(ellipseIn:box),with:.color(ink.opacity(0.5 + scale*0.5)))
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

struct KeyPortWaitingLabel: View {
    let title: String
    let waiting: Bool

    init(_ title: String, waiting: Bool = true) {
        self.title = title
        self.waiting = waiting
    }

    var body: some View {
        HStack(spacing:6) {
            if waiting { KeyPortDotSpinner(size:14) }
            Text(title)
        }
    }
}
