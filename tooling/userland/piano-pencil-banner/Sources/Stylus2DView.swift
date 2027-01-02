import AppKit
import QuartzCore

/// Mode 1: High-definition official OPPO Pencil 2 Pro PNG + enhanced perspective roll + dual-layer specular sheen.
final class Stylus2DView: NSView, StylusHeroProtocol {
    var view: NSView { self }

    private let pencilContainerLayer = CALayer()
    private let pencilImageLayer = CALayer()
    private let sheenHostLayer = CALayer()
    private let broadSheen = CAGradientLayer()
    private let crispGlint = CAGradientLayer()
    private let sheenMaskLayer = CALayer()

    private var stylusNSImage: NSImage?
    private var aspectRatio: CGFloat = 1066.0 / 88.0
    private var motionSpeed: Double = 1.0
    private var loadedImageKey: String = "__unset__"

    func configureMotion(speed: Double, enableSpin: Bool, spinTurns: Double) {
        self.motionSpeed = max(0.6, min(1.6, speed))
    }

    func applyStylusCustomization(_ settings: BannerSettings) {
        let resolvedPath = Self.resolveExpandedPath(settings.custom2DImagePath)
        let key = "\(settings.stylusModel.rawValue)|\(resolvedPath)"
        guard key != loadedImageKey else { return }
        loadStylusImage(model: settings.stylusModel, customPath: resolvedPath)
        pencilImageLayer.contents = stylusNSImage
        sheenMaskLayer.contents = stylusNSImage
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    static func resolveExpandedPath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return (trimmed as NSString).expandingTildeInPath
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        loadStylusImage(model: .xiaomiFocusPenWhite, customPath: "")
        setupLayers()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func loadStylusImage(model: StylusModelPreset, customPath: String) {
        loadedImageKey = "\(model.rawValue)|\(customPath)"

        // 1. Try user-specified custom 2D image first
        if !customPath.isEmpty {
            let url = URL(fileURLWithPath: customPath)
            if FileManager.default.fileExists(atPath: url.path),
               let nsImg = NSImage(contentsOf: url),
               let cgImg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                stylusNSImage = nsImg
                aspectRatio = CGFloat(cgImg.width) / max(1.0, CGFloat(cgImg.height))
                return
            } else {
                fputs("[PencilBanner] 自定义 2D 图片无法加载，已回退内置素材: \(customPath)\n", stderr)
            }
        }

        // 2. Try built-in PNG matching selected stylusModel
        if let url = findBundledPNG(subpath: model.pngResourceSubpath),
           let nsImg = NSImage(contentsOf: url),
           let cgImg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            stylusNSImage = nsImg
            aspectRatio = CGFloat(cgImg.width) / max(1.0, CGFloat(cgImg.height))
            return
        }

        // 3. Fallback to bundled Xiaomi Focus Pen PNG if present
        if let url = findBundledPNG(subpath: StylusModelPreset.xiaomiFocusPenWhite.pngResourceSubpath),
           let nsImg = NSImage(contentsOf: url),
           let cgImg = nsImg.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            stylusNSImage = nsImg
            aspectRatio = CGFloat(cgImg.width) / max(1.0, CGFloat(cgImg.height))
        }
    }

    private func findBundledPNG(subpath: String) -> URL? {
        let components = subpath.split(separator: "/").map(String.init)
        if components.count == 1,
           let url = Bundle.main.url(forResource: components[0], withExtension: "png") {
            return url
        }
        if components.count >= 2 {
            let name = components.last!
            let dir = components.dropLast().joined(separator: "/")
            if let url = Bundle.main.url(forResource: name, withExtension: "png", subdirectory: dir) {
                return url
            }
        }
        let fallback = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/\(subpath).png")
        return FileManager.default.fileExists(atPath: fallback.path) ? fallback : nil
    }

    private func setupLayers() {
        guard let root = layer else { return }

        pencilContainerLayer.masksToBounds = false
        var perspective = CATransform3DIdentity
        perspective.m34 = -1.0 / 460.0
        pencilContainerLayer.sublayerTransform = perspective
        root.addSublayer(pencilContainerLayer)

        pencilImageLayer.contents = stylusNSImage
        pencilImageLayer.contentsGravity = .resizeAspect
        pencilImageLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        pencilImageLayer.masksToBounds = false
        pencilContainerLayer.addSublayer(pencilImageLayer)

        // Dual specular sheen masked strictly to the stylus alpha silhouette
        sheenHostLayer.masksToBounds = true
        sheenMaskLayer.contents = stylusNSImage
        sheenMaskLayer.contentsGravity = .resizeAspect
        sheenMaskLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        sheenHostLayer.mask = sheenMaskLayer

        broadSheen.colors = [
            NSColor.white.withAlphaComponent(0.0).cgColor,
            NSColor.white.withAlphaComponent(0.10).cgColor,
            NSColor.white.withAlphaComponent(0.32).cgColor,
            NSColor.white.withAlphaComponent(0.10).cgColor,
            NSColor.white.withAlphaComponent(0.0).cgColor
        ]
        broadSheen.locations = [0.0, 0.30, 0.50, 0.70, 1.0]
        broadSheen.startPoint = CGPoint(x: 0.0, y: 0.18)
        broadSheen.endPoint = CGPoint(x: 1.0, y: 0.82)
        broadSheen.opacity = 0
        sheenHostLayer.addSublayer(broadSheen)

        crispGlint.colors = [
            NSColor.white.withAlphaComponent(0.0).cgColor,
            NSColor.white.withAlphaComponent(0.22).cgColor,
            NSColor.white.withAlphaComponent(0.76).cgColor,
            NSColor.white.withAlphaComponent(0.22).cgColor,
            NSColor.white.withAlphaComponent(0.0).cgColor
        ]
        crispGlint.locations = [0.0, 0.38, 0.50, 0.62, 1.0]
        crispGlint.startPoint = CGPoint(x: 0.0, y: 0.08)
        crispGlint.endPoint = CGPoint(x: 1.0, y: 0.92)
        crispGlint.opacity = 0
        sheenHostLayer.addSublayer(crispGlint)

        pencilImageLayer.addSublayer(sheenHostLayer)
        updateAppearanceShadow()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        pencilContainerLayer.frame = bounds
        let maxW = bounds.width - 6
        let maxH = bounds.height - 6
        let fitW = min(maxW, maxH * aspectRatio)
        let fitH = fitW / aspectRatio
        let imgFrame = CGRect(
            x: (bounds.width - fitW) / 2.0,
            y: (bounds.height - fitH) / 2.0,
            width: fitW,
            height: fitH
        )
        pencilImageLayer.frame = imgFrame
        sheenHostLayer.frame = CGRect(origin: .zero, size: imgFrame.size)
        sheenMaskLayer.frame = sheenHostLayer.bounds

        broadSheen.frame = CGRect(x: -imgFrame.width * 0.55, y: -8, width: imgFrame.width * 0.55, height: imgFrame.height + 16)
        crispGlint.frame = CGRect(x: -imgFrame.width * 0.24, y: -8, width: imgFrame.width * 0.24, height: imgFrame.height + 16)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearanceShadow()
    }

    func updateAppearanceShadow() {
        if isDarkAppearance {
            pencilImageLayer.shadowColor = NSColor(red: 0.92, green: 0.95, blue: 1.0, alpha: 1.0).cgColor
            pencilImageLayer.shadowOpacity = 0.34
            pencilImageLayer.shadowRadius = 7.0
            pencilImageLayer.shadowOffset = CGSize(width: 0, height: 0)
        } else {
            pencilImageLayer.shadowColor = NSColor.black.cgColor
            pencilImageLayer.shadowOpacity = 0.24
            pencilImageLayer.shadowRadius = 3.5
            pencilImageLayer.shadowOffset = CGSize(width: 0, height: -2.0)
        }
    }

    func playAttachAnimation(reduceMotion: Bool) {
        updateAppearanceShadow()
        pencilImageLayer.removeAllAnimations()
        broadSheen.removeAllAnimations()
        crispGlint.removeAllAnimations()

        if reduceMotion {
            pencilImageLayer.transform = CATransform3DIdentity
            pencilImageLayer.opacity = 1.0
            broadSheen.opacity = 0.0
            crispGlint.opacity = 0.0
            return
        }

        // Apple-style damped glide + subtle dual-axis perspective roll settling flat
        var startT = CATransform3DIdentity
        startT = CATransform3DTranslate(startT, -15, 1.5, -18)
        startT = CATransform3DRotate(startT, 1.15, 1, 0, 0)
        startT = CATransform3DRotate(startT, -0.09, 0, 1, 0)
        startT = CATransform3DScale(startT, 0.91, 0.91, 1.0)

        let invSpeed = 1.0 / motionSpeed
        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = NSValue(caTransform3D: startT)
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.mass = 1.0
        spring.stiffness = CGFloat(225.0 * motionSpeed * motionSpeed)
        spring.damping = CGFloat(21.5 * motionSpeed)
        spring.initialVelocity = CGFloat(1.6 * motionSpeed)
        spring.duration = spring.settlingDuration
        spring.beginTime = CACurrentMediaTime() + 0.04 * invSpeed
        spring.fillMode = .backwards
        pencilImageLayer.transform = CATransform3DIdentity
        pencilImageLayer.add(spring, forKey: "attachRoll2D")

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.0
        fade.toValue = 1.0
        fade.duration = 0.16 * invSpeed
        fade.beginTime = CACurrentMediaTime() + 0.04 * invSpeed
        fade.fillMode = .backwards
        pencilImageLayer.opacity = 1.0
        pencilImageLayer.add(fade, forKey: "attachFade2D")

        // Sweep broad studio reflection + crisp specular glint tail -> tip
        let w = pencilImageLayer.bounds.width
        runSheen(layer: broadSheen, width: max(84, w * 0.52), duration: 0.82 * invSpeed, delay: 0.14 * invSpeed, peak: 0.90)
        runSheen(layer: crispGlint, width: max(38, w * 0.22), duration: 0.68 * invSpeed, delay: 0.20 * invSpeed, peak: 0.95)
    }

    private func runSheen(layer: CAGradientLayer, width: CGFloat, duration: CFTimeInterval, delay: CFTimeInterval, peak: Float) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.frame = CGRect(x: -width, y: -8, width: width, height: pencilImageLayer.bounds.height + 16)
        layer.opacity = 0
        CATransaction.commit()

        let w = pencilImageLayer.bounds.width
        let move = CABasicAnimation(keyPath: "position.x")
        move.fromValue = -width * 0.65
        move.toValue = w + width * 0.65
        move.duration = duration
        move.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.08, 0.22, 1.0)

        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0.0, peak, peak * 0.82, 0.0]
        fade.keyTimes = [0.0, 0.20, 0.78, 1.0]
        fade.duration = duration

        let group = CAAnimationGroup()
        group.animations = [move, fade]
        group.duration = duration
        group.beginTime = CACurrentMediaTime() + delay
        group.fillMode = .both
        group.isRemovedOnCompletion = true
        layer.add(group, forKey: "sheenSweep")
    }

    func playMislocatedTilt(reduceMotion: Bool) {
        guard !reduceMotion else { return }
        let wobble = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        wobble.values = [0, -0.025, 0.022, -0.014, 0.008, 0]
        wobble.keyTimes = [0, 0.18, 0.38, 0.58, 0.78, 1.0]
        wobble.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 5)
        wobble.duration = 0.44
        wobble.beginTime = CACurrentMediaTime() + 0.16
        pencilImageLayer.add(wobble, forKey: "mislocatedTilt")
    }

    func playDismissAnimation(reduceMotion: Bool) {
        guard !reduceMotion else { return }
        let sink = CABasicAnimation(keyPath: "transform")
        var target = CATransform3DIdentity
        target = CATransform3DTranslate(target, 0, 3, -10)
        target = CATransform3DScale(target, 0.96, 0.96, 1.0)
        sink.fromValue = NSValue(caTransform3D: pencilImageLayer.presentation()?.transform ?? pencilImageLayer.transform)
        sink.toValue = NSValue(caTransform3D: target)
        sink.duration = 0.16 / motionSpeed
        sink.timingFunction = CAMediaTimingFunction(name: .easeIn)
        pencilImageLayer.add(sink, forKey: "dismiss2D")
    }

    func setPreviewSpinAngleDegrees(_ degrees: CGFloat) {
        let rad = degrees * .pi / 180.0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var t = CATransform3DIdentity
        t = CATransform3DRotate(t, rad, 1, 0, 0)
        pencilImageLayer.transform = t
        CATransaction.commit()
        // Show partial glint in rotated preview for visual verification
        broadSheen.opacity = degrees == 0 ? 0 : 0.48
        broadSheen.position.x = pencilImageLayer.bounds.width * 0.52
        crispGlint.opacity = degrees == 0 ? 0 : 0.58
        crispGlint.position.x = pencilImageLayer.bounds.width * 0.50
    }
}
