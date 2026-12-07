import SwiftUI

public extension AnyChangeEffect {
    /// An effect that highlights the view with a shine moving over the view.
    ///
    /// The shine moves from the top leading edge to bottom trailing edge.
    static var shine: AnyChangeEffect {
        shine(duration: 1)
    }

    /// An effect that highlights the view with a shine moving over the view.
    ///
    /// The shine moves from the top leading edge to bottom trailing edge.
    static func shine(duration: Double) -> AnyChangeEffect {
        .animation({ change in
            ShineModifier(angle: nil, animatableData: CGFloat(change))
        }, animation: .easeInOut(duration: duration), cooldown: duration * 0.5)
    }

    /// An effect that highlights the view with a shine moving over the view.
    ///
    /// The angle is relative to the current `layoutDirection`, such that 0° represents sweeping towards the trailing edge and 90° represents sweeping towards the bottom edge.
    ///
    /// - Parameters:
    ///   - angle: The angle of the animation.
    ///   - duration: The duration of the animation.
    static func shine(angle: Angle, duration: Double = 1.0) -> AnyChangeEffect {
        .animation({ change in
            ShineModifier(angle: angle, animatableData: CGFloat(change))
        }, animation: .easeInOut(duration: duration), cooldown: duration * 0.5)
    }
}

internal struct ShineModifier: ViewModifier, Animatable {
    var angle: Angle?

    public var animatableData: CGFloat = 0
    public func body(content: Self.Content) -> some View {
        let fraction = CGFloat(fmodf(Float(animatableData), 1))

        content
            .overlay(
                GeometryReader { proxy in
                    let base = sin(Double(fraction))

                    let frame = CGRect(origin: .zero, size: proxy.size)

                    let resolvedAngle = angle ?? frame.topLeft.angle(to: frame.bottomRight)

                    let bounds = frame.boundingBox(at: resolvedAngle)

                    LinearGradient(
                        colors: stride(from: 0.0, through: .pi, by: 0.2).map {
                            .white.opacity(pow(sin($0), 2) * 0.8 * base)
                        },
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                    .frame(width: bounds.width * 2, height: bounds.height)
                    .position(
                        x: (bounds.minX - bounds.width / 2) + (fraction * bounds.width * 2),
                        y: bounds.midY
                    )
                    .rotationEffect(resolvedAngle)
                    .blendMode(.sourceAtop)
                    .opacity(1.0 - pow(fraction, 8.0))
                }
                .allowsHitTesting(false)
            )
            .compositingGroup()
            .animation(nil, value: fraction)
    }
}
