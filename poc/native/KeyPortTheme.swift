import AppKit
import CoreText
import SwiftUI

// 每个主题是一间房间：四间日光房，配色取自海盐、森雾、雾玫、晴空；一间夜里的制图室，星灰、爱马仕橙、极致黑。
// 所有圆角面都摆在同一束光里：光从左上方的窗户进来，阴影朝右下落。

private func srgb(_ hex: UInt32,_ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed:CGFloat((hex >> 16) & 0xFF)/255,green:CGFloat((hex >> 8) & 0xFF)/255,
            blue:CGFloat(hex & 0xFF)/255,alpha:alpha)
}

/// 一间房间的全部颜色。文字对背景不低于 4.5:1，信号色不低于 3:1。
struct KeyPortThemeSpec {
    let id: String
    let dark: Bool
    let canvas, canvasLift, surface, raised, sunken: NSColor
    let ink, inkSoft, hairline: NSColor
    /// signal 用于进度、开关和细描边；accent 是配色卡的主色，wash 是它铺开的淡底。
    let signal, signalText, accent, wash: NSColor
    let primary, onPrimary, controlTint: NSColor
    /// 编辑栏和新建面板打开时压暗内容区。
    let scrim: NSColor
    let success, failure, pending: NSColor
    /// 阴影带一点房间的颜色，比纯黑更柔和。
    let shadow: NSColor
    let shadowStrength: Double
    /// 面上沿的倒角高光。
    let bevel: NSColor
    /// 窗边的主光和对面墙上的反光。
    let keyLight, bounceLight: NSColor
    let chip, chipStroke, chipGlyph: NSColor
    /// 三层阴影：贴地的接触影、主光投下的影、浮层的深影。浓度已按房间调好。
    let shadowContact, shadowKey, shadowDeep: NSColor
    /// 玻璃面上叠的一层房间色，让磨砂玻璃带一点房间的温度。
    let glass: NSColor
    /// 背景里房间透视线的颜色。
    let drawing: NSColor
    /// 选中面边缘的一线亮光。机械主题用爱马仕橙，日光房间用信号色。
    let glint: NSColor
    /// 配色卡上的三块样色。
    let swatches: [(name: String, hex: UInt32)]

    init(id: String,dark: Bool = false,canvas: UInt32,canvasLift: UInt32,surface: UInt32,raised: UInt32,sunken: UInt32,
         ink: UInt32,inkSoft: UInt32,hairline: CGFloat = 0.09,signal: UInt32,signalText: UInt32,wash: UInt32,washAlpha: CGFloat,
         primary: UInt32,onPrimary: UInt32,controlTint: UInt32,success: UInt32,failure: UInt32,pending: UInt32,
         shadow: UInt32,shadowStrength: Double,bevel: (UInt32,CGFloat) = (0xFFFFFF,0.9),
         keyLight: (UInt32,CGFloat),bounceLight: (UInt32,CGFloat),chip: UInt32 = 0xFFFFFF,chipStroke: CGFloat = 0.08,
         swatches: [(String,UInt32)]) {
        self.id = id
        self.dark = dark
        self.canvas = srgb(canvas); self.canvasLift = srgb(canvasLift)
        self.surface = srgb(surface); self.raised = srgb(raised); self.sunken = srgb(sunken)
        self.ink = srgb(ink); self.inkSoft = srgb(inkSoft)
        self.hairline = srgb(dark ? inkSoft : ink,hairline)
        self.signal = srgb(signal); self.signalText = srgb(signalText)
        self.accent = srgb(wash); self.wash = srgb(wash,washAlpha)
        self.primary = srgb(primary); self.onPrimary = srgb(onPrimary); self.controlTint = srgb(controlTint)
        self.scrim = dark ? srgb(0x000000,0.55) : srgb(shadow,0.16)
        self.success = srgb(success); self.failure = srgb(failure); self.pending = srgb(pending)
        self.shadow = srgb(shadow); self.shadowStrength = shadowStrength
        self.bevel = srgb(bevel.0,bevel.1)
        self.keyLight = srgb(keyLight.0,keyLight.1); self.bounceLight = srgb(bounceLight.0,bounceLight.1)
        self.chip = srgb(chip); self.chipStroke = srgb(ink,chipStroke)
        self.chipGlyph = dark ? srgb(0x2B2F33) : srgb(signalText)
        let depth = CGFloat(shadowStrength)
        self.shadowContact = srgb(shadow,min(0.10*depth,0.6))
        self.shadowKey = srgb(shadow,min(0.085*depth,0.7))
        self.shadowDeep = srgb(shadow,min(0.17*depth,0.85))
        self.glass = dark ? srgb(surface,0.62) : srgb(surface,0.58)
        self.drawing = dark ? srgb(inkSoft,0.085) : srgb(ink,0.05)
        self.glint = srgb(signal,dark ? 0.95 : 0.6)
        self.swatches = swatches.map { (name:$0.0,hex:$0.1) }
    }

    func color(_ pick: KeyPath<KeyPortThemeSpec,NSColor>) -> Color { Color(nsColor:self[keyPath:pick]) }

    /// 0–255 的 sRGB 分量，给逐帧绘制的 Canvas 用。
    func rgb(_ pick: KeyPath<KeyPortThemeSpec,NSColor>) -> (Double,Double,Double) {
        guard let color = self[keyPath:pick].usingColorSpace(.sRGB) else { return (0,0,0) }
        return (Double(color.redComponent)*255,Double(color.greenComponent)*255,Double(color.blueComponent)*255)
    }
}

extension KeyPortThemeSpec {
    static let tide = KeyPortThemeSpec(
        id:"tide",canvas:0xE9EEF0,canvasLift:0xF4F7F8,surface:0xF8FAFA,raised:0xFFFFFF,sunken:0xE1E8EB,
        ink:0x1A2A34,inkSoft:0x4C5E68,signal:0x47809E,signalText:0x2C6280,wash:0xAFCBDA,washAlpha:0.62,
        primary:0x2B5970,onPrimary:0xF8FAFA,controlTint:0x47809E,success:0x216E5B,failure:0xA2372F,pending:0x82531A,
        shadow:0x1E3A4A,shadowStrength:1,keyLight:(0xAFCBDA,0.55),bounceLight:(0xC9D2D5,0.5),
        swatches:[("海盐蓝",0xAFCBDA),("云雾白",0xF5F7F6),("贝壳灰",0xC9D2D5)])
    static let grove = KeyPortThemeSpec(
        id:"grove",canvas:0xECE7DB,canvasLift:0xF5F1E8,surface:0xFAF8F2,raised:0xFFFEFA,sunken:0xE3DDCF,
        ink:0x1E2A24,inkSoft:0x515D56,signal:0x4F7E6F,signalText:0x335D4C,wash:0xB5C1B0,washAlpha:0.66,
        primary:0x35594C,onPrimary:0xFAF8F2,controlTint:0x4F7E6F,success:0x27684D,failure:0xA0372F,pending:0x7E5118,
        shadow:0x2C3A2E,shadowStrength:1,keyLight:(0x7FA69A,0.34),bounceLight:(0xB5C1B0,0.5),
        swatches:[("森雾青",0x7FA69A),("亚麻米",0xE6DCC8),("苔灰绿",0xB5C1B0)])
    static let rose = KeyPortThemeSpec(
        id:"rose",canvas:0xF0E8E3,canvasLift:0xF7F2EE,surface:0xFCF9F7,raised:0xFFFFFF,sunken:0xE9DFD9,
        ink:0x31262A,inkSoft:0x655555,signal:0x9E6A72,signalText:0x7B4C56,wash:0xD8B4B6,washAlpha:0.62,
        primary:0x7A4E57,onPrimary:0xFCF9F7,controlTint:0x9E6A72,success:0x326A56,failure:0xA2352F,pending:0x82531C,
        shadow:0x4A2E32,shadowStrength:0.95,keyLight:(0xD8B4B6,0.5),bounceLight:(0xA78F88,0.28),
        swatches:[("雾玫粉",0xD8B4B6),("珍珠白",0xF7F2EE),("暮灰棕",0xA78F88)])
    static let sky = KeyPortThemeSpec(
        id:"sky",canvas:0xF0EFE6,canvasLift:0xF8F7F0,surface:0xFCFCF8,raised:0xFFFFFF,sunken:0xE8E6DB,
        ink:0x1A2A3D,inkSoft:0x4B596C,signal:0x4277B8,signalText:0x2A5A96,wash:0xA8C7E8,washAlpha:0.62,
        primary:0x2C5A92,onPrimary:0xFFFFFF,controlTint:0x4277B8,success:0x216A56,failure:0xA6372F,pending:0x7C5715,
        shadow:0x1E2E4A,shadowStrength:1,keyLight:(0xF3E1A0,0.62),bounceLight:(0xA8C7E8,0.5),
        swatches:[("晴空蓝",0xA8C7E8),("柔雏黄",0xF3E1A0),("云纱白",0xF8F7F1)])
    /// 官方深色：极致黑的制图室，星灰的线，爱马仕橙只给正在发生的事。
    static let machine = KeyPortThemeSpec(
        id:"machine",dark:true,canvas:0x010101,canvasLift:0x08090A,surface:0x0D0E0F,raised:0x141617,sunken:0x000000,
        ink:0xECEEEF,inkSoft:0xB0B7BC,hairline:0.15,signal:0xFF8A00,signalText:0xFF9F33,wash:0xFF8A00,washAlpha:0.13,
        primary:0xFF8A00,onPrimary:0x010101,controlTint:0xD96F00,success:0x5FD3A6,failure:0xFF5D6A,pending:0xFFB25C,
        shadow:0x000000,shadowStrength:2.4,bevel:(0xDDE2E6,0.16),keyLight:(0xFF8A00,0.12),bounceLight:(0xB0B7BC,0.07),
        chip:0xECEEEF,chipStroke:0,
        swatches:[("星灰",0xB0B7BC),("爱马仕橙",0xFF8A00),("极致黑",0x010101)])
}

/// 浅色配色。深色只有机械一套。
enum KeyPortLightTheme: String, CaseIterable, Identifiable {
    case tide, grove, rose, sky

    var id: String { rawValue }
    var spec: KeyPortThemeSpec {
        switch self {
        case .tide: return .tide
        case .grove: return .grove
        case .rose: return .rose
        case .sky: return .sky
        }
    }
    var title: String {
        switch self {
        case .tide: return L("海盐")
        case .grove: return L("森雾")
        case .rose: return L("雾玫")
        case .sky: return L("晴空")
        }
    }
    var mood: String {
        switch self {
        case .tide: return L("清透 · 安静 · 舒适")
        case .grove: return L("自然 · 松弛 · 高级")
        case .rose: return L("温柔 · 舒缓 · 治愈")
        case .sky: return L("明朗 · 放松 · 舒心")
        }
    }
}

extension KeyPortLightTheme {
    static let defaultsKey = "desktopLightTheme"
    static var stored: KeyPortLightTheme {
        KeyPortLightTheme(rawValue:UserDefaults.standard.string(forKey:defaultsKey) ?? "") ?? .tide
    }
}

extension KeyPortThemeSpec: Equatable {
    static func == (lhs: KeyPortThemeSpec,rhs: KeyPortThemeSpec) -> Bool { lhs.id == rhs.id }
}

extension KeyPortThemeSpec {
    /// 深色外观用机械主题，浅色外观用所选的浅色房间。
    static func resolve(_ appearance: NSAppearance) -> KeyPortThemeSpec {
        appearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua ? .machine : KeyPortThemeStore.light
    }

    /// SwiftUI 侧按当前明暗取房间。
    static func current(_ scheme: ColorScheme) -> KeyPortThemeSpec {
        scheme == .dark ? .machine : KeyPortThemeStore.light
    }

    /// 样色的 SwiftUI 颜色，可以往亮或暗调：正数掺白，负数掺黑。
    static func tone(_ hex: UInt32,_ amount: Double = 0) -> Color {
        let channels = [(hex >> 16) & 0xFF,(hex >> 8) & 0xFF,hex & 0xFF].map { Double($0)/255 }
        let mixed = channels.map { amount >= 0 ? $0 + (1-$0)*amount : $0 * (1+amount) }
        return Color(.sRGB,red:mixed[0],green:mixed[1],blue:mixed[2],opacity:1)
    }
}

extension NSColor {
    /// 按名字取当前房间的颜色，外观或房间变化后重新解析。
    static func keyport(_ pick: KeyPath<KeyPortThemeSpec,NSColor>) -> NSColor {
        NSColor(name:nil) { appearance in KeyPortThemeSpec.resolve(appearance)[keyPath:pick] }
    }
}

/// 当前浅色房间。颜色在绘制时读取，可能来自任意线程，所以加锁。
enum KeyPortThemeStore {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var current = KeyPortLightTheme.stored.spec

    static var light: KeyPortThemeSpec {
        get { lock.lock(); defer { lock.unlock() }; return current }
        set { lock.lock(); current = newValue; lock.unlock() }
    }
}

extension KeyPortThemeStore {
    /// 换房间：颜色在下一次解析时取新值。SwiftUI 只在明暗变化时重新解析动态颜色，
    /// 同为浅色的两间房互换时不会重画，所以视图层按房间编号重建（见 Desktop.swift 的 roomID）。
    /// refresh 为假时只换数据，由随后的外观切换负责重画。
    @MainActor static func apply(_ spec: KeyPortThemeSpec,refresh: Bool = true) {
        guard spec.id != light.id else { return }
        light = spec
        KeyPortRoom.shared.light = spec
        guard refresh else { return }
        // 窗口底色换一个新对象，窗口框架才会按新房间重画。
        for (window,pick) in painted.compactMap({ entry in entry.window.map { ($0,entry.pick) } }) {
            window.backgroundColor = NSColor.keyport(pick)
        }
        painted.removeAll { $0.window == nil }
    }

    /// 窗口底色用房间颜色。缩放时露出的部分与画布一致，不闪白；换房间时一起换。
    @MainActor static func paint(_ window: NSWindow,_ pick: KeyPath<KeyPortThemeSpec,NSColor> = \.canvas) {
        window.backgroundColor = NSColor.keyport(pick)
        painted.removeAll { $0.window == nil || $0.window === window }
        painted.append(PaintedWindow(window:window,pick:pick))
    }

    private struct PaintedWindow {
        weak var window: NSWindow?
        let pick: KeyPath<KeyPortThemeSpec,NSColor>
    }
    @MainActor private static var painted = [PaintedWindow]()
}

/// 给逐帧绘制或按房间换图形的视图订阅：浅色房间一换，它们就重画。
@MainActor final class KeyPortRoom: ObservableObject {
    static let shared = KeyPortRoom()
    @Published fileprivate(set) var light = KeyPortThemeStore.light

    func spec(_ scheme: ColorScheme) -> KeyPortThemeSpec { scheme == .dark ? .machine : light }
}

/// 随包字体：Instrument Serif 做标题和展示数字，中文接宋体细体；Doto 点阵体只给机械主题的数字。两者都是 OFL。
enum KeyPortFonts {
    private static let registered: Bool = {
        let folder = assets.appendingPathComponent("Fonts")
        let files = (try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)) ?? []
        for file in files where file.pathExtension == "ttf" {
            CTFontManagerRegisterFontsForURL(file as CFURL,.process,nil)
        }
        return true
    }()

    private static func available(_ name: String) -> Bool {
        _ = registered
        return (CTFontCreateWithName(name as CFString,12,nil) as CTFont).postScriptName == name
    }

    private static func cascade(_ name: String,size: CGFloat,chinese: String) -> CTFont {
        let fallback = [CTFontDescriptorCreateWithNameAndSize(chinese as CFString,size)] as CFArray
        let attributes = [kCTFontNameAttribute:name,kCTFontCascadeListAttribute:fallback] as [CFString:Any]
        return CTFontCreateWithFontDescriptor(CTFontDescriptorCreateWithAttributes(attributes as CFDictionary),size,nil)
    }

    static let hasDisplay = available("InstrumentSerif-Regular")
    static let hasDots = available("Doto-Black_Regular")

    /// 展示标题。没有随包字体时退回系统衬线体。
    static func display(_ size: CGFloat) -> Font {
        hasDisplay ? Font(cascade("InstrumentSerif-Regular",size:size,chinese:"STSongti-SC-Light"))
                   : .system(size:size*0.86,weight:.regular,design:.serif)
    }

    static func displayItalic(_ size: CGFloat) -> Font {
        available("InstrumentSerif-Italic") ? Font(cascade("InstrumentSerif-Italic",size:size,chinese:"STSongti-SC-Light"))
                                            : .system(size:size*0.86,design:.serif).italic()
    }

    /// 点阵数字。宽度固定，滚动时不挤动旁边的文字。
    static func dots(_ size: CGFloat,weight: CGFloat = 640,round: CGFloat = 100) -> Font {
        guard hasDots else { return .system(size:size*0.92,weight:.medium,design:.monospaced) }
        let base = CTFontDescriptorCreateWithNameAndSize("Doto-Black_Regular" as CFString,size)
        let weighted = CTFontDescriptorCreateCopyWithVariation(base,NSNumber(value:0x77676874),weight)
        let rounded = CTFontDescriptorCreateCopyWithVariation(weighted,NSNumber(value:0x524F4E44),round)
        return Font(CTFontCreateWithFontDescriptor(rounded,size,nil))
    }
}

private extension CTFont {
    var postScriptName: String { CTFontCopyPostScriptName(self) as String }
}
