import AppKit
import QuartzCore

/// iPadOS-faithful horizontal battery gauge with glossy fill growth & subtle charging bolt pulse.
final class HorizontalBatteryView: NSView {
    private let bodyBorderLayer = CALayer()
    private let capLayer = CALayer()
    private let fillClipLayer = CALayer()
    private let fillLayer = CALayer()
    private let fillGlossLayer = CAGradientLayer()
    private let boltLayer = CALayer()

    private var currentPercent: Int = 100
    private var currentCharging: Bool = false
    private var currentFillColor: NSColor = .systemGreen

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupLayers()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func setupLayers() {
        guard let root = layer else { return }

        bodyBorderLayer.cornerRadius = 3.6
        bodyBorderLayer.cornerCurve = .continuous
        bodyBorderLayer.borderWidth = 1.15
        bodyBorderLayer.backgroundColor = NSColor.clear.cgColor
        root.addSublayer(bodyBorderLayer)

        capLayer.cornerRadius = 1.0
        root.addSublayer(capLayer)

        fillClipLayer.cornerRadius = 2.0
        fillClipLayer.cornerCurve = .continuous
        fillClipLayer.masksToBounds = true
        root.addSublayer(fillClipLayer)

        fillLayer.cornerRadius = 1.8
        fillLayer.cornerCurve = .continuous
        fillLayer.masksToBounds = true
        fillClipLayer.addSublayer(fillLayer)

        fillGlossLayer.colors = [
            NSColor.white.withAlphaComponent(0.32).cgColor,
            NSColor.white.withAlphaComponent(0.05).cgColor,
            NSColor.clear.cgColor
        ]
        fillGlossLayer.startPoint = CGPoint(x: 0.5, y: 1.0)
        fillGlossLayer.endPoint = CGPoint(x: 0.5, y: 0.0)
        fillLayer.addSublayer(fillGlossLayer)

        boltLayer.contentsGravity = .resizeAspect
        boltLayer.contentsScale = NSScreen.main?.backingScaleFactor ?? 2.0
        root.addSublayer(boltLayer)

        applyAppearanceColors()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        let bodyW: CGFloat = 24.0
        let bodyH: CGFloat = 12.5
        let y = (bounds.height - bodyH) / 2.0
        bodyBorderLayer.frame = CGRect(x: 0, y: y, width: bodyW, height: bodyH)

        let capH: CGFloat = 4.6
        capLayer.frame = CGRect(x: bodyW + 1.2, y: (bounds.height - capH) / 2.0, width: 1.8, height: capH)

        let inset: CGFloat = 2.0
        fillClipLayer.frame = CGRect(
            x: inset,
            y: y + inset,
            width: bodyW - inset * 2,
            height: bodyH - inset * 2
        )

        let fillW = fillClipLayer.bounds.width * CGFloat(max(0, min(100, currentPercent))) / 100.0
        fillLayer.frame = CGRect(x: 0, y: 0, width: fillW, height: fillClipLayer.bounds.height)
        fillGlossLayer.frame = fillLayer.bounds

        boltLayer.frame = CGRect(x: (bodyW - 9.5) / 2.0, y: y + 0.5, width: 9.5, height: bodyH - 1.0)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearanceColors()
    }

    private func applyAppearanceColors() {
        let strokeColor: CGColor = isDarkAppearance
            ? NSColor.white.withAlphaComponent(0.50).cgColor
            : NSColor.black.withAlphaComponent(0.36).cgColor
        bodyBorderLayer.borderColor = strokeColor
        capLayer.backgroundColor = strokeColor
        fillLayer.backgroundColor = currentFillColor.cgColor

        if currentCharging {
            if let bolt = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil) {
                let color: NSColor = isDarkAppearance ? .white : .black
                let cfg = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .bold)
                    .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
                if let tinted = bolt.withSymbolConfiguration(cfg) {
                    boltLayer.contents = tinted
                }
            }
            boltLayer.shadowColor = (isDarkAppearance ? NSColor.black : NSColor.white).cgColor
            boltLayer.shadowOpacity = isDarkAppearance ? 0.72 : 0.92
            boltLayer.shadowRadius = isDarkAppearance ? 1.4 : 1.1
            boltLayer.shadowOffset = .zero
            boltLayer.isHidden = false
        } else {
            boltLayer.isHidden = true
        }
    }

    func configure(percent: Int?, charging: Bool, color: NSColor, animated: Bool, animationSpeed: Double = 1.0) {
        let speed = max(0.6, min(1.6, animationSpeed))
        let invSpeed = 1.0 / speed
        let clamped = max(0, min(100, percent ?? 0))
        currentPercent = clamped
        currentCharging = charging
        currentFillColor = color
        applyAppearanceColors()

        needsLayout = true
        layoutSubtreeIfNeeded()

        let targetW = fillClipLayer.bounds.width * CGFloat(clamped) / 100.0
        fillLayer.removeAnimation(forKey: "fillGrow")
        fillLayer.removeAnimation(forKey: "fillPos")
        fillGlossLayer.removeAnimation(forKey: "glossGrow")
        fillGlossLayer.removeAnimation(forKey: "glossPos")
        boltLayer.removeAnimation(forKey: "boltPop")

        if animated {
            let startW = max(1.0, fillClipLayer.bounds.width * 0.06)
            let targetRect = CGRect(x: 0, y: 0, width: targetW, height: fillClipLayer.bounds.height)
            let k = CGFloat(220.0 * speed * speed)
            let d = CGFloat(24.0 * speed)

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fillLayer.frame = targetRect
            fillGlossLayer.frame = fillLayer.bounds
            CATransaction.commit()

            let widthSpring = CASpringAnimation(keyPath: "bounds.size.width")
            widthSpring.fromValue = startW
            widthSpring.toValue = targetW
            widthSpring.mass = 0.9
            widthSpring.stiffness = k
            widthSpring.damping = d
            widthSpring.duration = widthSpring.settlingDuration
            widthSpring.beginTime = CACurrentMediaTime() + 0.14 * invSpeed
            widthSpring.fillMode = .backwards
            fillLayer.add(widthSpring, forKey: "fillGrow")

            let posSpring = CASpringAnimation(keyPath: "position.x")
            posSpring.fromValue = startW / 2.0
            posSpring.toValue = targetW / 2.0
            posSpring.mass = 0.9
            posSpring.stiffness = k
            posSpring.damping = d
            posSpring.duration = posSpring.settlingDuration
            posSpring.beginTime = CACurrentMediaTime() + 0.14 * invSpeed
            posSpring.fillMode = .backwards
            fillLayer.add(posSpring, forKey: "fillPos")

            let glossWidth = CASpringAnimation(keyPath: "bounds.size.width")
            glossWidth.fromValue = startW
            glossWidth.toValue = targetW
            glossWidth.mass = 0.9
            glossWidth.stiffness = k
            glossWidth.damping = d
            glossWidth.duration = glossWidth.settlingDuration
            glossWidth.beginTime = CACurrentMediaTime() + 0.14 * invSpeed
            glossWidth.fillMode = .backwards
            fillGlossLayer.add(glossWidth, forKey: "glossGrow")

            let glossPos = CASpringAnimation(keyPath: "position.x")
            glossPos.fromValue = startW / 2.0
            glossPos.toValue = targetW / 2.0
            glossPos.mass = 0.9
            glossPos.stiffness = k
            glossPos.damping = d
            glossPos.duration = glossPos.settlingDuration
            glossPos.beginTime = CACurrentMediaTime() + 0.14 * invSpeed
            glossPos.fillMode = .backwards
            fillGlossLayer.add(glossPos, forKey: "glossPos")

            if charging {
                let pop = CAKeyframeAnimation(keyPath: "transform.scale")
                pop.values = [0.45, 1.18, 0.96, 1.0]
                pop.keyTimes = [0.0, 0.45, 0.78, 1.0]
                pop.duration = 0.42 * invSpeed
                pop.beginTime = CACurrentMediaTime() + 0.22 * invSpeed
                pop.fillMode = .backwards
                pop.timingFunction = CAMediaTimingFunction(name: .easeOut)
                boltLayer.add(pop, forKey: "boltPop")
            }
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            fillLayer.frame = CGRect(x: 0, y: 0, width: targetW, height: fillClipLayer.bounds.height)
            fillGlossLayer.frame = fillLayer.bounds
            CATransaction.commit()
        }
    }
}
