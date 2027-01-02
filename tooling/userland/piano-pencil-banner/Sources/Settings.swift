import AppKit
import Foundation

enum RenderMode: String, CaseIterable {
    case mode3D = "3d"
    case mode2D = "2d"

    static let defaultsKey = "RenderMode"

    var displayName: String {
        switch self {
        case .mode3D: return "3D 金属磨砂"
        case .mode2D: return "2D 高清扫光"
        }
    }

    static func loadDefault() -> RenderMode {
        if let raw = UserDefaults.standard.string(forKey: defaultsKey),
           let parsed = RenderMode(rawValue: raw.lowercased()) {
            return parsed
        }
        return .mode3D
    }

    static func saveDefault(_ mode: RenderMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: defaultsKey)
        UserDefaults.standard.synchronize()
    }
}

enum GlassMode: String, CaseIterable {
    case crystalGlass = "crystal"
    case nativeGlass = "native"
    case selfContained = "self"

    static let defaultsKey = "GlassMode"

    var displayName: String {
        switch self {
        case .crystalGlass: return "Crystal 水晶玻璃"
        case .nativeGlass: return "Native 原生 Clear"
        case .selfContained: return "Self 自绘磨砂"
        }
    }

    static func loadDefault() -> GlassMode {
        if let raw = UserDefaults.standard.string(forKey: defaultsKey),
           let parsed = GlassMode(rawValue: raw.lowercased()) {
            return parsed
        }
        return .crystalGlass
    }

    static func saveDefault(_ mode: GlassMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: defaultsKey)
        UserDefaults.standard.synchronize()
    }
}

enum AppearanceMode: String, CaseIterable {
    case auto = "auto"
    case light = "light"
    case dark = "dark"

    static let defaultsKey = "AppearanceMode"

    var displayName: String {
        switch self {
        case .auto: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .auto: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    static func loadDefault() -> AppearanceMode {
        if let raw = UserDefaults.standard.string(forKey: defaultsKey),
           let parsed = AppearanceMode(rawValue: raw.lowercased()) {
            return parsed
        }
        return .auto
    }

    static func saveDefault(_ mode: AppearanceMode) {
        UserDefaults.standard.set(mode.rawValue, forKey: defaultsKey)
        UserDefaults.standard.synchronize()
    }
}

enum BannerPosition: String, CaseIterable {
    case topCenter = "topCenter"
    case topLeft = "topLeft"
    case topRight = "topRight"

    var displayName: String {
        switch self {
        case .topCenter: return "顶部居中"
        case .topLeft: return "顶部靠左"
        case .topRight: return "顶部靠右"
        }
    }
}

enum StylusColorPreset: String, CaseIterable {
    case graphite = "graphite"
    case pearlWhite = "pearlWhite"
    case spaceSilver = "spaceSilver"

    var displayName: String {
        switch self {
        case .graphite: return "曜石黑"
        case .pearlWhite: return "珍珠白"
        case .spaceSilver: return "星空银"
        }
    }
}

enum StylusModelPreset: String, CaseIterable {
    case xiaomiFocusPenWhite = "xiaomi_focus_pen_white"
    case xiaomiFocusPenBlack = "xiaomi_focus_pen_black"
    case xiaomiSmartPen2 = "xiaomi_smart_pen_2"
    case oppoPencil2Pro = "oppo_pencil_2_pro"
    case oppoPencil2White = "oppo_pencil_2_white"
    case oppoPencil2Black = "oppo_pencil_2_black"
    case oppoPencil2R = "oppo_pencil_2r"
    case onePlusStylo2 = "oneplus_stylo_2"
    case onePlusStylo2White = "oneplus_stylo_2_white"
    case oppoPencil3 = "oppo_pencil_3"
    case oppoPencil1 = "oppo_pencil_1"

    var displayName: String {
        switch self {
        case .xiaomiFocusPenWhite: return "小米焦点触控笔（白金版）"
        case .xiaomiFocusPenBlack: return "小米焦点触控笔（曜石黑）"
        case .xiaomiSmartPen2: return "小米灵感触控笔 2 代（极简白）"
        case .oppoPencil2Pro: return "OPPO Pencil 2 Pro（曜石黑皮纹）"
        case .oppoPencil2White: return "OPPO Pencil 2（珍珠白）"
        case .oppoPencil2Black: return "OPPO Pencil 2（哑光黑）"
        case .oppoPencil2R: return "OPPO Pencil 2R（白黑撞色）"
        case .onePlusStylo2: return "一加手写笔 2 / Stylo 2（曜石黑）"
        case .onePlusStylo2White: return "一加手写笔 2（凝光白）"
        case .oppoPencil3: return "OPPO Pencil 3 / 3 Pro（极简白）"
        case .oppoPencil1: return "OPPO Pencil（初代光面）"
        }
    }

    var shortName: String {
        switch self {
        case .xiaomiFocusPenWhite, .xiaomiFocusPenBlack: return "Xiaomi Focus Pen"
        case .xiaomiSmartPen2: return "Xiaomi Smart Pen 2"
        case .oppoPencil2Pro: return "OPPO Pencil 2 Pro"
        case .oppoPencil2White: return "OPPO Pencil 2"
        case .oppoPencil2Black: return "OPPO Pencil 2"
        case .oppoPencil2R: return "OPPO Pencil 2R"
        case .onePlusStylo2: return "OnePlus Stylo 2"
        case .onePlusStylo2White: return "OnePlus Stylo 2"
        case .oppoPencil3: return "OPPO Pencil 3"
        case .oppoPencil1: return "OPPO Pencil"
        }
    }

    var defaultWordmark: String {
        switch self {
        case .xiaomiFocusPenWhite, .xiaomiFocusPenBlack, .xiaomiSmartPen2:
            return "xiaomi"
        case .onePlusStylo2, .onePlusStylo2White:
            return "OnePlus"
        default:
            return "oppo"
        }
    }

    var defaultColorPreset: StylusColorPreset {
        switch self {
        case .xiaomiFocusPenBlack, .oppoPencil2Pro, .oppoPencil2Black, .onePlusStylo2:
            return .graphite
        case .xiaomiFocusPenWhite, .xiaomiSmartPen2, .oppoPencil2White, .oppoPencil2R, .onePlusStylo2White, .oppoPencil3, .oppoPencil1:
            return .pearlWhite
        }
    }

    /// Relative resource name inside `Contents/Resources/` (without `.png`).
    var pngResourceSubpath: String {
        switch self {
        case .oppoPencil2Pro: return "oppo_pencil_2_pro"
        default: return "styluses/\(rawValue)"
        }
    }

    /// Allows lookup by exact rawValue or simplified aliases.
    static func find(_ raw: String) -> StylusModelPreset? {
        let lower = raw.lowercased().replacingOccurrences(of: "-", with: "_")
        return allCases.first { $0.rawValue.lowercased() == lower }
    }
}

struct BannerPreset {
    let id: String
    let displayName: String
    let summary: String
    let applyTo: (inout BannerSettings) -> Void

    static let all: [BannerPreset] = [
        BannerPreset(
            id: "author",
            displayName: "小米焦点笔推荐",
            summary: "小米平板 8 Pro / macOS 27 推荐调校：3D 小米焦点触控笔 + Crystal 水晶玻璃 + 深色外观",
            applyTo: { s in
                let ioSvc = s.ioServiceName
                let suite = s.penDefaultsSuite
                var next = BannerSettings.default
                next.renderMode = .mode3D
                next.glassMode = .crystalGlass
                next.appearanceMode = .dark
                next.showMenuBarIcon = true
                next.blurRadius = 1.9
                next.saturation = 0.90
                next.darkWashAlpha = 0.27
                next.lightWashAlpha = 0.22
                next.rimIntensity = 1.0
                next.position = .topCenter
                next.topOffset = 12.0
                next.horizontalMargin = 24.0
                next.displayDuration = 3.2
                next.mislocatedDuration = 3.5
                next.bannerScale = 1.0
                next.animationSpeed = 1.0
                next.enableSpin3D = true
                next.spinTurns = 1.04
                next.enablePercentRoll = true
                next.showBatteryPercentage = true
                next.showChargingBolt = true
                next.lowBatteryThreshold = 20
                next.ioServiceName = ioSvc
                next.penDefaultsSuite = suite
                s = next.clamped()
            }
        ),
        BannerPreset(
            id: "native",
            displayName: "原生清爽",
            summary: "3D + macOS 原生 NSGlassEffectView(.clear) + 外观跟随系统",
            applyTo: { s in
                s.renderMode = .mode3D
                s.glassMode = .nativeGlass
                s.appearanceMode = .auto
                s.position = .topCenter
                s.topOffset = 12.0
                s.bannerScale = 1.0
                s.animationSpeed = 1.0
                s.enableSpin3D = true
                s.spinTurns = 1.04
                s.enablePercentRoll = true
                s.showBatteryPercentage = true
                s.showChargingBolt = true
                s = s.clamped()
            }
        ),
        BannerPreset(
            id: "minimal2d",
            displayName: "轻量 2D",
            summary: "2D 高清扫光 + 自绘磨砂玻璃 + 外观跟随系统，兼容旧版 macOS 且极低开销",
            applyTo: { s in
                s.renderMode = .mode2D
                s.glassMode = .selfContained
                s.appearanceMode = .auto
                s.position = .topCenter
                s.topOffset = 12.0
                s.bannerScale = 1.0
                s.animationSpeed = 1.08
                s.enablePercentRoll = true
                s.showBatteryPercentage = true
                s.showChargingBolt = true
                s = s.clamped()
            }
        ),
        BannerPreset(
            id: "showcase",
            displayName: "清晰展示",
            summary: "3D + Crystal 高可读度磨砂（更强模糊/底色/高光，略微放大，适合高对比壁纸或录屏）",
            applyTo: { s in
                s.renderMode = .mode3D
                s.glassMode = .crystalGlass
                s.appearanceMode = .dark
                s.blurRadius = 3.2
                s.saturation = 0.88
                s.darkWashAlpha = 0.36
                s.lightWashAlpha = 0.28
                s.rimIntensity = 1.25
                s.bannerScale = 1.08
                s.displayDuration = 4.2
                s.mislocatedDuration = 4.5
                s.animationSpeed = 0.96
                s.enableSpin3D = true
                s.spinTurns = 1.04
                s.enablePercentRoll = true
                s.showBatteryPercentage = true
                s.showChargingBolt = true
                s = s.clamped()
            }
        )
    ]

    static func find(_ id: String) -> BannerPreset? {
        all.first { $0.id.lowercased() == id.lowercased() }
    }
}

enum BannerIPC {
    static let modeChanged = Notification.Name("org.piano.pencilbanner.modeChanged")
    static let glassChanged = Notification.Name("org.piano.pencilbanner.glassChanged")
    static let appearanceChanged = Notification.Name("org.piano.pencilbanner.appearanceChanged")
    static let settingsChanged = Notification.Name("org.piano.pencilbanner.settingsChanged")
    static let openSettings = Notification.Name("org.piano.pencilbanner.openSettings")
    static let triggerDemo = Notification.Name("org.piano.pencilbanner.triggerDemo")
}

struct SettingDescriptor {
    let key: String
    let typeLabel: String
    let rangeLabel: String
    let summary: String
}

/// Single source of truth for all user-configurable PencilBanner options.
/// Persisted in `UserDefaults.standard` and broadcast live via `DistributedNotificationCenter`.
struct BannerSettings: Equatable {
    // Core
    var renderMode: RenderMode = .mode3D
    var glassMode: GlassMode = .crystalGlass
    var appearanceMode: AppearanceMode = .auto
    var showMenuBarIcon: Bool = true

    // Crystal glass fine-tuning
    var blurRadius: Double = 1.9            // 0.0 ... 12.0 px
    var saturation: Double = 0.90           // 0.0 ... 2.0
    var darkWashAlpha: Double = 0.27        // 0.0 ... 0.80
    var lightWashAlpha: Double = 0.22       // 0.0 ... 0.80
    var rimIntensity: Double = 1.0          // 0.0 ... 2.0

    // Layout & timing
    var position: BannerPosition = .topCenter
    var topOffset: Double = 12.0            // 0.0 ... 120.0 pt below visibleFrame.maxY
    var horizontalMargin: Double = 24.0     // 0.0 ... 120.0 pt (used for topLeft / topRight)
    var displayDuration: Double = 3.2       // 1.5 ... 10.0 s
    var mislocatedDuration: Double = 3.5    // 1.5 ... 10.0 s
    var bannerScale: Double = 1.0           // 0.80 ... 1.30

    // Motion & content
    var animationSpeed: Double = 1.0        // 0.60 ... 1.60 (higher = faster)
    var enableSpin3D: Bool = true
    var spinTurns: Double = 1.04            // 0.0 ... 2.0 turns
    var enablePercentRoll: Bool = true
    var showBatteryPercentage: Bool = true
    var showChargingBolt: Bool = true
    var lowBatteryThreshold: Int = 20       // 5 ... 40 %
    var customPenName: String = ""          // empty = auto-detect from driver or default

    // Stylus appearance & custom asset replacement
    var stylusModel: StylusModelPreset = .xiaomiFocusPenWhite
    var stylusColorPreset: StylusColorPreset = .pearlWhite
    var custom3DWordmark: String = ""       // empty = auto ("xiaomi" / "oppo" / "OnePlus" per model); "none" hides it
    var custom2DImagePath: String = ""      // empty = built-in PNG for selected stylusModel
    var custom3DModelPath: String = ""      // empty = built-in procedural 3D model for selected stylusModel
    var custom3DModelScale: Double = 1.0    // 0.50 ... 1.50 multiplier on auto-normalized 6.20 length

    // Advanced / driver integration (Xiaomi Pad 8 Pro PianoPenCharger + Bluetooth fallback)
    var ioServiceName: String = "PianoPenCharger"
    var penDefaultsSuite: String = "org.piano.pen"

    static let `default` = BannerSettings()

    private enum Keys {
        static let renderMode = "RenderMode"
        static let glassMode = "GlassMode"
        static let appearanceMode = "AppearanceMode"
        static let showMenuBarIcon = "ShowMenuBarIcon"
        static let blurRadius = "GlassBlurRadius"
        static let saturation = "GlassSaturation"
        static let darkWashAlpha = "GlassDarkWashAlpha"
        static let lightWashAlpha = "GlassLightWashAlpha"
        static let rimIntensity = "GlassRimIntensity"
        static let position = "BannerPosition"
        static let topOffset = "BannerTopOffset"
        static let horizontalMargin = "BannerHorizontalMargin"
        static let displayDuration = "DisplayDuration"
        static let mislocatedDuration = "MislocatedDuration"
        static let bannerScale = "BannerScale"
        static let animationSpeed = "AnimationSpeed"
        static let enableSpin3D = "EnableSpin3D"
        static let spinTurns = "SpinTurns"
        static let enablePercentRoll = "EnablePercentRoll"
        static let showBatteryPercentage = "ShowBatteryPercentage"
        static let showChargingBolt = "ShowChargingBolt"
        static let lowBatteryThreshold = "LowBatteryThreshold"
        static let customPenName = "CustomPenName"
        static let stylusModel = "StylusModel"
        static let stylusColorPreset = "StylusColorPreset"
        static let custom3DWordmark = "Custom3DWordmark"
        static let custom2DImagePath = "Custom2DImagePath"
        static let custom3DModelPath = "Custom3DModelPath"
        static let custom3DModelScale = "Custom3DModelScale"
        static let ioServiceName = "IOServiceName"
        static let penDefaultsSuite = "PenDefaultsSuite"
    }

    static let allDescriptors: [SettingDescriptor] = [
        SettingDescriptor(key: "renderMode", typeLabel: "enum", rangeLabel: "3d | 2d", summary: "手写笔渲染模式"),
        SettingDescriptor(key: "glassMode", typeLabel: "enum", rangeLabel: "crystal | native | self", summary: "玻璃材质模式"),
        SettingDescriptor(key: "appearanceMode", typeLabel: "enum", rangeLabel: "auto | light | dark", summary: "浅色/深色外观"),
        SettingDescriptor(key: "showMenuBarIcon", typeLabel: "bool", rangeLabel: "true | false", summary: "显示菜单栏图标"),
        SettingDescriptor(key: "blurRadius", typeLabel: "double", rangeLabel: "0.0..12.0", summary: "Crystal 玻璃模糊半径 (px)"),
        SettingDescriptor(key: "saturation", typeLabel: "double", rangeLabel: "0.0..2.0", summary: "Crystal 玻璃背景饱和度"),
        SettingDescriptor(key: "darkWashAlpha", typeLabel: "double", rangeLabel: "0.0..0.8", summary: "深色灰底不透明度"),
        SettingDescriptor(key: "lightWashAlpha", typeLabel: "double", rangeLabel: "0.0..0.8", summary: "浅色白底不透明度"),
        SettingDescriptor(key: "rimIntensity", typeLabel: "double", rangeLabel: "0.0..2.0", summary: "玻璃边缘高光强度倍率"),
        SettingDescriptor(key: "position", typeLabel: "enum", rangeLabel: "topCenter | topLeft | topRight", summary: "弹窗屏幕位置"),
        SettingDescriptor(key: "topOffset", typeLabel: "double", rangeLabel: "0.0..120.0", summary: "顶部间距 (pt)"),
        SettingDescriptor(key: "horizontalMargin", typeLabel: "double", rangeLabel: "0.0..120.0", summary: "左右贴边间距 (pt)"),
        SettingDescriptor(key: "displayDuration", typeLabel: "double", rangeLabel: "1.5..10.0", summary: "吸附弹窗停留时长 (s)"),
        SettingDescriptor(key: "mislocatedDuration", typeLabel: "double", rangeLabel: "1.5..10.0", summary: "偏移警告停留时长 (s)"),
        SettingDescriptor(key: "bannerScale", typeLabel: "double", rangeLabel: "0.8..1.3", summary: "弹窗缩放比例"),
        SettingDescriptor(key: "animationSpeed", typeLabel: "double", rangeLabel: "0.6..1.6", summary: "动画速度倍率"),
        SettingDescriptor(key: "enableSpin3D", typeLabel: "bool", rangeLabel: "true | false", summary: "3D 入场轴向旋转"),
        SettingDescriptor(key: "spinTurns", typeLabel: "double", rangeLabel: "0.0..2.0", summary: "3D 旋转圈数"),
        SettingDescriptor(key: "enablePercentRoll", typeLabel: "bool", rangeLabel: "true | false", summary: "电量数字滚动过渡"),
        SettingDescriptor(key: "showBatteryPercentage", typeLabel: "bool", rangeLabel: "true | false", summary: "显示电量百分比文字"),
        SettingDescriptor(key: "showChargingBolt", typeLabel: "bool", rangeLabel: "true | false", summary: "充电时显示闪电图标"),
        SettingDescriptor(key: "lowBatteryThreshold", typeLabel: "int", rangeLabel: "5..40", summary: "低电量变红阈值 (%)"),
        SettingDescriptor(key: "customPenName", typeLabel: "string", rangeLabel: "text", summary: "自定义手写笔名称（留空自动读取）"),
        SettingDescriptor(key: "stylusModel", typeLabel: "enum", rangeLabel: "xiaomi_focus_pen_white | xiaomi_focus_pen_black | xiaomi_smart_pen_2 | oppo_pencil_2_pro | ...", summary: "内置小米/OPPO/一加手写笔型号"),
        SettingDescriptor(key: "stylusColorPreset", typeLabel: "enum", rangeLabel: "graphite | pearlWhite | spaceSilver", summary: "内置 3D 笔身配色（oppo_pencil_2_pro 下可自由切换）"),
        SettingDescriptor(key: "custom3DWordmark", typeLabel: "string", rangeLabel: "text | none", summary: "内置 3D 标识文字（留空自动，none 隐藏）"),
        SettingDescriptor(key: "custom2DImagePath", typeLabel: "string", rangeLabel: "path", summary: "自定义 2D 透明底 PNG 路径（留空用内置）"),
        SettingDescriptor(key: "custom3DModelPath", typeLabel: "string", rangeLabel: "path", summary: "自定义 3D 模型路径 usdz/scn/obj/dae（留空用内置）"),
        SettingDescriptor(key: "custom3DModelScale", typeLabel: "double", rangeLabel: "0.5..1.5", summary: "自定义 3D 模型缩放倍率"),
        SettingDescriptor(key: "ioServiceName", typeLabel: "string", rangeLabel: "text", summary: "IOKit 充电服务名"),
        SettingDescriptor(key: "penDefaultsSuite", typeLabel: "string", rangeLabel: "text", summary: "读取笔名的 Defaults Suite")
    ]

    func clamped() -> BannerSettings {
        var copy = self
        copy.blurRadius = Self.clamp(blurRadius, 0.0, 12.0)
        copy.saturation = Self.clamp(saturation, 0.0, 2.0)
        copy.darkWashAlpha = Self.clamp(darkWashAlpha, 0.0, 0.80)
        copy.lightWashAlpha = Self.clamp(lightWashAlpha, 0.0, 0.80)
        copy.rimIntensity = Self.clamp(rimIntensity, 0.0, 2.0)
        copy.topOffset = Self.clamp(topOffset, 0.0, 120.0)
        copy.horizontalMargin = Self.clamp(horizontalMargin, 0.0, 120.0)
        copy.displayDuration = Self.clamp(displayDuration, 1.5, 10.0)
        copy.mislocatedDuration = Self.clamp(mislocatedDuration, 1.5, 10.0)
        copy.bannerScale = Self.clamp(bannerScale, 0.80, 1.30)
        copy.animationSpeed = Self.clamp(animationSpeed, 0.60, 1.60)
        copy.spinTurns = Self.clamp(spinTurns, 0.0, 2.0)
        copy.lowBatteryThreshold = max(5, min(40, lowBatteryThreshold))
        copy.customPenName = customPenName.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.custom3DWordmark = custom3DWordmark.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.custom2DImagePath = custom2DImagePath.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.custom3DModelPath = custom3DModelPath.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.custom3DModelScale = Self.clamp(custom3DModelScale, 0.50, 1.50)
        let svc = ioServiceName.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.ioServiceName = svc.isEmpty ? "PianoPenCharger" : svc
        copy.penDefaultsSuite = penDefaultsSuite.trimmingCharacters(in: .whitespacesAndNewlines)
        return copy
    }

    private static func clamp(_ value: Double, _ lo: Double, _ hi: Double) -> Double {
        guard value.isFinite else { return lo }
        return max(lo, min(hi, value))
    }

    static func load() -> BannerSettings {
        let d = UserDefaults.standard
        var s = BannerSettings()
        s.renderMode = RenderMode.loadDefault()
        s.glassMode = GlassMode.loadDefault()
        s.appearanceMode = AppearanceMode.loadDefault()

        if d.object(forKey: Keys.showMenuBarIcon) != nil { s.showMenuBarIcon = d.bool(forKey: Keys.showMenuBarIcon) }
        if d.object(forKey: Keys.blurRadius) != nil { s.blurRadius = d.double(forKey: Keys.blurRadius) }
        if d.object(forKey: Keys.saturation) != nil { s.saturation = d.double(forKey: Keys.saturation) }
        if d.object(forKey: Keys.darkWashAlpha) != nil { s.darkWashAlpha = d.double(forKey: Keys.darkWashAlpha) }
        if d.object(forKey: Keys.lightWashAlpha) != nil { s.lightWashAlpha = d.double(forKey: Keys.lightWashAlpha) }
        if d.object(forKey: Keys.rimIntensity) != nil { s.rimIntensity = d.double(forKey: Keys.rimIntensity) }

        if let rawPos = d.string(forKey: Keys.position),
           let parsedPos = BannerPosition(rawValue: rawPos) {
            s.position = parsedPos
        }
        if d.object(forKey: Keys.topOffset) != nil { s.topOffset = d.double(forKey: Keys.topOffset) }
        if d.object(forKey: Keys.horizontalMargin) != nil { s.horizontalMargin = d.double(forKey: Keys.horizontalMargin) }
        if d.object(forKey: Keys.displayDuration) != nil { s.displayDuration = d.double(forKey: Keys.displayDuration) }
        if d.object(forKey: Keys.mislocatedDuration) != nil { s.mislocatedDuration = d.double(forKey: Keys.mislocatedDuration) }
        if d.object(forKey: Keys.bannerScale) != nil { s.bannerScale = d.double(forKey: Keys.bannerScale) }

        if d.object(forKey: Keys.animationSpeed) != nil { s.animationSpeed = d.double(forKey: Keys.animationSpeed) }
        if d.object(forKey: Keys.enableSpin3D) != nil { s.enableSpin3D = d.bool(forKey: Keys.enableSpin3D) }
        if d.object(forKey: Keys.spinTurns) != nil { s.spinTurns = d.double(forKey: Keys.spinTurns) }
        if d.object(forKey: Keys.enablePercentRoll) != nil { s.enablePercentRoll = d.bool(forKey: Keys.enablePercentRoll) }
        if d.object(forKey: Keys.showBatteryPercentage) != nil { s.showBatteryPercentage = d.bool(forKey: Keys.showBatteryPercentage) }
        if d.object(forKey: Keys.showChargingBolt) != nil { s.showChargingBolt = d.bool(forKey: Keys.showChargingBolt) }
        if d.object(forKey: Keys.lowBatteryThreshold) != nil { s.lowBatteryThreshold = d.integer(forKey: Keys.lowBatteryThreshold) }
        if let name = d.string(forKey: Keys.customPenName) { s.customPenName = name }
        if let rawModel = d.string(forKey: Keys.stylusModel),
           let parsedModel = StylusModelPreset.find(rawModel) {
            s.stylusModel = parsedModel
        }
        if let rawColor = d.string(forKey: Keys.stylusColorPreset),
           let parsedColor = StylusColorPreset(rawValue: rawColor) {
            s.stylusColorPreset = parsedColor
        }
        if let wm = d.string(forKey: Keys.custom3DWordmark) { s.custom3DWordmark = wm }
        if let imgPath = d.string(forKey: Keys.custom2DImagePath) { s.custom2DImagePath = imgPath }
        if let modelPath = d.string(forKey: Keys.custom3DModelPath) { s.custom3DModelPath = modelPath }
        if d.object(forKey: Keys.custom3DModelScale) != nil { s.custom3DModelScale = d.double(forKey: Keys.custom3DModelScale) }
        if let svc = d.string(forKey: Keys.ioServiceName), !svc.isEmpty { s.ioServiceName = svc }
        if let suite = d.string(forKey: Keys.penDefaultsSuite) { s.penDefaultsSuite = suite }

        return s.clamped()
    }

    func save(broadcast: Bool = true) {
        let c = self.clamped()
        let d = UserDefaults.standard
        d.set(c.renderMode.rawValue, forKey: Keys.renderMode)
        d.set(c.glassMode.rawValue, forKey: Keys.glassMode)
        d.set(c.appearanceMode.rawValue, forKey: Keys.appearanceMode)
        d.set(c.showMenuBarIcon, forKey: Keys.showMenuBarIcon)
        d.set(c.blurRadius, forKey: Keys.blurRadius)
        d.set(c.saturation, forKey: Keys.saturation)
        d.set(c.darkWashAlpha, forKey: Keys.darkWashAlpha)
        d.set(c.lightWashAlpha, forKey: Keys.lightWashAlpha)
        d.set(c.rimIntensity, forKey: Keys.rimIntensity)
        d.set(c.position.rawValue, forKey: Keys.position)
        d.set(c.topOffset, forKey: Keys.topOffset)
        d.set(c.horizontalMargin, forKey: Keys.horizontalMargin)
        d.set(c.displayDuration, forKey: Keys.displayDuration)
        d.set(c.mislocatedDuration, forKey: Keys.mislocatedDuration)
        d.set(c.bannerScale, forKey: Keys.bannerScale)
        d.set(c.animationSpeed, forKey: Keys.animationSpeed)
        d.set(c.enableSpin3D, forKey: Keys.enableSpin3D)
        d.set(c.spinTurns, forKey: Keys.spinTurns)
        d.set(c.enablePercentRoll, forKey: Keys.enablePercentRoll)
        d.set(c.showBatteryPercentage, forKey: Keys.showBatteryPercentage)
        d.set(c.showChargingBolt, forKey: Keys.showChargingBolt)
        d.set(c.lowBatteryThreshold, forKey: Keys.lowBatteryThreshold)
        d.set(c.customPenName, forKey: Keys.customPenName)
        d.set(c.stylusModel.rawValue, forKey: Keys.stylusModel)
        d.set(c.stylusColorPreset.rawValue, forKey: Keys.stylusColorPreset)
        d.set(c.custom3DWordmark, forKey: Keys.custom3DWordmark)
        d.set(c.custom2DImagePath, forKey: Keys.custom2DImagePath)
        d.set(c.custom3DModelPath, forKey: Keys.custom3DModelPath)
        d.set(c.custom3DModelScale, forKey: Keys.custom3DModelScale)
        d.set(c.ioServiceName, forKey: Keys.ioServiceName)
        d.set(c.penDefaultsSuite, forKey: Keys.penDefaultsSuite)
        d.synchronize()

        if broadcast {
            DistributedNotificationCenter.default().postNotificationName(
                BannerIPC.settingsChanged,
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
        }
    }

    static func resetAll(broadcast: Bool = true) -> BannerSettings {
        let def = BannerSettings.default
        def.save(broadcast: broadcast)
        return def
    }

    static func parseBool(_ raw: String) -> Bool? {
        switch raw.lowercased() {
        case "1", "true", "yes", "on": return true
        case "0", "false", "no", "off": return false
        default: return nil
        }
    }

    func valueString(for key: String) -> String? {
        switch key.lowercased() {
        case "rendermode": return renderMode.rawValue
        case "glassmode": return glassMode.rawValue
        case "appearancemode": return appearanceMode.rawValue
        case "showmenubaricon": return String(showMenuBarIcon)
        case "blurradius": return String(format: "%.2f", blurRadius)
        case "saturation": return String(format: "%.2f", saturation)
        case "darkwashalpha": return String(format: "%.2f", darkWashAlpha)
        case "lightwashalpha": return String(format: "%.2f", lightWashAlpha)
        case "rimintensity": return String(format: "%.2f", rimIntensity)
        case "position": return position.rawValue
        case "topoffset": return String(format: "%.1f", topOffset)
        case "horizontalmargin": return String(format: "%.1f", horizontalMargin)
        case "displayduration": return String(format: "%.1f", displayDuration)
        case "mislocatedduration": return String(format: "%.1f", mislocatedDuration)
        case "bannerscale": return String(format: "%.2f", bannerScale)
        case "animationspeed": return String(format: "%.2f", animationSpeed)
        case "enablespin3d": return String(enableSpin3D)
        case "spinturns": return String(format: "%.2f", spinTurns)
        case "enablepercentroll": return String(enablePercentRoll)
        case "showbatterypercentage": return String(showBatteryPercentage)
        case "showchargingbolt": return String(showChargingBolt)
        case "lowbatterythreshold": return String(lowBatteryThreshold)
        case "custompenname": return customPenName
        case "stylusmodel": return stylusModel.rawValue
        case "styluscolorpreset": return stylusColorPreset.rawValue
        case "custom3dwordmark": return custom3DWordmark
        case "custom2dimagepath": return custom2DImagePath
        case "custom3dmodelpath": return custom3DModelPath
        case "custom3dmodelscale": return String(format: "%.2f", custom3DModelScale)
        case "ioservicename": return ioServiceName
        case "pendefaultssuite": return penDefaultsSuite
        default: return nil
        }
    }

    /// Applies a string key-value pair from CLI. Returns an error message on failure, or `nil` on success.
    mutating func applyKeyValue(_ key: String, _ value: String) -> String? {
        switch key.lowercased() {
        case "rendermode":
            guard let v = RenderMode(rawValue: value.lowercased()) else { return "无效值，可选: 3d | 2d" }
            renderMode = v
        case "glassmode":
            guard let v = GlassMode(rawValue: value.lowercased()) else { return "无效值，可选: crystal | native | self" }
            glassMode = v
        case "appearancemode":
            guard let v = AppearanceMode(rawValue: value.lowercased()) else { return "无效值，可选: auto | light | dark" }
            appearanceMode = v
        case "showmenubaricon":
            guard let v = Self.parseBool(value) else { return "无效布尔值，可选: true | false" }
            showMenuBarIcon = v
        case "blurradius":
            guard let v = Double(value) else { return "无效数字" }
            blurRadius = v
        case "saturation":
            guard let v = Double(value) else { return "无效数字" }
            saturation = v
        case "darkwashalpha":
            guard let v = Double(value) else { return "无效数字" }
            darkWashAlpha = v
        case "lightwashalpha":
            guard let v = Double(value) else { return "无效数字" }
            lightWashAlpha = v
        case "rimintensity":
            guard let v = Double(value) else { return "无效数字" }
            rimIntensity = v
        case "position":
            let match = BannerPosition.allCases.first { $0.rawValue.lowercased() == value.lowercased() }
            guard let v = match else { return "无效值，可选: topCenter | topLeft | topRight" }
            position = v
        case "topoffset":
            guard let v = Double(value) else { return "无效数字" }
            topOffset = v
        case "horizontalmargin":
            guard let v = Double(value) else { return "无效数字" }
            horizontalMargin = v
        case "displayduration":
            guard let v = Double(value) else { return "无效数字" }
            displayDuration = v
        case "mislocatedduration":
            guard let v = Double(value) else { return "无效数字" }
            mislocatedDuration = v
        case "bannerscale":
            guard let v = Double(value) else { return "无效数字" }
            bannerScale = v
        case "animationspeed":
            guard let v = Double(value) else { return "无效数字" }
            animationSpeed = v
        case "enablespin3d":
            guard let v = Self.parseBool(value) else { return "无效布尔值，可选: true | false" }
            enableSpin3D = v
        case "spinturns":
            guard let v = Double(value) else { return "无效数字" }
            spinTurns = v
        case "enablepercentroll":
            guard let v = Self.parseBool(value) else { return "无效布尔值，可选: true | false" }
            enablePercentRoll = v
        case "showbatterypercentage":
            guard let v = Self.parseBool(value) else { return "无效布尔值，可选: true | false" }
            showBatteryPercentage = v
        case "showchargingbolt":
            guard let v = Self.parseBool(value) else { return "无效布尔值，可选: true | false" }
            showChargingBolt = v
        case "lowbatterythreshold":
            guard let v = Int(value) else { return "无效整数" }
            lowBatteryThreshold = v
        case "custompenname":
            customPenName = value
        case "stylusmodel":
            guard let v = StylusModelPreset.find(value) else {
                let valid = StylusModelPreset.allCases.map(\.rawValue).joined(separator: " | ")
                return "无效笔型，可选: \(valid)"
            }
            stylusModel = v
            stylusColorPreset = v.defaultColorPreset
        case "styluscolorpreset":
            let match = StylusColorPreset.allCases.first { $0.rawValue.lowercased() == value.lowercased() }
            guard let v = match else { return "无效值，可选: graphite | pearlWhite | spaceSilver" }
            stylusColorPreset = v
        case "custom3dwordmark":
            custom3DWordmark = value
        case "custom2dimagepath":
            custom2DImagePath = value
        case "custom3dmodelpath":
            custom3DModelPath = value
        case "custom3dmodelscale":
            guard let v = Double(value) else { return "无效数字" }
            custom3DModelScale = v
        case "ioservicename":
            ioServiceName = value
        case "pendefaultssuite":
            penDefaultsSuite = value
        default:
            return "未知设置项: \(key)（运行 --list-settings 查看所有可选项）"
        }
        self = clamped()
        return nil
    }
}
