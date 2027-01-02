import AppKit
import QuartzCore

/// Orchestrates the floating non-activating Liquid Glass pill banner with:
/// - Interruptible spring state machine (captures presentation layers on rapid re-attach/detach)
/// - Multi-stage staggered choreography (pill unfold -> stylus glide/spin -> row reveal -> battery fill)
/// - Live numeric percent tick-up
/// - Hot-swappable 2D HD & 3D SceneKit stylus heroes
final class BannerController {
    private let capsuleWidth: CGFloat = 282
    private let capsuleHeight: CGFloat = 68
    private let windowWidth: CGFloat = 424
    private let windowHeight: CGFloat = 158
    private let capsuleTopInset: CGFloat = 24.0

    private let panel: NSPanel
    private let capsule: CapsuleGlassView
    private var hero: StylusHeroProtocol
    private(set) var settings: BannerSettings
    private(set) var currentMode: RenderMode
    private(set) var currentGlassMode: GlassMode

    private let infoStack = NSStackView()
    private let warningIcon = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let batteryView = HorizontalBatteryView()

    private var hideWorkItem: DispatchWorkItem?
    private var percentStartWorkItem: DispatchWorkItem?
    private var percentTimer: Timer?
    private var isVisible = false
    private var isHiding = false
    private var animToken: Int = 0
    private var lastDisplayedPercent: Int?

    init(settings: BannerSettings = .load(), modeOverride: RenderMode? = nil, glassOverride: GlassMode? = nil, appearanceOverride: AppearanceMode? = nil) {
        var effective = settings
        if let m = modeOverride { effective.renderMode = m }
        if let g = glassOverride { effective.glassMode = g }
        if let a = appearanceOverride { effective.appearanceMode = a }
        effective = effective.clamped()
        self.settings = effective
        self.currentMode = effective.renderMode
        self.currentGlassMode = effective.glassMode
        let winRect = NSRect(x: 0, y: 0, width: windowWidth, height: windowHeight)

        panel = NSPanel(
            contentRect: winRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.alphaValue = 0.0
        panel.appearance = effective.appearanceMode.nsAppearance

        let host = NSView(frame: winRect)
        host.wantsLayer = true
        host.layer?.masksToBounds = false
        panel.contentView = host

        let capX = (windowWidth - capsuleWidth) / 2.0
        let capY = windowHeight - capsuleHeight - capsuleTopInset
        capsule = CapsuleGlassView(frame: NSRect(x: capX, y: capY, width: capsuleWidth, height: capsuleHeight), glassMode: effective.glassMode)
        capsule.layer?.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        capsule.layer?.position = CGPoint(x: capX + capsuleWidth / 2.0, y: capY + capsuleHeight / 2.0)
        capsule.layer?.opacity = 0.0
        capsule.applyCrystalTuning(
            blurRadius: effective.blurRadius,
            saturation: effective.saturation,
            darkWashAlpha: effective.darkWashAlpha,
            lightWashAlpha: effective.lightWashAlpha,
            rimIntensity: effective.rimIntensity
        )
        host.addSubview(capsule)

        hero = Self.makeHero(for: effective.renderMode, frame: Self.heroFrame(for: effective.renderMode, capsuleWidth: capsuleWidth))
        hero.configureMotion(speed: effective.animationSpeed, enableSpin: effective.enableSpin3D, spinTurns: effective.spinTurns)
        hero.applyStylusCustomization(effective)
        capsule.contentContainer.addSubview(hero.view)

        // Row 2: Centered compact iPadOS status row
        infoStack.wantsLayer = true
        infoStack.layer?.backgroundColor = NSColor.clear.cgColor
        infoStack.layer?.isOpaque = false
        infoStack.orientation = .horizontal
        infoStack.alignment = .centerY
        infoStack.spacing = 6.5
        infoStack.translatesAutoresizingMaskIntoConstraints = false

        if let warn = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.white, .systemOrange]))
            warningIcon.image = warn.withSymbolConfiguration(cfg) ?? warn
        }
        warningIcon.isHidden = true

        nameLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        nameLabel.textColor = .labelColor
        nameLabel.backgroundColor = .clear
        nameLabel.drawsBackground = false
        nameLabel.isBezeled = false
        nameLabel.lineBreakMode = .byTruncatingTail

        statusLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.backgroundColor = .clear
        statusLabel.drawsBackground = false
        statusLabel.isBezeled = false

        batteryView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            batteryView.widthAnchor.constraint(equalToConstant: 27),
            batteryView.heightAnchor.constraint(equalToConstant: 14)
        ])

        infoStack.addArrangedSubview(warningIcon)
        infoStack.addArrangedSubview(nameLabel)
        infoStack.addArrangedSubview(statusLabel)
        infoStack.addArrangedSubview(batteryView)

        capsule.contentContainer.addSubview(infoStack)
        NSLayoutConstraint.activate([
            infoStack.centerXAnchor.constraint(equalTo: capsule.contentContainer.centerXAnchor),
            infoStack.bottomAnchor.constraint(equalTo: capsule.contentContainer.bottomAnchor, constant: -11)
        ])

        // Pre-warm window surface at alpha=0 so showing never creates/destroys a WindowServer surface
        positionWindow()
        panel.orderFrontRegardless()
    }

    private static func heroFrame(for mode: RenderMode, capsuleWidth: CGFloat) -> NSRect {
        switch mode {
        case .mode2D:
            return NSRect(x: 24, y: 36, width: capsuleWidth - 48, height: 24)
        case .mode3D:
            // Center Y = 48.0 pt, exact 1:1 alignment with 2D mode while keeping margin for 3D axial roll
            return NSRect(x: 16, y: 29, width: capsuleWidth - 32, height: 38)
        }
    }

    private static func makeHero(for mode: RenderMode, frame: NSRect) -> StylusHeroProtocol {
        switch mode {
        case .mode2D: return Stylus2DView(frame: frame)
        case .mode3D: return Stylus3DView(frame: frame)
        }
    }

    func applySettings(_ newSettings: BannerSettings) {
        let clamped = newSettings.clamped()
        let prevMode = currentMode
        let prevGlass = currentGlassMode
        settings = clamped

        if clamped.renderMode != prevMode {
            setMode(clamped.renderMode)
        }
        if clamped.glassMode != prevGlass {
            setGlassMode(clamped.glassMode)
        }
        panel.appearance = clamped.appearanceMode.nsAppearance
        capsule.applyCrystalTuning(
            blurRadius: clamped.blurRadius,
            saturation: clamped.saturation,
            darkWashAlpha: clamped.darkWashAlpha,
            lightWashAlpha: clamped.lightWashAlpha,
            rimIntensity: clamped.rimIntensity
        )
        hero.configureMotion(speed: clamped.animationSpeed, enableSpin: clamped.enableSpin3D, spinTurns: clamped.spinTurns)
        hero.applyStylusCustomization(clamped)
        hero.updateAppearanceShadow()
        positionWindow()
        if isVisible && !isHiding, let capLayer = capsule.layer {
            let s = CGFloat(clamped.bannerScale)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            capLayer.transform = CATransform3DMakeScale(s, s, 1.0)
            CATransaction.commit()
        }
    }

    func setMode(_ mode: RenderMode) {
        guard mode != currentMode else { return }
        hero.view.removeFromSuperview()
        currentMode = mode
        settings.renderMode = mode
        let newHero = Self.makeHero(for: mode, frame: Self.heroFrame(for: mode, capsuleWidth: capsuleWidth))
        newHero.configureMotion(speed: settings.animationSpeed, enableSpin: settings.enableSpin3D, spinTurns: settings.spinTurns)
        newHero.applyStylusCustomization(settings)
        capsule.contentContainer.addSubview(newHero.view, positioned: .below, relativeTo: infoStack)
        newHero.updateAppearanceShadow()
        hero = newHero
    }

    func setGlassMode(_ mode: GlassMode) {
        guard mode != currentGlassMode else { return }
        currentGlassMode = mode
        settings.glassMode = mode
        capsule.setGlassMode(mode)
        capsule.applyCrystalTuning(
            blurRadius: settings.blurRadius,
            saturation: settings.saturation,
            darkWashAlpha: settings.darkWashAlpha,
            lightWashAlpha: settings.lightWashAlpha,
            rimIntensity: settings.rimIntensity
        )
    }

    func setAppearanceMode(_ mode: AppearanceMode) {
        settings.appearanceMode = mode
        panel.appearance = mode.nsAppearance
        capsule.applyAppearance()
        hero.updateAppearanceShadow()
    }

    private var restTransform: CATransform3D {
        let s = CGFloat(settings.bannerScale)
        return CATransform3DMakeScale(s, s, 1.0)
    }

    private func positionWindow() {
        let screen = NSScreen.main ?? NSScreen.screens.first!
        let visible = screen.visibleFrame
        let s = CGFloat(settings.bannerScale)
        let scaledHalfW = (capsuleWidth / 2.0) * s
        let capCenterYInWin = windowHeight - capsuleTopInset - capsuleHeight / 2.0
        let capTopYInWin = capCenterYInWin + (capsuleHeight / 2.0) * s

        let x: CGFloat
        switch settings.position {
        case .topCenter:
            x = visible.midX - windowWidth / 2.0
        case .topLeft:
            x = visible.minX + CGFloat(settings.horizontalMargin) + scaledHalfW - windowWidth / 2.0
        case .topRight:
            x = visible.maxX - CGFloat(settings.horizontalMargin) - scaledHalfW - windowWidth / 2.0
        }
        let y = visible.maxY - CGFloat(settings.topOffset) - capTopYInWin
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func stopPercentRoll() {
        percentStartWorkItem?.cancel()
        percentStartWorkItem = nil
        percentTimer?.invalidate()
        percentTimer = nil
    }

    private func startPercentRoll(to target: Int, delay: TimeInterval = 0.09) {
        stopPercentRoll()
        let start = max(0, target - 18)
        let steps = 16
        var tick = 0
        statusLabel.stringValue = "\(start)%"
        let token = animToken
        let invSpeed = 1.0 / max(0.6, min(1.6, settings.animationSpeed))

        let beginRoll = { [weak self] in
            guard let self = self, self.animToken == token, self.isVisible, !self.isHiding else { return }
            self.percentStartWorkItem = nil
            let timer = Timer(timeInterval: 0.024 * invSpeed, repeats: true) { [weak self] t in
                guard let self = self, self.animToken == token else {
                    t.invalidate()
                    return
                }
                tick += 1
                let p = min(1.0, Double(tick) / Double(steps))
                // Smooth cubic ease-out
                let inv = 1.0 - p
                let eased = 1.0 - inv * inv * inv
                let val = Int(round(Double(start) + Double(target - start) * eased))
                self.statusLabel.stringValue = "\(val)%"
                if tick >= steps {
                    self.statusLabel.stringValue = "\(target)%"
                    self.lastDisplayedPercent = target
                    t.invalidate()
                    self.percentTimer = nil
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.percentTimer = timer
        }

        if delay > 0 {
            let work = DispatchWorkItem(block: beginRoll)
            percentStartWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay * invSpeed, execute: work)
        } else {
            beginRoll()
        }
    }

    private func updateContent(for state: PenChargerState, animateBattery: Bool, animateNumbers: Bool) {
        nameLabel.stringValue = state.penName
        capsule.applyAppearance()
        hero.updateAppearanceShadow()

        if state.mislocated {
            stopPercentRoll()
            warningIcon.isHidden = false
            nameLabel.isHidden = true
            statusLabel.isHidden = false
            statusLabel.stringValue = "位置偏移，请重新放正"
            statusLabel.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
            statusLabel.textColor = .systemOrange
            batteryView.isHidden = true
            lastDisplayedPercent = nil
        } else {
            warningIcon.isHidden = true
            nameLabel.isHidden = false
            nameLabel.textColor = .labelColor
            statusLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
            statusLabel.textColor = .secondaryLabelColor
            batteryView.isHidden = false

            let fillColor: NSColor = (state.soc ?? 100) < settings.lowBatteryThreshold ? .systemRed : .systemGreen

            if let soc = state.soc {
                if !settings.showBatteryPercentage {
                    stopPercentRoll()
                    statusLabel.isHidden = true
                    lastDisplayedPercent = soc
                } else {
                    statusLabel.isHidden = false
                    if animateNumbers && settings.enablePercentRoll && soc >= 10 {
                        startPercentRoll(to: soc)
                    } else {
                        stopPercentRoll()
                        statusLabel.stringValue = "\(soc)%"
                        lastDisplayedPercent = soc
                    }
                }
            } else {
                stopPercentRoll()
                statusLabel.isHidden = false
                statusLabel.stringValue = state.charging ? "正在充电" : "已吸附"
                lastDisplayedPercent = nil
            }

            batteryView.configure(
                percent: state.soc,
                charging: state.charging && settings.showChargingBolt,
                color: fillColor,
                animated: animateBattery,
                animationSpeed: settings.animationSpeed
            )
        }
    }

    func show(state: PenChargerState, duration: TimeInterval? = nil) {
        let effectiveDuration = duration ?? (state.mislocated ? settings.mislocatedDuration : settings.displayDuration)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        hideWorkItem?.cancel()
        animToken += 1
        positionWindow()
        let speed = max(0.6, min(1.6, settings.animationSpeed))
        let invSpeed = 1.0 / speed
        let restT = restTransform

        guard let capLayer = capsule.layer,
              let contentLayer = capsule.contentContainer.layer,
              let infoLayer = infoStack.layer else { return }

        // Capture live presentation state for 100% interruptible velocity-continuous re-entry
        let wasVisibleOrHiding = isVisible || isHiding
        let startTransformFromMidflight = isHiding ? (capLayer.presentation()?.transform ?? capLayer.transform) : nil
        let startOpacityFromMidflight = isHiding ? Float(panel.alphaValue) : nil

        let shouldAnimateFull = !isVisible || isHiding
        isHiding = false
        updateContent(
            for: state,
            animateBattery: shouldAnimateFull && !reduceMotion,
            animateNumbers: shouldAnimateFull && !reduceMotion && !state.mislocated
        )

        capLayer.removeAllAnimations()
        contentLayer.removeAllAnimations()
        infoLayer.removeAllAnimations()

        if shouldAnimateFull {
            isVisible = true

            if reduceMotion {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                capLayer.transform = restT
                capLayer.opacity = 1.0
                contentLayer.opacity = 1.0
                infoLayer.opacity = 1.0
                infoLayer.transform = CATransform3DIdentity
                panel.alphaValue = 1.0
                CATransaction.commit()
                capsule.setCrystalMaterialVisible(true)
                hero.playAttachAnimation(reduceMotion: true)
            } else {
                let s = CGFloat(settings.bannerScale)
                var defaultStartT = CATransform3DIdentity
                defaultStartT = CATransform3DTranslate(defaultStartT, 0, 32 * s, 0)
                // Slight compact horizontal fold so pill unfolds outward like iPadOS!
                defaultStartT = CATransform3DScale(defaultStartT, 0.62 * s, 0.78 * s, 1.0)
                let startT = startTransformFromMidflight ?? defaultStartT
                let startOpacity = CGFloat(startOpacityFromMidflight ?? 0.0)
                let useMaterialFade = capsule.usesSharpBackdrop

                CATransaction.begin()
                CATransaction.setDisableActions(true)
                capLayer.transform = restT
                // Keep capLayer.opacity locked at 1.0 so CABackdropLayer never drops its blur/grey wash pass mid-fade.
                capLayer.opacity = 1.0
                contentLayer.opacity = 1.0
                infoLayer.opacity = 1.0
                infoLayer.transform = CATransform3DIdentity
                panel.alphaValue = useMaterialFade ? 1.0 : startOpacity

                // Phase 1: Interruptible pill unfold + drop spring
                let pop = CASpringAnimation(keyPath: "transform")
                pop.fromValue = NSValue(caTransform3D: startT)
                pop.toValue = NSValue(caTransform3D: restT)
                pop.mass = 1.0
                pop.stiffness = CGFloat((wasVisibleOrHiding ? 350.0 : 300.0) * speed * speed)
                pop.damping = CGFloat((wasVisibleOrHiding ? 28.0 : 25.5) * speed)
                pop.initialVelocity = CGFloat(2.2 * speed)
                pop.duration = pop.settlingDuration
                pop.fillMode = .backwards
                capLayer.add(pop, forKey: "pillPopIn")

                // Phase 2: Staggered Row 2 glide-up & fade-in (0.09s after pill starts unfolding)
                let infoMove = CASpringAnimation(keyPath: "transform")
                infoMove.fromValue = NSValue(caTransform3D: CATransform3DMakeTranslation(0, -6.5, 0))
                infoMove.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                infoMove.mass = 0.9
                infoMove.stiffness = CGFloat(280.0 * speed * speed)
                infoMove.damping = CGFloat(24.0 * speed)
                infoMove.duration = infoMove.settlingDuration
                infoMove.beginTime = CACurrentMediaTime() + 0.09 * invSpeed
                infoMove.fillMode = .backwards
                infoLayer.add(infoMove, forKey: "infoSlideIn")

                let infoFade = CABasicAnimation(keyPath: "opacity")
                infoFade.fromValue = 0.0
                infoFade.toValue = 1.0
                infoFade.duration = 0.22 * invSpeed
                infoFade.beginTime = CACurrentMediaTime() + 0.09 * invSpeed
                infoFade.fillMode = .backwards
                infoFade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                infoLayer.add(infoFade, forKey: "infoFadeIn")

                if useMaterialFade {
                    let heroFade = CABasicAnimation(keyPath: "opacity")
                    heroFade.fromValue = wasVisibleOrHiding ? (contentLayer.presentation()?.opacity ?? 0.0) : 0.0
                    heroFade.toValue = 1.0
                    heroFade.duration = 0.16 * invSpeed
                    heroFade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    contentLayer.add(heroFade, forKey: "contentFadeIn")
                }

                CATransaction.commit()

                if useMaterialFade {
                    capsule.animateCrystalMaterial(
                        toVisible: true,
                        duration: 0.18 * invSpeed,
                        timing: CAMediaTimingFunction(name: .easeOut),
                        fromMidflight: wasVisibleOrHiding
                    )
                } else {
                    NSAnimationContext.runAnimationGroup { ctx in
                        ctx.duration = 0.16 * invSpeed
                        ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        panel.animator().alphaValue = 1.0
                    }
                }

                // Phase 1.5: Stylus hero glide + 3D full spin (or 2D perspective roll + dual sheen)
                hero.playAttachAnimation(reduceMotion: false)
            }
        }

        if state.mislocated && !reduceMotion {
            playMislocatedNudge()
            hero.playMislocatedTilt(reduceMotion: false)
        }

        let item = DispatchWorkItem { [weak self] in
            self?.hide()
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + effectiveDuration, execute: item)
    }

    private func playMislocatedNudge() {
        guard let capLayer = capsule.layer else { return }
        let shake = CAKeyframeAnimation(keyPath: "transform.translation.x")
        shake.values = [0, -7.5, 6.8, -4.5, 2.8, -1.2, 0]
        shake.keyTimes = [0, 0.15, 0.32, 0.50, 0.68, 0.84, 1.0]
        shake.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 6)
        shake.duration = 0.44
        shake.beginTime = CACurrentMediaTime() + 0.18
        capLayer.add(shake, forKey: "mislocatedShake")
    }

    func hide() {
        hideWorkItem?.cancel()
        hideWorkItem = nil
        stopPercentRoll()
        guard isVisible, !isHiding, let capLayer = capsule.layer, let contentLayer = capsule.contentContainer.layer else { return }

        isHiding = true
        let token = animToken
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        // Capture live presentation transform so interrupting mid-entrance never snaps
        let currentT = capLayer.presentation()?.transform ?? capLayer.transform

        hero.playDismissAnimation(reduceMotion: reduceMotion)

        if reduceMotion {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.22
                ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                panel.animator().alphaValue = 0.0
            }, completionHandler: { [weak self] in
                guard let self = self, self.animToken == token else { return }
                self.isVisible = false
                self.isHiding = false
            })
        } else {
            let useMaterialFade = capsule.usesSharpBackdrop
            let invSpeed = 1.0 / max(0.6, min(1.6, settings.animationSpeed))
            let exitDuration: TimeInterval = 0.22 * invSpeed
            let exitTiming = CAMediaTimingFunction(controlPoints: 0.42, 0.0, 1.0, 1.0)
            let s = CGFloat(settings.bannerScale)

            CATransaction.begin()

            let contentFade = CABasicAnimation(keyPath: "opacity")
            contentFade.fromValue = contentLayer.presentation()?.opacity ?? contentLayer.opacity
            contentFade.toValue = 0.0
            contentFade.duration = (useMaterialFade ? 0.17 : 0.16) * invSpeed
            contentFade.timingFunction = exitTiming
            contentLayer.opacity = 0.0
            contentLayer.add(contentFade, forKey: "contentFadeOut")

            var endT = CATransform3DIdentity
            endT = CATransform3DTranslate(endT, 0, 24 * s, 0)
            endT = CATransform3DScale(endT, 0.72 * s, 0.80 * s, 1.0)

            let retract = CABasicAnimation(keyPath: "transform")
            retract.fromValue = NSValue(caTransform3D: currentT)
            retract.toValue = NSValue(caTransform3D: endT)
            retract.duration = exitDuration
            retract.timingFunction = exitTiming
            capLayer.transform = endT
            capLayer.add(retract, forKey: "pillRetract")

            CATransaction.commit()

            if useMaterialFade {
                // Keep panel.alphaValue == 1.0 and capLayer.opacity == 1.0 throughout exit so
                // CABackdropLayer blur never snaps off early; rim & blur finish ahead of the grey wash.
                capsule.animateCrystalMaterial(
                    toVisible: false,
                    duration: exitDuration,
                    timing: exitTiming,
                    fromMidflight: true
                )
                DispatchQueue.main.asyncAfter(deadline: .now() + exitDuration + 0.008) { [weak self] in
                    guard let self = self, self.animToken == token else { return }
                    self.panel.alphaValue = 0.0
                    self.isVisible = false
                    self.isHiding = false
                }
            } else {
                NSAnimationContext.runAnimationGroup({ ctx in
                    ctx.duration = exitDuration
                    ctx.timingFunction = exitTiming
                    panel.animator().alphaValue = 0.0
                }, completionHandler: { [weak self] in
                    guard let self = self, self.animToken == token else { return }
                    self.isVisible = false
                    self.isHiding = false
                })
            }
        }
    }

    func updateIfVisible(state: PenChargerState) {
        guard isVisible && !isHiding else { return }
        let socChanged = state.soc != lastDisplayedPercent
        updateContent(for: state, animateBattery: socChanged, animateNumbers: false)
    }

    var isBannerVisible: Bool { isVisible }

    /// Renders a crisp 2x preview PNG of the current banner (supports both 2D and 3D Metal snapshot compositing).
    func renderSnapshot(state: PenChargerState, spinAngleDegrees: CGFloat = 0, to path: String) {
        updateContent(for: state, animateBattery: false, animateNumbers: false)
        hero.setPreviewSpinAngleDegrees(spinAngleDegrees)
        panel.alphaValue = 1.0
        capsule.layer?.opacity = 1.0
        capsule.setCrystalMaterialVisible(true)
        capsule.contentContainer.layer?.opacity = 1.0
        infoStack.layer?.opacity = 1.0
        infoStack.layer?.transform = CATransform3DIdentity
        capsule.layer?.transform = restTransform
        panel.contentView?.layoutSubtreeIfNeeded()

        guard let host = panel.contentView else { return }
        let scale: CGFloat = 2.0
        let pxW = Int(host.bounds.width * scale)
        let pxH = Int(host.bounds.height * scale)

        let isDark = capsule.isDarkAppearance
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pxW,
            pixelsHigh: pxH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        rep.size = host.bounds.size

        // Temporarily hide live SCNView while rendering host layer hierarchy, then composite crisp Metal snapshot
        var scnSnapshot: NSImage? = nil
        var scnFrameInHost: NSRect = .zero
        if let hero3D = hero as? Stylus3DView {
            let heroBounds = hero3D.bounds
            scnFrameInHost = hero3D.convert(heroBounds, to: host)
            scnSnapshot = hero3D.renderSnapshotImage(size: CGSize(width: heroBounds.width * scale, height: heroBounds.height * scale))
            hero3D.isHidden = true
        }

        NSGraphicsContext.saveGraphicsState()
        let gctx = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current = gctx

        let bg: NSColor = isDark
            ? NSColor(red: 0.11, green: 0.125, blue: 0.16, alpha: 1.0)
            : NSColor(red: 0.87, green: 0.895, blue: 0.945, alpha: 1.0)
        bg.setFill()
        host.bounds.fill()

        host.displayIgnoringOpacity(host.bounds, in: gctx)

        if let snap = scnSnapshot {
            snap.draw(in: scnFrameInHost, from: .zero, operation: .sourceOver, fraction: 1.0)
        }
        NSGraphicsContext.restoreGraphicsState()

        if let hero3D = hero as? Stylus3DView {
            hero3D.isHidden = false
        }

        if let data = rep.representation(using: .png, properties: [:]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }
}
