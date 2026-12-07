import AppKit
import SwiftUI

/// KeyPort 的统一动效语言。全部使用弹簧，动画途中再次操作会带着当前速度接上。
/// 常做的操作更快，少见的大动作稍慢。
enum KeyPortMotion {
    /// 按下与松开。
    static let tap = Animation.spring(response:0.22,dampingFraction:0.82)
    /// 悬停。
    static let hover = Animation.spring(response:0.16,dampingFraction:1)
    /// 选中位置移动：侧栏、筛选、时段、主题。
    static let glide = Animation.spring(response:0.34,dampingFraction:0.8)
    /// 换文字、图标或内容。
    static let swap = Animation.spring(response:0.26,dampingFraction:0.9)
    /// 展开收起、横幅、行增删。
    static let reveal = Animation.spring(response:0.3,dampingFraction:0.88)
    /// 页面切换。
    static let page = Animation.spring(response:0.32,dampingFraction:0.92)
    /// 编辑栏、新建面板、下载胶囊变形。面板有分量：起步快，落位时带一点阻尼的回弹，像推开一扇重门。
    static let panel = Animation.spring(response:0.42,dampingFraction:0.84)
    /// 勾、完成。
    static let settle = Animation.spring(response:0.32,dampingFraction:0.78)
    /// 进度填充跟随数据。
    static let follow = Animation.spring(response:0.45,dampingFraction:0.9)
    /// 面被拿起或放下：悬停时影子拉远，按下时贴回桌面。
    static let lift = Animation.spring(response:0.24,dampingFraction:0.86)
    /// 受重力落下：横幅和新出现的行从上方落到位置上，落地时轻轻一顿。
    static let drop = Animation.spring(response:0.36,dampingFraction:0.74)
    /// 选中底的前沿：朝移动方向的一边先走，后沿随后跟上，选中底被拉长再收拢。
    static let glideFront = Animation.spring(response:0.26,dampingFraction:0.8)
    /// 后沿比前沿晚出发的时间。
    static let glideLag = 0.05
    /// 换页时房间的透视线缓缓移到下一间。
    static let room = Animation.spring(response:0.9,dampingFraction:0.92)
    /// 减少动态效果时，移动、缩放、抖动和过冲都换成这段淡入淡出。
    static let fade = Animation.easeInOut(duration:0.15)
    /// 旧内容让位时的快速淡出。
    static let exit = Animation.easeOut(duration:0.12)
    /// 失败抖动：3 次、4pt。
    static let shake = Animation.linear(duration:0.36)

    /// 启动参数 `-KeyPortReduceMotion YES` 可在不改系统设置的情况下走减少动态效果路径。
    static let forcedReduceMotion = UserDefaults.standard.bool(forKey:"KeyPortReduceMotion")

    /// 供 AppKit 层使用，例如主题切换的整窗淡化。
    static var prefersReducedMotion: Bool {
        forcedReduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    static func resolve(_ animation: Animation,reduced: Bool) -> Animation {
        reduced ? fade : animation
    }
}

/// 系统「减少动态效果」或启动参数任一为开即为真。系统环境值是只读的，所以合并后再读。
@propertyWrapper struct ReducedMotion: DynamicProperty {
    @Environment(\.accessibilityReduceMotion) private var system

    init() {}

    var wrappedValue: Bool { system || KeyPortMotion.forcedReduceMotion }
}

@discardableResult
func withKeyPortAnimation<Result>(_ animation: Animation,reduced: Bool,_ body: () throws -> Result) rethrows -> Result {
    try withAnimation(KeyPortMotion.resolve(animation,reduced:reduced),body)
}

extension AnyTransition {
    /// 页面切换：旧页快速淡出，新页淡入并上移 8pt。
    /// 新页的进场由 KeyPortPageEnter 驱动，不走过渡机制。
    static func page(reduced: Bool) -> AnyTransition {
        guard !reduced else { return .opacity }
        return .asymmetric(insertion:.identity,removal:.opacity.animation(KeyPortMotion.exit))
    }

    /// 横幅、行和展开内容：从上方轻轻落下，收起时淡出。
    static func reveal(reduced: Bool) -> AnyTransition {
        guard !reduced else { return .opacity }
        return .asymmetric(insertion:.opacity.combined(with:.offset(y:-6)),
                           removal:.opacity.animation(KeyPortMotion.exit))
    }

    /// 受重力落下的横幅：从上方落入，落地时带一点阻尼。收起时向上淡出。
    static func drop(reduced: Bool) -> AnyTransition {
        guard !reduced else { return .opacity }
        return .asymmetric(insertion:.opacity.animation(KeyPortMotion.swap)
                               .combined(with:.offset(y:-14).animation(KeyPortMotion.drop))
                               .combined(with:.scale(scale:0.98,anchor:.top).animation(KeyPortMotion.drop)),
                           removal:.opacity.animation(KeyPortMotion.exit).combined(with:.offset(y:-6).animation(KeyPortMotion.exit)))
    }

    /// 图标与短文案互换：缩放加淡变。
    static func swap(reduced: Bool,scale: CGFloat = 0.6) -> AnyTransition {
        reduced ? .opacity : .opacity.combined(with:.scale(scale:scale))
    }

    /// 面板内换页：前进时新页从右侧推入，返回时反向。
    /// 面板内换页：上一层停在左边，下一层停在右边。前进时新层从右推入，返回时反向。
    static func push(_ edge: HorizontalEdge,reduced: Bool) -> AnyTransition {
        guard !reduced else { return .opacity }
        return .offset(x:edge == .leading ? -36 : 36).combined(with:.opacity)
    }
}

/// 页面进场：淡入并上移 8pt。
/// 只动透明度和渲染变换，不触发布局，所以整页不会在动画的每一帧重排，页面只需在出现时排版一次。
struct KeyPortPageEnter: ViewModifier {
    /// 页面名。同一个页面再次出现（例如换主题时整窗重建）不再重播进场。
    let token: String
    let reduced: Bool
    @State private var landed = false
    @MainActor private static var lastToken = ""

    func body(content: Self.Content) -> some View {
        content
            .opacity(landed ? 1 : 0)
            .transformEffect(CGAffineTransform(translationX:0,y:landed ? 0 : 8))
            .onAppear {
                guard !reduced, Self.lastToken != token else { landed = true; return }
                Self.lastToken = token
                withAnimation(KeyPortMotion.page) { landed = true }
            }
    }
}

struct KeyPortProgressTrack: View {
    let fraction: Double
    let accent: Color
    @ReducedMotion private var reduceMotion

    var body: some View {
        let progress = fraction.isFinite ? min(max(fraction,0),1) : 0
        Capsule().fill(Color.hairline)
            .overlay {
                Capsule().fill(accent)
                    .scaleEffect(x:progress,anchor:.leading)
                    .animation(reduceMotion ? nil : KeyPortMotion.follow,value:progress)
            }
            .clipShape(Capsule()).frame(height:4)
            .accessibilityHidden(true)
    }
}

struct KeyPortProgressPercent: View {
    let fraction: Double

    var body: some View {
        let percent = fraction.isFinite ? Int((min(max(fraction,0),1)*100).rounded()) : 0
        HStack(spacing:0) {
            RollingNumber(percent)
            Text("%")
        }.frame(minWidth:32,alignment:.trailing)
    }
}

/// 会变化的数字：等宽，按增减方向滚动。减少动态效果时直接替换。
struct RollingNumber: View {
    let text: String
    let value: Double
    @ReducedMotion private var reduceMotion

    init(_ value: Int) {
        text = String(value)
        self.value = Double(value)
    }

    init(_ text: String,value: Double) {
        self.text = text
        self.value = value
    }

    var body: some View {
        Text(text)
            .monospacedDigit()
            .contentTransition(transition)
            .animation(reduceMotion ? nil : KeyPortMotion.swap,value:text)
    }

    private var transition: ContentTransition {
        if reduceMotion { return .identity }
        if #available(macOS 14, *) { return .numericText(value:value) }
        return .numericText()
    }
}
