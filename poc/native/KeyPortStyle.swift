import AppKit
import CoreImage
import SwiftUI

// 色板、字体与共享组件。颜色全部来自当前房间（KeyPortTheme.swift），随外观和所选配色自动解析。

/// AppKit 侧用到的动态颜色。
enum KeyPortPalette {
    static let canvas = NSColor.keyport(\.canvas)
    static let surface = NSColor.keyport(\.surface)
    static let raised = NSColor.keyport(\.raised)
    static let ink = NSColor.keyport(\.ink)
    static let controlTint = NSColor.keyport(\.controlTint)
}

enum KeyPortColor {
    static let canvas = Color(nsColor:.keyport(\.canvas))
    static let canvasLift = Color(nsColor:.keyport(\.canvasLift))
    static let surface = Color(nsColor:.keyport(\.surface))
    static let raised = Color(nsColor:.keyport(\.raised))
    static let sunken = Color(nsColor:.keyport(\.sunken))
    static let ink = Color(nsColor:.keyport(\.ink))
    static let inkSoft = Color(nsColor:.keyport(\.inkSoft))
    static let hairline = Color(nsColor:.keyport(\.hairline))
    /// 所选配色的主色。选中底、光晕都用它铺开。
    static let accent = Color(nsColor:.keyport(\.accent))
    static let wash = Color(nsColor:.keyport(\.wash))
    /// 旧名：选中和光晕的底色。
    static let glow = accent
    static let signal = Color(nsColor:.keyport(\.signal))
    static let signalText = Color(nsColor:.keyport(\.signalText))
    static let primary = Color(nsColor:.keyport(\.primary))
    static let onPrimary = Color(nsColor:.keyport(\.onPrimary))
    static let verdigris = Color(nsColor:.keyport(\.success))
    static let cinnabar = Color(nsColor:.keyport(\.failure))
    static let ochre = Color(nsColor:.keyport(\.pending))
    /// 旧名：主按钮上的文字色。
    static let onInk = onPrimary
    static let shadow = Color(nsColor:.keyport(\.shadow))
    static let bevel = Color(nsColor:.keyport(\.bevel))
    static let keyLight = Color(nsColor:.keyport(\.keyLight))
    static let bounceLight = Color(nsColor:.keyport(\.bounceLight))
    static let scrim = Color(nsColor:.keyport(\.scrim))
    static let chip = Color(nsColor:.keyport(\.chip))
    static let chipStroke = Color(nsColor:.keyport(\.chipStroke))
    static let chipGlyph = Color(nsColor:.keyport(\.chipGlyph))
    static let controlTint = Color(nsColor:.keyport(\.controlTint))
    static let shadowContact = Color(nsColor:.keyport(\.shadowContact))
    static let shadowKey = Color(nsColor:.keyport(\.shadowKey))
    static let shadowDeep = Color(nsColor:.keyport(\.shadowDeep))
    static let glass = Color(nsColor:.keyport(\.glass))
    static let drawing = Color(nsColor:.keyport(\.drawing))
    static let glint = Color(nsColor:.keyport(\.glint))
}

extension ShapeStyle where Self == Color {
    static var canvas: Color { KeyPortColor.canvas }
    static var surface: Color { KeyPortColor.surface }
    static var raised: Color { KeyPortColor.raised }
    static var ink: Color { KeyPortColor.ink }
    static var inkSoft: Color { KeyPortColor.inkSoft }
    static var hairline: Color { KeyPortColor.hairline }
    static var glow: Color { KeyPortColor.glow }
    static var signal: Color { KeyPortColor.signal }
    static var signalText: Color { KeyPortColor.signalText }
    static var verdigris: Color { KeyPortColor.verdigris }
    static var cinnabar: Color { KeyPortColor.cinnabar }
    static var ochre: Color { KeyPortColor.ochre }
    static var onInk: Color { KeyPortColor.onInk }
    static var accent: Color { KeyPortColor.accent }
    static var sunken: Color { KeyPortColor.sunken }
    static var wash: Color { KeyPortColor.wash }
    static var primary: Color { KeyPortColor.primary }
    static var onPrimary: Color { KeyPortColor.onPrimary }
    static var shadowContact: Color { KeyPortColor.shadowContact }
    static var shadowKey: Color { KeyPortColor.shadowKey }
    static var shadowDeep: Color { KeyPortColor.shadowDeep }
    static var glint: Color { KeyPortColor.glint }
    static var glass: Color { KeyPortColor.glass }
    static var bevel: Color { KeyPortColor.bevel }
    static var chip: Color { KeyPortColor.chip }
    static var chipGlyph: Color { KeyPortColor.chipGlyph }
}

// MARK: - 字体与形态

extension Font {
    /// 页面标题：Instrument Serif，中文接宋体细体，像杂志的大标题。
    static let keyportTitle = KeyPortFonts.display(31)
    /// 编辑栏、新建面板和弹窗的标题。
    static let keyportPanelTitle = KeyPortFonts.display(25)
    static let keyportSection = KeyPortFonts.display(19)
    /// 页眉上方的小号字距标签。
    static let keyportEyebrow = Font.system(size:10,weight:.semibold).width(.expanded)
    static let keyportHeadline = Font.system(size:13,weight:.semibold)
    static let keyportBody = Font.system(size:13)
    static let keyportCaption = Font.system(size:12)
    /// 资源引用与 ID。
    static let keyportMono = Font.system(size:11,design:.monospaced)
    /// 用量等展示型数字。
    static func keyportFigure(_ size: CGFloat) -> Font {
        .system(size:size,weight:.semibold,design:.serif).monospacedDigit()
    }
}

extension Color {
    /// 不随外观变化的固定颜色，例如主题预览里的样张。
    init(hex: UInt32,opacity: Double = 1) {
        self.init(.sRGB,red:Double((hex >> 16) & 0xFF)/255,green:Double((hex >> 8) & 0xFF)/255,
                  blue:Double(hex & 0xFF)/255,opacity:opacity)
    }
}

/// 细线分隔。卡片用它分隔各行，不用重阴影。
struct KeyPortDivider: View {
    var inset: CGFloat = 0

    var body: some View {
        Rectangle().fill(KeyPortColor.hairline).frame(height:1)
            .padding(.leading,inset)
            .accessibilityHidden(true)
    }
}

enum KeyPortShape {
    static let small: CGFloat = 6
    static let medium: CGFloat = 9
    static let large: CGFloat = 12
}

enum KeyPortTone: Equatable {
    case info, success, failure, pending

    var color: Color {
        switch self {
        case .info: return .inkSoft
        case .success: return .verdigris
        case .failure: return .cinnabar
        case .pending: return .ochre
        }
    }

    var symbol: String {
        switch self {
        case .info: return "info.circle"
        case .success: return "checkmark.circle.fill"
        case .failure: return "exclamationmark.circle"
        case .pending: return "clock"
        }
    }
}

// MARK: - 按钮

/// 全应用统一的按钮：按下缩到 0.97 并沉下去，悬停加一层淡墨。
struct KeyPortButtonStyle: ButtonStyle {
    enum Kind { case outline, quiet, primary, danger }

    var kind: Kind = .outline
    var selected = false
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        KeyPortButtonSurface(label:configuration.label,kind:kind,selected:selected,compact:compact,
                             pressed:configuration.isPressed)
    }
}

extension ButtonStyle where Self == KeyPortButtonStyle {
    static var keyport: KeyPortButtonStyle { KeyPortButtonStyle() }
    static var keyportQuiet: KeyPortButtonStyle { KeyPortButtonStyle(kind:.quiet) }
    static var keyportPrimary: KeyPortButtonStyle { KeyPortButtonStyle(kind:.primary) }
    static var keyportDanger: KeyPortButtonStyle { KeyPortButtonStyle(kind:.danger) }
}

private struct KeyPortButtonSurface<Label: View>: View {
    let label: Label
    let kind: KeyPortButtonStyle.Kind
    let selected: Bool
    let compact: Bool
    let pressed: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @ReducedMotion private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius:KeyPortShape.medium-1,style:.continuous)
        label
            .foregroundStyle(foreground)
            .padding(.horizontal,compact ? 8 : 11).padding(.vertical,compact ? 5 : 7)
            .contentShape(shape)
            .background {
                ZStack {
                    switch kind {
                    case .primary:
                        // 主按钮是一块有厚度的瓷片：按下时影子收回到脚边。
                        shape.fill(KeyPortColor.primary)
                            .shadow(color:KeyPortColor.shadowKey,radius:pressed ? 2 : 7,x:1,y:pressed ? 1 : 4)
                    case .outline:
                        shape.fill(KeyPortColor.raised)
                    case .quiet, .danger:
                        Color.clear
                    }
                    shape.fill(fill)
                    if kind == .primary {
                        // 受光的上沿。
                        shape.fill(LinearGradient(colors:[Color.white.opacity(0.24),Color.white.opacity(0)],
                                                  startPoint:.top,endPoint:.center))
                    }
                }
            }
            .overlay { edge(in:shape) }
            .opacity(enabled ? 1 : 0.45)
            .scaleEffect(pressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : KeyPortMotion.tap,value:pressed)
            .animation(reduceMotion ? nil : KeyPortMotion.hover,value:hovered)
            .animation(reduceMotion ? KeyPortMotion.fade : KeyPortMotion.glide,value:selected)
            .onHover { hovered = $0 }
    }

    private var foreground: Color {
        switch kind {
        case .primary: return KeyPortColor.onPrimary
        case .danger: return .cinnabar
        case .outline, .quiet: return .ink
        }
    }

    private var fill: Color {
        switch kind {
        case .primary:
            return Color.black.opacity(!enabled ? 0 : pressed ? 0.16 : hovered ? 0.07 : 0)
        case .danger:
            return KeyPortColor.cinnabar.opacity(!enabled ? 0 : pressed ? 0.15 : hovered ? 0.08 : 0)
        case .quiet:
            if selected { return KeyPortColor.wash }
            return KeyPortColor.ink.opacity(pressed ? 0.1 : hovered ? 0.05 : 0)
        case .outline:
            if selected { return KeyPortColor.wash }
            return KeyPortColor.ink.opacity(pressed ? 0.09 : hovered ? 0.04 : 0)
        }
    }

    @ViewBuilder private func edge(in shape: RoundedRectangle) -> some View {
        switch kind {
        case .primary:
            shape.strokeBorder(LinearGradient(colors:[Color.white.opacity(0.34),Color.white.opacity(0.04)],
                                              startPoint:.top,endPoint:.bottom))
        case .danger:
            shape.strokeBorder(KeyPortColor.cinnabar.opacity(0.35))
        case .quiet:
            if selected { shape.strokeBorder(KeyPortColor.glint.opacity(0.55)) }
        case .outline:
            if selected { shape.strokeBorder(KeyPortColor.glint.opacity(0.8)) }
            else { shape.strokeBorder(keyportEdge) }
        }
    }
}

/// 整行可点的标题，例如渠道卡片和用量卡片的表头。悬停加一层淡墨底，按下加深，不缩放。
struct KeyPortRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        KeyPortRowSurface(label:configuration.label,pressed:configuration.isPressed)
    }
}

private struct KeyPortRowSurface<Label: View>: View {
    let label: Label
    let pressed: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @ReducedMotion private var reduceMotion

    var body: some View {
        label
            .background(KeyPortColor.ink.opacity(!enabled ? 0 : pressed ? 0.06 : hovered ? 0.035 : 0))
            .animation(reduceMotion ? nil : KeyPortMotion.tap,value:pressed)
            .animation(reduceMotion ? nil : KeyPortMotion.hover,value:hovered)
            .onHover { hovered = $0 }
    }
}

// MARK: - 选中底

private struct KeyPortSelectionFrame<ID: Hashable>: PreferenceKey {
    static var defaultValue: [ID:CGRect] { [:] }
    static func reduce(value: inout [ID:CGRect],nextValue: () -> [ID:CGRect]) {
        value.merge(nextValue()) { _, latest in latest }
    }
}

extension View {
    /// 登记这一项在选中底里的位置。
    func keyportSelectionFrame<ID: Hashable>(_ id: ID,in space: String) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key:KeyPortSelectionFrame<ID>.self,
                                       value:[id:proxy.frame(in:.named(space))])
            }
        }
    }
}

/// 选中底的样子。pill 是被拿起来的瓷片，用在侧栏和选项槽里；row 是列表里的一行，带一道信号色的细光。
enum KeyPortSelectionLook { case pill, row }

/// 一组互斥选项和它们的选中底。选项用 `keyportSelectionFrame` 登记位置。
struct KeyPortSelectionGroup<ID: Hashable,Content: View>: View {
    let selection: ID
    var axis: Axis = .horizontal
    var look: KeyPortSelectionLook = .pill
    @ViewBuilder let content: (String) -> Content
    @State private var space = "keyport.selection." + UUID().uuidString
    /// 选中底当前所在的那一项。选中项不在这一组里时，这一组不画选中底。
    @State private var shown: ID?
    @State private var frames: [ID:CGRect] = [:]
    /// 选中底正朝坐标增大的方向移动：前沿先走，后沿随后跟上。
    @State private var forward = true

    var body: some View {
        ZStack(alignment:.topLeading) {
            KeyPortSelectionLayer(selection:selection,shown:shown,frames:frames,forward:forward,axis:axis,look:look)
            content(space)
        }
        .coordinateSpace(name:space)
        .onPreferenceChange(KeyPortSelectionFrame<ID>.self) { frames = $0 }
        .onChange(of:selection) { value in
            guard let next = frames[value] else { return }
            if let previous = shown.flatMap({ frames[$0] }) {
                forward = axis == .horizontal ? next.minX >= previous.minX : next.minY >= previous.minY
            }
            shown = value
        }
    }
}

/// 选中底：左边那条边先走，右边那条边随后跟上，所以选中底先被拉长，再收拢。
/// 选项随布局移动（窗口缩放、上方出现横幅）时选中底紧跟着走，只有换选项才滑过去。
struct KeyPortSelectionLayer<ID: Hashable>: View {
    let selection: ID
    let shown: ID?
    let frames: [ID:CGRect]
    let forward: Bool
    var axis: Axis = .horizontal
    var look: KeyPortSelectionLook = .pill
    @ReducedMotion private var reduceMotion

    var body: some View {
        let active = frames[selection]
        Color.clear
            .overlay(alignment:.topLeading) {
                if let anchor = active {
                    KeyPortSelectionIndicator(frame:anchor,trigger:selection,
                                              forward:forward,axis:axis,look:look,reduced:reduceMotion)
                }
            }
            .accessibilityHidden(true)
    }
}

/// 两条很长的面各管一头：起点一侧从选中位置的起点伸向远处，终点一侧只露出终点以内的部分。
/// 两头各用各的弹簧，前沿先走、后沿跟上；动画途中再换选项，会从当前位置接着走。
private struct KeyPortSelectionIndicator<ID: Hashable>: View {
    /// 垂直于排列方向的位置和厚度，以及选中项沿排列方向的范围。
    let frame: CGRect
    /// 换选项时变化，触发两条边各自的弹簧。
    let trigger: ID
    /// 朝坐标增大的方向移动：终点一侧是前沿。
    var forward = true
    var axis: Axis = .horizontal
    var look: KeyPortSelectionLook = .pill
    var reduced = false

    /// 远大于任何一次移动的距离。
    private static var reach: CGFloat { 1200 }

    var body: some View {
        let low = axis == .horizontal ? frame.minX : frame.minY
        let high = axis == .horizontal ? frame.maxX : frame.maxY
        let front = KeyPortMotion.glideFront
        let back = KeyPortMotion.glide.delay(KeyPortMotion.glideLag)
        Color.clear
            .overlay {
                startFace
                    .position(x:axis == .horizontal ? low + Self.reach / 2 : frame.midX,
                              y:axis == .horizontal ? frame.midY : low + Self.reach / 2)
                    .animation(reduced ? nil : (forward ? back : front),value:trigger)
            }
            .mask {
                endFace
                    .position(x:axis == .horizontal ? high - Self.reach / 2 : frame.midX,
                              y:axis == .horizontal ? frame.midY : high - Self.reach / 2)
                    .animation(reduced ? nil : (forward ? front : back),value:trigger)
            }
            .allowsHitTesting(false)
    }

    private var radius: CGFloat { look == .pill ? KeyPortShape.medium - 1 : 0 }

    private var startShape: UnevenRoundedRectangle {
        axis == .horizontal
            ? UnevenRoundedRectangle(topLeadingRadius:radius,bottomLeadingRadius:radius,
                                     bottomTrailingRadius:0,topTrailingRadius:0,style:.continuous)
            : UnevenRoundedRectangle(topLeadingRadius:radius,bottomLeadingRadius:0,
                                     bottomTrailingRadius:0,topTrailingRadius:radius,style:.continuous)
    }

    private var endShape: UnevenRoundedRectangle {
        axis == .horizontal
            ? UnevenRoundedRectangle(topLeadingRadius:0,bottomLeadingRadius:0,
                                     bottomTrailingRadius:radius,topTrailingRadius:radius,style:.continuous)
            : UnevenRoundedRectangle(topLeadingRadius:0,bottomLeadingRadius:radius,
                                     bottomTrailingRadius:radius,topTrailingRadius:0,style:.continuous)
    }

    private var startFace: some View {
        ZStack(alignment:.leading) {
            if look == .pill {
                startShape.fill(KeyPortColor.raised)
                // 受光的上沿。
                startShape.fill(LinearGradient(colors:[KeyPortColor.bevel.opacity(0.45),KeyPortColor.bevel.opacity(0)],
                                               startPoint:.top,endPoint:.center))
            }
            startShape.fill(KeyPortColor.wash)
            if look == .row {
                // 这条面沿排列方向很长（比一行高得多），条纹按行高定高，再挪到选中行所在的那一段里，上下各留 14pt。
                Capsule().fill(KeyPortColor.signal).frame(width:3,height:max(frame.height - 28,0))
                    .offset(y:frame.height / 2 - Self.reach / 2)
            }
        }
        .overlay(startShape.strokeBorder(look == .pill ? KeyPortColor.glint.opacity(0.55) : Color.clear,lineWidth:1))
        .shadow(color:look == .pill ? KeyPortColor.shadowKey : .clear,radius:7,x:1,y:4)
        .frame(width:axis == .horizontal ? Self.reach : frame.width,
               height:axis == .horizontal ? frame.height : Self.reach)
    }

    private var endFace: some View {
        endShape
            .fill(Color.black)
            .frame(width:axis == .horizontal ? Self.reach : frame.width,
                   height:axis == .horizontal ? frame.height : Self.reach)
    }
}

/// 一组互斥选项。选中底带着惯性滑到新位置。
struct KeyPortChoiceRow<Value: Hashable,Content: View>: View {
    let values: [Value]
    let selection: Value
    var spacing: CGFloat = 4
    var inset = EdgeInsets(top:6,leading:11,bottom:6,trailing:11)
    let choose: (Value) -> Void
    @ViewBuilder let content: (Value,Bool) -> Content

    var body: some View {
        KeyPortSelectionGroup(selection:selection) { space in
            HStack(spacing:spacing) {
                ForEach(values,id:\.self) { value in
                    let selected = value == selection
                    Button { choose(value) } label: { content(value,selected) }
                        .buttonStyle(KeyPortChoiceStyle(selected:selected,inset:inset))
                        .keyportSelectionFrame(value,in:space)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }
}

private struct KeyPortChoiceStyle: ButtonStyle {
    let selected: Bool
    let inset: EdgeInsets

    func makeBody(configuration: Configuration) -> some View {
        KeyPortChoiceSurface(label:configuration.label,selected:selected,inset:inset,
                             pressed:configuration.isPressed)
    }
}

private struct KeyPortChoiceSurface<Label: View>: View {
    let label: Label
    let selected: Bool
    let inset: EdgeInsets
    let pressed: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @ReducedMotion private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius:KeyPortShape.medium-1,style:.continuous)
        label
            .foregroundStyle(.ink)
            .padding(inset)
            .contentShape(shape)
            .background(shape.fill(KeyPortColor.ink.opacity(!enabled ? 0 : pressed ? 0.1 : hovered && !selected ? 0.05 : 0)))
            .opacity(enabled ? 1 : 0.45)
            .scaleEffect(pressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : KeyPortMotion.tap,value:pressed)
            .animation(reduceMotion ? nil : KeyPortMotion.hover,value:hovered)
            .onHover { hovered = $0 && enabled }
    }
}

// MARK: - 面

extension NSColor {
    /// 编辑栏和新建面板打开时压暗内容区。
    static let keyportScrim = NSColor.keyport(\.scrim)
}

/// 面的高度。全应用只有这五层，每一层都由同一束光算出：光从左上的窗进来，
/// 所以影子落向右下，左上沿有一线倒角高光，右下沿用细线收边。
enum KeyPortElevation {
    /// 凹进桌面的槽：搜索框、选项的底槽。影子落在内壁的左上沿。
    case well
    /// 放在桌面上的卡片。
    case rest
    /// 被拿起来的卡片：悬停、选中。
    case lift
    /// 浮在内容之上的面板：编辑栏、新建面板、弹出框。
    case float
    /// 弹窗。
    case overlay
    /// 搁板：浮在滚动内容上方的页头。影子只往下落。
    case shelf
    /// 不投影：和相邻的面拼成一体时用。
    case none
}

private struct KeyPortShadowLayer {
    let color: Color
    let radius: CGFloat
    let x: CGFloat
    let y: CGFloat
}

extension KeyPortElevation {
    /// 每一层都是「贴地的接触影 + 主光投下的影」，浮得高时再加一道深影。
    fileprivate var shadows: [KeyPortShadowLayer] {
        switch self {
        case .well, .none:
            return []
        case .rest:
            return [KeyPortShadowLayer(color:.shadowContact,radius:1.5,x:0,y:1),
                    KeyPortShadowLayer(color:.shadowKey,radius:11,x:2,y:6)]
        case .lift:
            return [KeyPortShadowLayer(color:.shadowContact,radius:2,x:0,y:1.5),
                    KeyPortShadowLayer(color:.shadowKey,radius:22,x:5,y:13)]
        case .float:
            return [KeyPortShadowLayer(color:.shadowContact,radius:3,x:0,y:2),
                    KeyPortShadowLayer(color:.shadowKey,radius:16,x:3,y:9),
                    KeyPortShadowLayer(color:.shadowDeep,radius:44,x:8,y:26)]
        case .overlay:
            return [KeyPortShadowLayer(color:.shadowContact,radius:3,x:0,y:2),
                    KeyPortShadowLayer(color:.shadowKey,radius:22,x:4,y:12),
                    KeyPortShadowLayer(color:.shadowDeep,radius:64,x:12,y:36)]
        case .shelf:
            return [KeyPortShadowLayer(color:.shadowContact,radius:1.5,x:0,y:1),
                    KeyPortShadowLayer(color:.shadowKey,radius:12,x:0,y:6)]
        }
    }
}

/// 面的边缘：左上受光，倒角高光；右下背光，细线收边。
var keyportEdge: LinearGradient {
    LinearGradient(stops:[.init(color:KeyPortColor.bevel,location:0),
                          .init(color:KeyPortColor.bevel.opacity(0.2),location:0.5),
                          .init(color:KeyPortColor.hairline,location:1)],
                   startPoint:.topLeading,endPoint:.bottomTrailing)
}

private struct KeyPortDepthModifier: ViewModifier {
    let level: KeyPortElevation
    let radius: CGFloat
    let fill: Color

    func body(content: Self.Content) -> some View {
        let shape = RoundedRectangle(cornerRadius:radius,style:.continuous)
        content
            .background {
                // 每层各自投一道影。影子只露在面的外面，面与面之间不会互相压暗。
                ZStack {
                    ForEach(Array(level.shadows.enumerated()),id:\.offset) { _, layer in
                        shape.fill(fill)
                            .shadow(color:layer.color,radius:layer.radius,x:layer.x,y:layer.y)
                    }
                }
            }
            .overlay(shape.strokeBorder(keyportEdge,lineWidth:1))
    }
}

private struct KeyPortWellModifier: ViewModifier {
    let radius: CGFloat
    let fill: Color

    func body(content: Self.Content) -> some View {
        let shape = RoundedRectangle(cornerRadius:radius,style:.continuous)
        content
            .background {
                shape.fill(fill.shadow(.inner(color:KeyPortColor.shadow.opacity(0.14),radius:3,x:1.5,y:2)))
            }
            .overlay {
                shape.strokeBorder(LinearGradient(colors:[KeyPortColor.shadow.opacity(0.14),KeyPortColor.hairline,KeyPortColor.bevel],
                                                  startPoint:.topLeading,endPoint:.bottomTrailing),lineWidth:1)
            }
    }
}

private struct KeyPortShadowStack: ViewModifier {
    let level: KeyPortElevation

    func body(content: Self.Content) -> some View {
        if level == .none {
            content
        } else if level == .shelf {
            content
                .shadow(color:.shadowContact,radius:1.5,x:0,y:1)
                .shadow(color:.shadowKey,radius:12,x:0,y:6)
        } else {
            content
                .shadow(color:.shadowContact,radius:1.5,x:0,y:1)
                .shadow(color:.shadowKey,radius:12,x:2,y:6)
                .shadow(color:.shadowDeep,radius:level == .overlay ? 60 : 28,x:level == .overlay ? 10 : 4,
                        y:level == .overlay ? 32 : 16)
        }
    }
}

/// 侧栏右缘在页头以下投下的影子。投影体整个放在裁剪区域之外，只露出向右的影子。
/// 页头所在的高度里不画影子，侧栏和页头之间只剩一条细线。
struct KeyPortSeamShadow: View {
    /// 侧栏宽度。
    var width: CGFloat = 216

    var body: some View {
        Color.clear
            .frame(width:120)
            .overlay(alignment:.leading) {
                Rectangle()
                    .fill(KeyPortColor.surface)
                    .frame(width:width)
                    .offset(x:-width)
                    .modifier(KeyPortShadowStack(level:.float))
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

private struct KeyPortGlassModifier: ViewModifier {    let level: KeyPortElevation
    /// 四个角的圆角半径，按 左上、右上、右下、左下。
    var corners: (CGFloat,CGFloat,CGFloat,CGFloat)
    /// 画外沿细线的边。贴住窗口的边不画。
    var edges: Edge.Set = .all
    /// 投不投影。
    var shadowed = true

    func body(content: Self.Content) -> some View {
        let shape = UnevenRoundedRectangle(topLeadingRadius:corners.0,bottomLeadingRadius:corners.3,
                                           bottomTrailingRadius:corners.2,topTrailingRadius:corners.1,style:.continuous)
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    shape.fill(KeyPortColor.glass)
                }
                .compositingGroup()
                .modifier(KeyPortShadowStack(level:shadowed ? level : .none))
            }
            .overlay {
                shape.strokeBorder(keyportEdge,lineWidth:1)
                    .mask {
                        Rectangle()
                            .padding(.top,edges.contains(.top) ? 0 : 2)
                            .padding(.bottom,edges.contains(.bottom) ? 0 : 2)
                            .padding(.leading,edges.contains(.leading) ? 0 : 2)
                            .padding(.trailing,edges.contains(.trailing) ? 0 : 2)
                    }
            }
    }
}

extension View {
    /// 放在桌面上的卡片。
    func keyportCard(radius: CGFloat = KeyPortShape.large,fill: Color = .surface) -> some View {
        modifier(KeyPortDepthModifier(level:.rest,radius:radius,fill:fill))
    }

    /// 拿起来的卡片：悬停或选中的面。
    func keyportLifted(radius: CGFloat = KeyPortShape.large,fill: Color = .raised) -> some View {
        modifier(KeyPortDepthModifier(level:.lift,radius:radius,fill:fill))
    }

    /// 浮在内容之上的面板：编辑栏、新建面板、弹窗。
    func keyportRaised(radius: CGFloat = KeyPortShape.large,fill: Color = .raised,
                       level: KeyPortElevation = .float) -> some View {
        modifier(KeyPortDepthModifier(level:level,radius:radius,fill:fill))
    }

    /// 凹进桌面的槽：搜索框、选项的底槽。
    func keyportWell(radius: CGFloat = KeyPortShape.medium,fill: Color = .sunken) -> some View {
        modifier(KeyPortWellModifier(radius:radius,fill:fill))
    }

    /// 磨砂玻璃：模糊背后的内容，再叠一层房间色。浮在列表上的面板用。
    func keyportGlass(radius: CGFloat = KeyPortShape.large,level: KeyPortElevation = .float) -> some View {
        modifier(KeyPortGlassModifier(level:level,corners:(radius,radius,radius,radius)))
    }

    /// 外壳用的玻璃：左边和上边贴住窗口，不画线；右上角可圆可直。
    func keyportShellGlass(topRight: CGFloat,level: KeyPortElevation) -> some View {
        modifier(KeyPortGlassModifier(level:level,corners:(0,topRight,0,0),
                                      edges:[.top,.trailing,.bottom],shadowed:level != .none))
    }

    /// 互斥选项的底槽：筛选、时段。选中底在槽内滑动。
    func keyportTrack() -> some View {
        padding(2)
            .keyportWell(radius:KeyPortShape.medium+1)
            .fixedSize()
    }

    /// 失败时抖一次。trigger 每加 1 抖一次，减少动态效果时不抖。
    func keyportShake(_ trigger: Int) -> some View { modifier(ShakeModifier(trigger:trigger)) }

    /// 刚保存、新建或授权的内容亮一下，再在 0.9 秒内暗下去。
    func keyportGlow(_ token: Int?,radius: CGFloat = 0) -> some View { modifier(GlowFlash(token:token,radius:radius)) }

}

struct KeyPortShakeEffect: GeometryEffect {
    var travel: CGFloat = 4
    var shakes: CGFloat = 3
    var animatableData: CGFloat

    func effectValue(size: CGSize) -> ProjectionTransform {
        let progress = animatableData - animatableData.rounded(.down)
        let offset = travel * (1 - progress) * sin(progress * .pi * 2 * shakes)
        return ProjectionTransform(CGAffineTransform(translationX:offset,y:0))
    }
}

private struct ShakeModifier: ViewModifier {
    let trigger: Int
    @ReducedMotion private var reduceMotion

    func body(content: Self.Content) -> some View {
        content
            .modifier(KeyPortShakeEffect(animatableData:reduceMotion ? 0 : CGFloat(trigger)))
            .animation(reduceMotion ? nil : KeyPortMotion.shake,value:trigger)
    }
}

private struct GlowFlash: ViewModifier {
    let token: Int?
    let radius: CGFloat
    @State private var intensity = 0.0

    func body(content: Self.Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius:radius,style:.continuous)
                    .fill(KeyPortColor.glow.opacity(0.26 * intensity))
                    .allowsHitTesting(false)
            }
            .onAppear(perform:flash)
            .onChange(of:token) { _ in flash() }
    }

    private func flash() {
        guard token != nil else { return }
        withAnimation(.easeOut(duration:0.14)) { intensity = 1 }
        DispatchQueue.main.asyncAfter(deadline:.now() + 0.14) {
            withAnimation(.easeOut(duration:0.9)) { intensity = 0 }
        }
    }
}

// MARK: - 横幅与文字

/// 提示、测试反馈、导入导出、撤销删除、归档反馈、刷新失败统一用这一种横幅。
struct KeyPortBanner<Actions: View>: View {
    let message: String
    let tone: KeyPortTone
    let actions: Actions

    init(_ message: String,tone: KeyPortTone = .info,@ViewBuilder actions: () -> Actions) {
        self.message = message
        self.tone = tone
        self.actions = actions()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius:KeyPortShape.medium,style:.continuous)
        HStack(alignment:.firstTextBaseline,spacing:8) {
            Image(systemName:tone.symbol).foregroundStyle(tone.color).accessibilityHidden(true)
            // 失败时文字转朱砂，其他情况保持墨色。
            Text(message).foregroundStyle(tone == .failure ? KeyPortColor.cinnabar : KeyPortColor.ink)
                .textSelection(.enabled)
                .frame(maxWidth:.infinity,alignment:.leading)
            actions
        }
        .font(.subheadline)
        .padding(.horizontal,12).padding(.vertical,9)
        .keyportCard(radius:KeyPortShape.medium)
        .overlay(shape.fill(tone.color.opacity(0.06)))
        .overlay(shape.strokeBorder(tone.color.opacity(0.22)))
    }
}

extension KeyPortBanner where Actions == EmptyView {
    init(_ message: String,tone: KeyPortTone = .info) {
        self.init(message,tone:tone) { EmptyView() }
    }
}

/// 一行状态文字：进行中显示八点等待动画，结果出来后换成对应色调的图标。
/// 成功的勾用 settle 落定，失败的文字转朱砂。
struct KeyPortStatusLine: View {
    let text: String
    let tone: KeyPortTone?
    let waiting: Bool
    @ReducedMotion private var reduceMotion

    init(_ text: String,tone: KeyPortTone? = nil,waiting: Bool = false) {
        self.text = text
        self.tone = tone
        self.waiting = waiting
    }

    var body: some View {
        HStack(alignment:.firstTextBaseline,spacing:5) {
            ZStack {
                if waiting {
                    KeyPortDotSpinner(size:11).transition(.swap(reduced:reduceMotion,scale:0.5))
                } else if let tone {
                    Image(systemName:tone.symbol).foregroundStyle(tone.color)
                        .id(tone.symbol).transition(.swap(reduced:reduceMotion,scale:0.5))
                }
            }
            .frame(width:12,height:12).alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            .accessibilityHidden(true)
            Text(text)
                .foregroundStyle(tone == .failure ? KeyPortColor.cinnabar : KeyPortColor.inkSoft)
                .contentTransition(.opacity)
                .fixedSize(horizontal:false,vertical:true)
        }
        .animation(KeyPortMotion.resolve(tone == .success ? KeyPortMotion.settle : KeyPortMotion.swap,reduced:reduceMotion),value:waiting)
        .animation(KeyPortMotion.resolve(KeyPortMotion.swap,reduced:reduceMotion),value:text)
        .animation(KeyPortMotion.resolve(KeyPortMotion.settle,reduced:reduceMotion),value:tone)
    }
}

/// 撤销窗口的倒计时：一道细光从右向左燃尽，到头时横幅自动收起。
/// 只在出现时挂一次线性动画，期间不逐帧重绘。
struct KeyPortCountdown: View {
    let since: Date
    let until: Date
    @State private var drained = false
    @ReducedMotion private var reduceMotion

    var body: some View {
        let total = max(until.timeIntervalSince(since),0.1)
        let remaining = max(until.timeIntervalSinceNow,0)
        Capsule()
            .fill(KeyPortColor.signal.opacity(0.7))
            .frame(height:2)
            .scaleEffect(x:drained ? 0.001 : max(remaining/total,0.001),anchor:.leading)
            .onAppear {
                // 减少动态效果时不做逐帧动画，只在出现时按剩余比例画一道静光。
                guard !reduceMotion else { return }
                withAnimation(.linear(duration:remaining)) { drained = true }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// 空状态的小门：一道门框，门缝里透出光。
struct KeyPortDoorGlyph: View {
    var body: some View {
        ZStack(alignment:.leading) {
            RoundedRectangle(cornerRadius:3,style:.continuous)
                .strokeBorder(KeyPortColor.inkSoft.opacity(0.55),lineWidth:1.2)
                .frame(width:22,height:30)
            Capsule().fill(KeyPortColor.signal)
                .frame(width:2,height:18)
                .shadow(color:KeyPortColor.glow.opacity(0.8),radius:4)
                .offset(x:15)
        }
        .frame(width:22,height:30)
        .accessibilityHidden(true)
    }
}

/// 空状态：一扇小门，标题用衬线体。
struct KeyPortEmptyState: View {
    let heading: String
    let detail: String

    init(_ heading: String,detail: String) {
        self.heading = heading
        self.detail = detail
    }

    var body: some View {
        HStack(alignment:.top,spacing:14) {
            KeyPortDoorGlyph().padding(.top,2)
            VStack(alignment:.leading,spacing:5) {
                Text(heading).font(.keyportSection).foregroundStyle(.ink)
                Text(detail).font(.subheadline).foregroundStyle(.inkSoft)
            }
        }
        .padding(.vertical,4)
        .frame(maxWidth:.infinity,alignment:.leading)
        .padding(15)
        .keyportCard(radius:KeyPortShape.large-1)
    }
}

/// 会换文案的文字：宽度按最长文案预留，切换时淡变，不挤动旁边的控件。
struct ReservedText: View {
    let text: String
    let reserve: [String]
    @ReducedMotion private var reduceMotion

    init(_ text: String,reserve: [String]) {
        self.text = text
        self.reserve = reserve
    }

    var body: some View {
        ZStack {
            ForEach(reserve,id:\.self) { Text($0).hidden().accessibilityHidden(true) }
            Text(text).contentTransition(.opacity)
        }
        .animation(reduceMotion ? KeyPortMotion.fade : KeyPortMotion.swap,value:text)
    }
}

/// 图标互换：缩放加淡变。
struct SwapIcon: View {
    let name: String
    var size: CGFloat = 12
    var weight: Font.Weight = .semibold
    @ReducedMotion private var reduceMotion

    var body: some View {
        ZStack {
            Image(systemName:name).font(.system(size:size,weight:weight))
                .id(name).transition(.swap(reduced:reduceMotion))
        }
        .animation(reduceMotion ? KeyPortMotion.fade : KeyPortMotion.swap,value:name)
    }
}

/// 展开箭头：同一个箭头旋转 90°。
struct DisclosureChevron: View {
    let expanded: Bool
    var size: CGFloat = 10
    @ReducedMotion private var reduceMotion

    var body: some View {
        Group {
            if reduceMotion {
                Image(systemName:expanded ? "chevron.down" : "chevron.right")
                    .contentTransition(.opacity).animation(KeyPortMotion.fade,value:expanded)
            } else {
                Image(systemName:"chevron.right")
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .animation(KeyPortMotion.reveal,value:expanded)
            }
        }
        .font(.system(size:size,weight:.semibold))
        .frame(width:size+4,height:size+4)
        // 展开状态由所在按钮说明，箭头本身不读出。
        .accessibilityHidden(true)
    }
}

// MARK: - 主题切换

/// 切换主题时整个窗口做 0.28 秒交叉淡化。减少动态效果时直接切换。
enum KeyPortThemeFade {
    @MainActor static func prepare() {
        guard !KeyPortMotion.prefersReducedMotion else { return }
        for window in NSApp.windows where window.isVisible {
            guard let layer = window.contentView?.superview?.layer ?? window.contentView?.layer else { continue }
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.28
            fade.timingFunction = CAMediaTimingFunction(name:.easeInEaseOut)
            layer.add(fade,forKey:"keyport.theme")
        }
    }
}

// MARK: - 外壳

/// 侧栏导航项。选中底由所在分组统一绘制，选中项的图标换成信号色。
struct KeyPortNavigationStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        KeyPortNavigationSurface(label:configuration.label,selected:selected,
                                 pressed:configuration.isPressed)
    }
}

private struct KeyPortNavigationSurface<Label: View>: View {
    let label: Label
    let selected: Bool
    let pressed: Bool
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @ReducedMotion private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius:KeyPortShape.medium-1,style:.continuous)
        label
            .contentShape(shape)
            .background(shape.fill(KeyPortColor.ink.opacity(!enabled ? 0 : pressed ? 0.08 : hovered && !selected ? 0.05 : 0)))
            .opacity(enabled ? 1 : 0.5)
            .scaleEffect(pressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : KeyPortMotion.tap,value:pressed)
            .animation(reduceMotion ? nil : KeyPortMotion.hover,value:hovered)
            .onHover { hovered = $0 && enabled }
    }
}

/// 网关状态灯：已连接常亮带光晕，断开熄灭成空心圈，连接中用八点等待动画。
struct GatewayLamp: View {
    enum Phase: Equatable { case online, offline, connecting }

    let phase: Phase
    @ReducedMotion private var reduceMotion

    var body: some View {
        ZStack {
            switch phase {
            case .connecting:
                KeyPortDotSpinner(size:12).transition(.swap(reduced:reduceMotion,scale:0.5))
            case .online:
                ZStack {
                    Circle().fill(RadialGradient(colors:[KeyPortColor.glow.opacity(0.55),KeyPortColor.glow.opacity(0)],
                                                 center:.center,startRadius:2,endRadius:7))
                        .frame(width:14,height:14)
                    Circle().fill(KeyPortColor.signal).frame(width:7,height:7)
                }.transition(.swap(reduced:reduceMotion,scale:0.4))
            case .offline:
                Circle().strokeBorder(KeyPortColor.inkSoft,lineWidth:1.2).frame(width:7,height:7)
                    .transition(.swap(reduced:reduceMotion,scale:0.4))
            }
        }
        .frame(width:14,height:14)
        .animation(KeyPortMotion.resolve(KeyPortMotion.swap,reduced:reduceMotion),value:phase)
        .accessibilityHidden(true)
    }
}

private struct DrainMask: ViewModifier {
    let progress: CGFloat

    func body(content: Self.Content) -> some View {
        content.mask(Rectangle().scaleEffect(x:max(progress,0.001),anchor:.leading))
    }
}

extension AnyTransition {
    /// 从末端向起点收回，用于下载胶囊的填充回落。
    static var keyportDrain: AnyTransition {
        .modifier(active:DrainMask(progress:0),identity:DrainMask(progress:1))
    }
}

// MARK: - 房间

/// 窗外的树影：一张预先画好并模糊过的透明图，只生成一次，不随窗口尺寸重画。
private enum KeyPortDapple {
    static let image: NSImage? = {
        let width = 720, height = 480
        guard let context = CGContext(data:nil,width:width,height:height,bitsPerComponent:8,bytesPerRow:0,
                                      space:CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.clear(CGRect(x:0,y:0,width:width,height:height))
        var seed: UInt64 = 0x5EED_CAFE
        func random(_ limit: CGFloat) -> CGFloat {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat(seed >> 33) / CGFloat(1 << 31) * limit
        }
        context.setFillColor(CGColor(red:0,green:0,blue:0,alpha:1))
        for _ in 0..<30 {
            // 影子集中在左上，越往右下越稀，和光来的方向一致。
            let x = random(CGFloat(width)) * 0.9, y = random(CGFloat(height)) * 0.8
            let rx = 12 + random(44), ry = 7 + random(20)
            context.saveGState()
            context.translateBy(x:x,y:y)
            context.rotate(by:random(.pi))
            context.fillEllipse(in:CGRect(x:-rx,y:-ry,width:rx * 2,height:ry * 2))
            context.restoreGState()
        }
        guard let raw = context.makeImage() else { return nil }
        let input = CIImage(cgImage:raw)
        guard let filter = CIFilter(name:"CIGaussianBlur",parameters:[kCIInputImageKey:input,kCIInputRadiusKey:13]),
              let output = filter.outputImage?.cropped(to:input.extent),
              let blurred = CIContext().createCGImage(output,from:output.extent) else { return nil }
        let image = NSImage(cgImage:blurred,size:NSSize(width:width,height:height))
        image.isTemplate = true
        return image
    }()
}

/// 房间的透视线：四面墙汇向消失点，后墙上有一扇门。
struct KeyPortRoomDrawing: Shape {
    /// 消失点，按画布比例。
    var focus: CGPoint

    var animatableData: AnimatablePair<CGFloat,CGFloat> {
        get { AnimatablePair(focus.x,focus.y) }
        set { focus = CGPoint(x:newValue.first,y:newValue.second) }
    }

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        let cx = rect.minX + w * focus.x, cy = rect.minY + h * focus.y
        let back = CGRect(x:cx - w * 0.17,y:cy - h * 0.21,width:w * 0.34,height:h * 0.42)
        var path = Path()
        path.move(to:CGPoint(x:back.minX,y:back.minY)); path.addLine(to:CGPoint(x:rect.minX,y:rect.minY))
        path.move(to:CGPoint(x:back.maxX,y:back.minY)); path.addLine(to:CGPoint(x:rect.maxX,y:rect.minY))
        path.move(to:CGPoint(x:back.minX,y:back.maxY)); path.addLine(to:CGPoint(x:rect.minX,y:rect.maxY))
        path.move(to:CGPoint(x:back.maxX,y:back.maxY)); path.addLine(to:CGPoint(x:rect.maxX,y:rect.maxY))
        path.addRect(back)
        // 后墙上的门：门缝朝着光。
        let door = CGRect(x:back.minX + back.width * 0.60,y:back.minY + back.height * 0.34,
                          width:back.width * 0.21,height:back.height * 0.66)
        path.addRect(door)
        path.addEllipse(in:CGRect(x:door.minX + door.width * 0.74,y:door.midY - 1.5,width:3,height:3))
        return path
    }
}

/// 消失点上的十字线。机械主题用信号色画，其余主题不画。
struct KeyPortFocusMark: Shape {
    var focus: CGPoint

    var animatableData: AnimatablePair<CGFloat,CGFloat> {
        get { AnimatablePair(focus.x,focus.y) }
        set { focus = CGPoint(x:newValue.first,y:newValue.second) }
    }

    func path(in rect: CGRect) -> Path {
        let x = rect.minX + rect.width * focus.x, y = rect.minY + rect.height * focus.y
        var path = Path()
        path.move(to:CGPoint(x:x - 7,y:y)); path.addLine(to:CGPoint(x:x + 7,y:y))
        path.move(to:CGPoint(x:x,y:y - 7)); path.addLine(to:CGPoint(x:x,y:y + 7))
        return path
    }
}

/// 制图桌边沿的刻度。
struct KeyPortRuler: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        var x = rect.minX + 12
        var index = 0
        while x < rect.maxX - 8 {
            path.move(to:CGPoint(x:x,y:rect.maxY))
            path.addLine(to:CGPoint(x:x,y:rect.maxY - (index % 5 == 0 ? 9 : 4)))
            x += 24
            index += 1
        }
        return path
    }
}

/// 整个窗口的背景：画布色，窗光从左上进，对面墙上有反光，房间的透视线若隐若现。
/// 换页时消失点移到下一间，所以每一页都是一间房。
struct KeyPortRoomBackdrop: View {
    /// 第几间，按侧栏的页面顺序。
    var room: Int
    @Environment(\.colorScheme) private var appearance
    @ObservedObject private var store = KeyPortRoom.shared
    @ReducedMotion private var reduceMotion

    private static let stops: [(CGFloat,CGFloat)] = [(0.66,0.40),(0.58,0.46),(0.70,0.36),(0.54,0.38),(0.64,0.48),(0.60,0.34)]

    var body: some View {
        let spec = store.spec(appearance)
        let focus = CGPoint(x:Self.stops[max(0,min(Self.stops.count - 1,room))].0,
                            y:Self.stops[max(0,min(Self.stops.count - 1,room))].1)
        GeometryReader { proxy in
            let size = proxy.size
            let reach = max(size.width,size.height)
            ZStack(alignment:.topLeading) {
                KeyPortColor.canvas
                RadialGradient(colors:[KeyPortColor.keyLight,KeyPortColor.keyLight.opacity(0)],
                               center:.topLeading,startRadius:0,endRadius:reach * 0.7)
                RadialGradient(colors:[KeyPortColor.bounceLight,KeyPortColor.bounceLight.opacity(0)],
                               center:.bottomTrailing,startRadius:0,endRadius:reach * 0.55)
                if !spec.dark, let dapple = KeyPortDapple.image {
                    Image(nsImage:dapple)
                        .resizable().aspectRatio(contentMode:.fill)
                        .frame(width:size.width * 0.86,height:size.height * 0.9)
                        .foregroundStyle(KeyPortColor.shadow.opacity(0.085))
                        .frame(width:size.width,height:size.height,alignment:.topLeading)
                        .clipped()
                }
                KeyPortRoomDrawing(focus:focus)
                    .stroke(KeyPortColor.drawing,lineWidth:1)
                    .animation(reduceMotion ? nil : KeyPortMotion.room,value:room)
                if spec.dark {
                    KeyPortRuler().stroke(KeyPortColor.drawing,lineWidth:1)
                    KeyPortFocusMark(focus:focus)
                        .stroke(KeyPortColor.signal.opacity(0.75),lineWidth:1)
                        .animation(reduceMotion ? nil : KeyPortMotion.room,value:room)
                }
            }
        }
        .accessibilityHidden(true)
    }
}
