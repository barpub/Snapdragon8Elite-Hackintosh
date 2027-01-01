import AppKit
import QuartzCore

/// Dual-mode Apple Liquid Glass pill capsule:
/// - `.selfContained`: zero-flicker self-drawn frosted glass (safe fallback for Adreno 830)
/// - `.nativeGlass`: macOS 26+/27 native `NSGlassEffectView` with real optical refraction
final class CapsuleGlassView: NSView {
    private(set) var glassMode: GlassMode = .selfContained
    private var blurRadius: CGFloat = 1.9
    private var saturation: CGFloat = 0.90
    private var darkWashAlpha: CGFloat = 0.27
    private var lightWashAlpha: CGFloat = 0.22
    private var rimIntensity: CGFloat = 1.0
    private var isCrystalCurrentlyVisible: Bool = false
    private var nativeGlassHost: NSView?
    private var crystalBackdropLayer: CALayer?
    private let glassClipLayer = CALayer()
    private let surfaceGradient = CAGradientLayer()
    private let topMeniscusLayer = CAGradientLayer()
    private let bottomBounceLayer = CAGradientLayer()
    private let noiseLayer = CALayer()
    private let specularRimHost = CALayer()
    private let specularRimGradient = CAGradientLayer()
    private let specularRimMask = CAShapeLayer()
    private let outerBorderLayer = CALayer()
    private let shadowAuraLayer = CALayer()
    private let nativeRimView = NSView()
    private let nativeTintWashLayer = CALayer()
    private let nativeTopGlint = CAGradientLayer()
    private let nativeRimHost = CALayer()
    private let nativeRimGradient = CAGradientLayer()
    private let nativeRimMask = CAShapeLayer()
    private let nativeBorderLayer = CALayer()
    let contentContainer = NSView()

    private static let microNoiseImage: CGImage? = {
        let size = 96
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let raw = ctx.data else { return nil }
        let pixels = raw.bindMemory(to: UInt8.self, capacity: size * size * 4)
        var seed: UInt64 = 0x9E3779B97F4A7C15
        for i in 0..<(size * size) {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            let v = UInt8((seed >> 56) & 0xFF)
            let base = i * 4
            pixels[base] = v
            pixels[base + 1] = v
            pixels[base + 2] = v
            pixels[base + 3] = 255
        }
        return ctx.makeImage()
    }()

    init(frame frameRect: NSRect, glassMode: GlassMode = .selfContained) {
        self.glassMode = glassMode
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false

        // Soft secondary ambient aura for extra depth against busy wallpapers
        shadowAuraLayer.cornerCurve = .continuous
        shadowAuraLayer.backgroundColor = NSColor.clear.cgColor
        layer?.addSublayer(shadowAuraLayer)

        glassClipLayer.masksToBounds = true
        glassClipLayer.cornerCurve = .continuous
        layer?.addSublayer(glassClipLayer)

        // Base frosted surface gradient
        surfaceGradient.startPoint = CGPoint(x: 0.5, y: 1.0)
        surfaceGradient.endPoint = CGPoint(x: 0.5, y: 0.0)
        glassClipLayer.addSublayer(surfaceGradient)

        // Top meniscus luminance (smooth soft overhead refraction without harsh mid-band)
        topMeniscusLayer.startPoint = CGPoint(x: 0.5, y: 1.0)
        topMeniscusLayer.endPoint = CGPoint(x: 0.5, y: 0.0)
        glassClipLayer.addSublayer(topMeniscusLayer)

        // Bottom subtle cool caustic bounce
        bottomBounceLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        bottomBounceLayer.endPoint = CGPoint(x: 0.5, y: 0.55)
        glassClipLayer.addSublayer(bottomBounceLayer)

        // Ultra-subtle micro-grain to eliminate gradient banding & enhance frosted glass feel
        if let noise = Self.microNoiseImage {
            noiseLayer.contents = noise
            noiseLayer.contentsGravity = .resizeAspectFill
            noiseLayer.opacity = 0.022
            noiseLayer.compositingFilter = "softLightBlendMode"
            glassClipLayer.addSublayer(noiseLayer)
        }

        // Directional specular inner rim (bright top-left, dim middle, soft rim bottom-right)
        specularRimGradient.startPoint = CGPoint(x: 0.12, y: 1.0)
        specularRimGradient.endPoint = CGPoint(x: 0.88, y: 0.0)
        specularRimMask.fillColor = nil
        specularRimMask.strokeColor = NSColor.white.cgColor
        specularRimMask.lineWidth = 1.6
        specularRimHost.mask = specularRimMask
        specularRimHost.addSublayer(specularRimGradient)
        glassClipLayer.addSublayer(specularRimHost)

        // Crisp hairline outer border
        outerBorderLayer.cornerCurve = .continuous
        outerBorderLayer.borderWidth = 0.65
        outerBorderLayer.backgroundColor = NSColor.clear.cgColor
        glassClipLayer.addSublayer(outerBorderLayer)

        contentContainer.wantsLayer = true
        contentContainer.layer?.masksToBounds = false
        addSubview(contentContainer)

        nativeRimView.wantsLayer = true
        nativeRimView.layer?.masksToBounds = true
        nativeRimView.layer?.cornerCurve = .continuous
        nativeRimView.isHidden = true

        setupCrystalBackdropIfNeeded()

        nativeTintWashLayer.cornerCurve = .continuous
        nativeTintWashLayer.backgroundColor = NSColor.clear.cgColor
        nativeRimView.layer?.addSublayer(nativeTintWashLayer)

        nativeTopGlint.startPoint = CGPoint(x: 0.5, y: 1.0)
        nativeTopGlint.endPoint = CGPoint(x: 0.5, y: 0.0)
        nativeRimView.layer?.addSublayer(nativeTopGlint)

        nativeRimGradient.startPoint = CGPoint(x: 0.12, y: 1.0)
        nativeRimGradient.endPoint = CGPoint(x: 0.88, y: 0.0)
        nativeRimMask.fillColor = nil
        nativeRimMask.strokeColor = NSColor.white.cgColor
        nativeRimMask.lineWidth = 1.6
        nativeRimHost.mask = nativeRimMask
        nativeRimHost.addSublayer(nativeRimGradient)
        nativeRimView.layer?.addSublayer(nativeRimHost)

        nativeBorderLayer.cornerCurve = .continuous
        nativeBorderLayer.borderWidth = 0.65
        nativeBorderLayer.backgroundColor = NSColor.clear.cgColor
        nativeRimView.layer?.addSublayer(nativeBorderLayer)

        addSubview(nativeRimView, positioned: .below, relativeTo: contentContainer)

        setupNativeGlassIfNeeded()
        applyAppearance()
    }

    /// Low-radius `CABackdropLayer` gaussian blur paired with `NSGlassEffectView` `_variant = 15`
    /// to preserve fine wallpaper contours like macOS 27 `ClearLight` desktop widgets.
    private func setupCrystalBackdropIfNeeded() {
        guard crystalBackdropLayer == nil,
              let backdropCls = NSClassFromString("CABackdropLayer") as? CALayer.Type else { return }
        let bd = backdropCls.init()
        bd.frame = nativeRimView.bounds
        bd.cornerRadius = nativeRimView.bounds.height / 2.0
        bd.cornerCurve = .continuous
        bd.masksToBounds = true
        if bd.responds(to: NSSelectorFromString("setScale:")) {
            bd.setValue(0.5, forKey: "scale")
        }
        if bd.responds(to: NSSelectorFromString("setMarginWidth:")) {
            bd.setValue(0.5, forKey: "marginWidth")
        }
        if let filterCls = NSClassFromString("CAFilter") as? NSObject.Type {
            let makeSel = NSSelectorFromString("filterWithType:")
            var filters: [Any] = []
            if filterCls.responds(to: makeSel),
               let blurObj = filterCls.perform(makeSel, with: "gaussianBlur")?.takeUnretainedValue() as? NSObject {
                blurObj.setValue("glassBlur", forKey: "name")
                blurObj.setValue(blurRadius, forKey: "inputRadius")
                blurObj.setValue(true, forKey: "inputNormalizeEdges")
                filters.append(blurObj)
            }
            if filterCls.responds(to: makeSel),
               let satObj = filterCls.perform(makeSel, with: "colorSaturate")?.takeUnretainedValue() as? NSObject {
                satObj.setValue("glassSat", forKey: "name")
                satObj.setValue(saturation, forKey: "inputAmount")
                filters.append(satObj)
            }
            if !filters.isEmpty {
                bd.filters = filters
                bd.isHidden = true
                nativeRimView.layer?.insertSublayer(bd, at: 0)
                crystalBackdropLayer = bd
            }
        }
    }

    func applyCrystalTuning(blurRadius: Double, saturation: Double, darkWashAlpha: Double, lightWashAlpha: Double, rimIntensity: Double) {
        self.blurRadius = CGFloat(max(0.0, min(12.0, blurRadius)))
        self.saturation = CGFloat(max(0.0, min(2.0, saturation)))
        self.darkWashAlpha = CGFloat(max(0.0, min(0.80, darkWashAlpha)))
        self.lightWashAlpha = CGFloat(max(0.0, min(0.80, lightWashAlpha)))
        self.rimIntensity = CGFloat(max(0.0, min(2.0, rimIntensity)))

        if usesSharpBackdrop, let bd = crystalBackdropLayer {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let targetBlur = isCrystalCurrentlyVisible ? self.blurRadius : 0.0
            let targetSat = isCrystalCurrentlyVisible ? self.saturation : 1.0
            bd.setValue(targetBlur, forKeyPath: "filters.glassBlur.inputRadius")
            bd.setValue(targetSat, forKeyPath: "filters.glassSat.inputAmount")
            if isCrystalCurrentlyVisible {
                bd.removeAnimation(forKey: "crystalBlurKeepalive")
                let keepalive = CABasicAnimation(keyPath: "filters.glassBlur.inputRadius")
                keepalive.fromValue = self.blurRadius
                keepalive.toValue = self.blurRadius + 0.02
                keepalive.duration = 0.65
                keepalive.autoreverses = true
                keepalive.repeatCount = .infinity
                bd.add(keepalive, forKey: "crystalBlurKeepalive")
            }
            CATransaction.commit()
        }
        applyAppearance()
    }

    var usesSharpBackdrop: Bool {
        glassMode == .crystalGlass && crystalBackdropLayer != nil
    }

    /// Animates the crystal glass material (blur radius, saturation, grey wash, and specular rim)
    /// while keeping ancestor layer/window opacity at 1.0 so `CABackdropLayer` never snaps off early.
    /// During exit, the bright specular rim and blur dissolve *ahead* of the smoky grey wash so the
    /// final frames never flash as a hollow transparent outline.
    func animateCrystalMaterial(toVisible: Bool, duration: TimeInterval, timing: CAMediaTimingFunction, fromMidflight: Bool) {
        guard usesSharpBackdrop else { return }
        isCrystalCurrentlyVisible = toVisible
        let targetOpacity: Float = toVisible ? 1.0 : 0.0
        let targetBlur: CGFloat = toVisible ? blurRadius : 0.0
        let targetSat: CGFloat = toVisible ? saturation : 1.0

        let washDuration: TimeInterval = toVisible ? duration * 0.88 : duration
        let rimDuration: TimeInterval = toVisible ? duration : max(0.08, duration * 0.45)
        let blurDuration: TimeInterval = toVisible ? duration * 0.88 : max(0.10, duration * 0.88)

        let washTiming = toVisible ? CAMediaTimingFunction(name: .easeOut) : timing
        let rimTiming = toVisible ? CAMediaTimingFunction(name: .easeIn) : CAMediaTimingFunction(name: .easeOut)
        let blurTiming = CAMediaTimingFunction(name: .easeOut)

        let specs: [(CALayer, TimeInterval, CAMediaTimingFunction)] = [
            (nativeTintWashLayer, washDuration, washTiming),
            (nativeRimHost, rimDuration, rimTiming),
            (nativeBorderLayer, rimDuration, rimTiming)
        ]

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        for (l, d, tf) in specs {
            let startOpacity = fromMidflight
                ? (l.presentation()?.opacity ?? l.opacity)
                : (toVisible ? 0.0 : 1.0)
            l.removeAnimation(forKey: "crystalOpacity")
            let anim = CABasicAnimation(keyPath: "opacity")
            anim.fromValue = startOpacity
            anim.toValue = targetOpacity
            anim.duration = d
            anim.timingFunction = tf
            l.opacity = targetOpacity
            l.add(anim, forKey: "crystalOpacity")
        }

        if let bd = crystalBackdropLayer {
            bd.removeAnimation(forKey: "crystalBlur")
            bd.removeAnimation(forKey: "crystalBlurKeepalive")
            bd.removeAnimation(forKey: "crystalSat")

            let startBlur: CGFloat = fromMidflight
                ? ((bd.presentation()?.value(forKeyPath: "filters.glassBlur.inputRadius") as? NSNumber).map { CGFloat($0.doubleValue) } ?? (toVisible ? 0.0 : blurRadius))
                : (toVisible ? 0.0 : blurRadius)
            let startSat: CGFloat = fromMidflight
                ? ((bd.presentation()?.value(forKeyPath: "filters.glassSat.inputAmount") as? NSNumber).map { CGFloat($0.doubleValue) } ?? (toVisible ? 1.0 : saturation))
                : (toVisible ? 1.0 : saturation)

            let blurAnim = CABasicAnimation(keyPath: "filters.glassBlur.inputRadius")
            blurAnim.fromValue = startBlur
            blurAnim.toValue = targetBlur
            blurAnim.duration = blurDuration
            blurAnim.timingFunction = blurTiming
            bd.setValue(targetBlur, forKeyPath: "filters.glassBlur.inputRadius")
            bd.add(blurAnim, forKey: "crystalBlur")

            // Work around macOS 27.3.1 / Adreno 830 WindowServer dropping CABackdropLayer's gaussianBlur
            // once the window stops committing frames after Stylus3DView settles. An imperceptible
            // 0.02px oscillation runs entirely inside RenderServer while visible and is removed on hide.
            if toVisible {
                let keepalive = CABasicAnimation(keyPath: "filters.glassBlur.inputRadius")
                keepalive.fromValue = blurRadius
                keepalive.toValue = blurRadius + 0.02
                keepalive.duration = 0.65
                keepalive.autoreverses = true
                keepalive.repeatCount = .infinity
                keepalive.beginTime = CACurrentMediaTime() + blurDuration
                bd.add(keepalive, forKey: "crystalBlurKeepalive")
            }

            let satAnim = CABasicAnimation(keyPath: "filters.glassSat.inputAmount")
            satAnim.fromValue = startSat
            satAnim.toValue = targetSat
            satAnim.duration = blurDuration
            satAnim.timingFunction = blurTiming
            bd.setValue(targetSat, forKeyPath: "filters.glassSat.inputAmount")
            bd.add(satAnim, forKey: "crystalSat")
        }

        CATransaction.commit()
    }

    func setCrystalMaterialVisible(_ visible: Bool) {
        guard usesSharpBackdrop else { return }
        isCrystalCurrentlyVisible = visible
        let targetOpacity: Float = visible ? 1.0 : 0.0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for l in [nativeTintWashLayer, nativeRimHost, nativeBorderLayer] {
            l.removeAnimation(forKey: "crystalOpacity")
            l.opacity = targetOpacity
        }
        if let bd = crystalBackdropLayer {
            bd.removeAnimation(forKey: "crystalBlur")
            bd.removeAnimation(forKey: "crystalBlurKeepalive")
            bd.removeAnimation(forKey: "crystalSat")
            bd.setValue(visible ? blurRadius : 0.0, forKeyPath: "filters.glassBlur.inputRadius")
            bd.setValue(visible ? saturation : 1.0, forKeyPath: "filters.glassSat.inputAmount")
        }
        CATransaction.commit()
    }

    private func setupNativeGlassIfNeeded() {
        guard (glassMode == .nativeGlass || glassMode == .crystalGlass), nativeGlassHost == nil else { return }
        if #available(macOS 26.0, *),
           let glassCls = NSClassFromString("NSGlassEffectView") as? NSView.Type {
            let glass = glassCls.init(frame: bounds)
            if glass.responds(to: NSSelectorFromString("setCornerRadius:")) {
                glass.setValue(Double(bounds.height / 2.0), forKey: "cornerRadius")
            }
            if glass.responds(to: NSSelectorFromString("setStyle:")) {
                // NSGlassEffectView.Style.clear == 1 on macOS 26+/27
                glass.setValue(1, forKey: "style")
            }
            let placeholder = NSView(frame: glass.bounds)
            placeholder.wantsLayer = true
            if glass.responds(to: NSSelectorFromString("setContentView:")) {
                glass.setValue(placeholder, forKey: "contentView")
            }
            glass.autoresizingMask = [.width, .height]
            addSubview(glass, positioned: .below, relativeTo: nativeRimView)
            nativeGlassHost = glass
        }
    }

    func setGlassMode(_ mode: GlassMode) {
        guard mode != glassMode else { return }
        if glassMode == .crystalGlass && mode != .crystalGlass {
            crystalBackdropLayer?.removeAnimation(forKey: "crystalBlurKeepalive")
            crystalBackdropLayer?.removeAnimation(forKey: "crystalBlur")
            crystalBackdropLayer?.removeAnimation(forKey: "crystalSat")
        }
        glassMode = mode
        if mode == .nativeGlass || mode == .crystalGlass {
            setupNativeGlassIfNeeded()
        } else {
            nativeGlassHost?.removeFromSuperview()
            nativeGlassHost = nil
        }
        updateGeometry(for: bounds)
        applyAppearance()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    override func layout() {
        super.layout()
        updateGeometry(for: bounds)
    }

    func updateGeometry(for rect: NSRect) {
        let radius = rect.height / 2.0
        contentContainer.frame = rect
        if let glass = nativeGlassHost {
            glass.frame = rect
            if glass.responds(to: NSSelectorFromString("setCornerRadius:")) {
                glass.setValue(Double(radius), forKey: "cornerRadius")
            }
            if glass.responds(to: NSSelectorFromString("contentView")),
               let contentView = glass.value(forKey: "contentView") as? NSView {
                contentView.frame = glass.bounds
            }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        shadowAuraLayer.frame = rect
        shadowAuraLayer.cornerRadius = radius

        glassClipLayer.frame = rect
        glassClipLayer.cornerRadius = radius

        surfaceGradient.frame = rect
        topMeniscusLayer.frame = rect
        bottomBounceLayer.frame = rect
        noiseLayer.frame = rect

        specularRimHost.frame = rect
        specularRimGradient.frame = rect
        let insetRect = rect.insetBy(dx: 0.9, dy: 0.9)
        let innerR = max(0, radius - 0.9)
        specularRimMask.path = CGPath(roundedRect: insetRect, cornerWidth: innerR, cornerHeight: innerR, transform: nil)

        outerBorderLayer.frame = rect
        outerBorderLayer.cornerRadius = radius

        let shadowPath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        layer?.shadowPath = shadowPath
        shadowAuraLayer.shadowPath = shadowPath

        nativeRimView.frame = rect
        nativeRimView.layer?.cornerRadius = radius
        crystalBackdropLayer?.frame = rect
        crystalBackdropLayer?.cornerRadius = radius
        nativeTintWashLayer.frame = rect
        nativeTintWashLayer.cornerRadius = radius
        nativeTopGlint.frame = rect
        nativeRimHost.frame = rect
        nativeRimGradient.frame = rect
        let nativeInsetRect = rect.insetBy(dx: 0.35, dy: 0.35)
        let nativeInnerR = max(0, radius - 0.35)
        nativeRimMask.path = CGPath(roundedRect: nativeInsetRect, cornerWidth: nativeInnerR, cornerHeight: nativeInnerR, transform: nil)
        nativeBorderLayer.frame = rect
        nativeBorderLayer.cornerRadius = radius

        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    func applyAppearance() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let useNative = (glassMode == .nativeGlass || glassMode == .crystalGlass) && nativeGlassHost != nil

        glassClipLayer.isHidden = useNative
        shadowAuraLayer.isHidden = useNative
        nativeGlassHost?.isHidden = !useNative

        if useNative {
            let useCrystalTuning = (glassMode == .crystalGlass)
            let hasSharpBackdrop = useCrystalTuning && (crystalBackdropLayer != nil)
            nativeGlassHost?.isHidden = hasSharpBackdrop
            nativeRimView.isHidden = !useCrystalTuning
            crystalBackdropLayer?.isHidden = !hasSharpBackdrop
            nativeTopGlint.isHidden = true
            nativeRimHost.isHidden = !useCrystalTuning
            nativeBorderLayer.isHidden = !useCrystalTuning

            if !hasSharpBackdrop, let glass = nativeGlassHost {
                if glass.responds(to: NSSelectorFromString("setStyle:")) {
                    glass.setValue(1, forKey: "style")
                }
                if glass.responds(to: NSSelectorFromString("setTintColor:")) {
                    glass.setValue(nil, forKey: "tintColor")
                }
                glass.appearance = isDarkAppearance ? NSAppearance(named: .darkAqua) : NSAppearance(named: .aqua)
                let setVariantSel = NSSelectorFromString("set_variant:")
                if useCrystalTuning && glass.responds(to: setVariantSel) {
                    // Fallback to macOS 27 desktop-widget smoky glass (_variant = 12) when CABackdropLayer is unavailable
                    glass.setValue(12, forKey: "_variant")
                }
            }

            if useCrystalTuning {
                // Subtle neutral grey base matching macOS 27 ClearLight desktop widgets so sharp background contours never wash out white text
                let rimScale = rimIntensity
                let clampAlpha: (CGFloat) -> CGFloat = { min(1.0, max(0.0, $0)) }
                if isDarkAppearance {
                    let washAlpha: CGFloat = hasSharpBackdrop ? darkWashAlpha : min(0.45, darkWashAlpha * 0.33)
                    nativeTintWashLayer.backgroundColor = NSColor(white: 0.08, alpha: washAlpha).cgColor
                    nativeRimGradient.colors = [
                        NSColor.white.withAlphaComponent(clampAlpha(0.76 * rimScale)).cgColor,
                        NSColor.white.withAlphaComponent(clampAlpha(0.24 * rimScale)).cgColor,
                        NSColor.white.withAlphaComponent(clampAlpha(0.16 * rimScale)).cgColor,
                        NSColor.white.withAlphaComponent(clampAlpha(0.50 * rimScale)).cgColor
                    ]
                    nativeRimGradient.locations = [0.0, 0.30, 0.68, 1.0]
                    nativeBorderLayer.borderColor = NSColor.white.withAlphaComponent(clampAlpha(0.20 * rimScale)).cgColor
                } else {
                    let washAlpha: CGFloat = hasSharpBackdrop ? lightWashAlpha : min(0.45, lightWashAlpha * 0.27)
                    nativeTintWashLayer.backgroundColor = NSColor(white: 0.96, alpha: washAlpha).cgColor
                    nativeRimGradient.colors = [
                        NSColor.white.withAlphaComponent(clampAlpha(0.88 * rimScale)).cgColor,
                        NSColor.white.withAlphaComponent(clampAlpha(0.34 * rimScale)).cgColor,
                        NSColor.white.withAlphaComponent(clampAlpha(0.24 * rimScale)).cgColor,
                        NSColor.white.withAlphaComponent(clampAlpha(0.62 * rimScale)).cgColor
                    ]
                    nativeRimGradient.locations = [0.0, 0.30, 0.68, 1.0]
                    nativeBorderLayer.borderColor = NSColor.white.withAlphaComponent(clampAlpha(0.28 * rimScale)).cgColor
                }
                nativeBorderLayer.borderWidth = 0.5
                nativeRimMask.lineWidth = 1.8
            }

            layer?.shadowOpacity = 0.0
            CATransaction.commit()
            return
        }

        crystalBackdropLayer?.isHidden = true
        nativeRimView.isHidden = true

        if isDarkAppearance {
            surfaceGradient.colors = [
                NSColor(red: 0.19, green: 0.19, blue: 0.22, alpha: 0.91).cgColor,
                NSColor(red: 0.12, green: 0.12, blue: 0.145, alpha: 0.93).cgColor,
                NSColor(red: 0.10, green: 0.10, blue: 0.125, alpha: 0.95).cgColor
            ]
            surfaceGradient.locations = [0.0, 0.52, 1.0]

            topMeniscusLayer.colors = [
                NSColor.white.withAlphaComponent(0.11).cgColor,
                NSColor.white.withAlphaComponent(0.03).cgColor,
                NSColor.clear.cgColor
            ]
            topMeniscusLayer.locations = [0.0, 0.35, 1.0]
            bottomBounceLayer.colors = [
                NSColor(red: 0.68, green: 0.75, blue: 0.92, alpha: 0.06).cgColor,
                NSColor.clear.cgColor
            ]
            specularRimGradient.colors = [
                NSColor.white.withAlphaComponent(0.34).cgColor,
                NSColor.white.withAlphaComponent(0.10).cgColor,
                NSColor.white.withAlphaComponent(0.05).cgColor,
                NSColor.white.withAlphaComponent(0.20).cgColor
            ]
            specularRimGradient.locations = [0.0, 0.32, 0.68, 1.0]
            outerBorderLayer.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
            noiseLayer.opacity = 0.012

            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = 0.52
            layer?.shadowRadius = 22
            layer?.shadowOffset = CGSize(width: 0, height: -9)

            shadowAuraLayer.shadowColor = NSColor.black.cgColor
            shadowAuraLayer.shadowOpacity = 0.34
            shadowAuraLayer.shadowRadius = 6
            shadowAuraLayer.shadowOffset = CGSize(width: 0, height: -2)
        } else {
            surfaceGradient.colors = [
                NSColor(red: 1.00, green: 1.00, blue: 1.00, alpha: 0.94).cgColor,
                NSColor(red: 0.975, green: 0.980, blue: 0.992, alpha: 0.92).cgColor,
                NSColor(red: 0.950, green: 0.956, blue: 0.976, alpha: 0.94).cgColor
            ]
            surfaceGradient.locations = [0.0, 0.55, 1.0]

            topMeniscusLayer.colors = [
                NSColor.white.withAlphaComponent(0.42).cgColor,
                NSColor.white.withAlphaComponent(0.12).cgColor,
                NSColor.clear.cgColor
            ]
            topMeniscusLayer.locations = [0.0, 0.42, 1.0]
            bottomBounceLayer.colors = [
                NSColor(red: 0.82, green: 0.86, blue: 0.96, alpha: 0.10).cgColor,
                NSColor.clear.cgColor
            ]
            specularRimGradient.colors = [
                NSColor.white.withAlphaComponent(0.96).cgColor,
                NSColor.white.withAlphaComponent(0.55).cgColor,
                NSColor.white.withAlphaComponent(0.35).cgColor,
                NSColor.white.withAlphaComponent(0.84).cgColor
            ]
            specularRimGradient.locations = [0.0, 0.35, 0.65, 1.0]
            outerBorderLayer.borderColor = NSColor.black.withAlphaComponent(0.08).cgColor
            noiseLayer.opacity = 0.010

            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = 0.14
            layer?.shadowRadius = 22
            layer?.shadowOffset = CGSize(width: 0, height: -8)

            shadowAuraLayer.shadowColor = NSColor.black.cgColor
            shadowAuraLayer.shadowOpacity = 0.08
            shadowAuraLayer.shadowRadius = 5
            shadowAuraLayer.shadowOffset = CGSize(width: 0, height: -2)
        }

        CATransaction.commit()
    }
}
