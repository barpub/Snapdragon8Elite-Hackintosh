import AppKit
import UniformTypeIdentifiers

/// Native macOS Settings window for live tuning of PencilBanner (zero third-party dependencies).
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private var settings: BannerSettings
    private let onSettingsChanged: (BannerSettings) -> Void
    private let onPreview: (String) -> Void
    private let onClose: (() -> Void)?

    // Controls — General
    private let presetPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let presetHintLabel = NSTextField(wrappingLabelWithString: "")
    private let renderModeControl = NSSegmentedControl()
    private let glassModeControl = NSSegmentedControl()
    private let appearanceControl = NSSegmentedControl()
    private let menuBarCheck = NSButton(checkboxWithTitle: "在菜单栏显示图标", target: nil, action: nil)
    private let customNameField = NSTextField()
    private let showPercentCheck = NSButton(checkboxWithTitle: "显示电量百分比文字", target: nil, action: nil)
    private let showBoltCheck = NSButton(checkboxWithTitle: "充电时显示闪电图标", target: nil, action: nil)
    private let lowBatterySlider = NSSlider()
    private let lowBatteryLabel = NSTextField(labelWithString: "")

    // Controls — Stylus
    private let stylusModelPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let stylusColorControl = NSSegmentedControl()
    private let wordmarkField = NSTextField()
    private let custom2DPathField = NSTextField()
    private let custom3DPathField = NSTextField()
    private let custom3DScaleSlider = NSSlider()
    private let custom3DScaleLabel = NSTextField(labelWithString: "")
    private let stylusStatusLabel = NSTextField(wrappingLabelWithString: "")

    // Controls — Glass
    private let blurSlider = NSSlider()
    private let blurLabel = NSTextField(labelWithString: "")
    private let satSlider = NSSlider()
    private let satLabel = NSTextField(labelWithString: "")
    private let darkWashSlider = NSSlider()
    private let darkWashLabel = NSTextField(labelWithString: "")
    private let lightWashSlider = NSSlider()
    private let lightWashLabel = NSTextField(labelWithString: "")
    private let rimSlider = NSSlider()
    private let rimLabel = NSTextField(labelWithString: "")

    // Controls — Layout & Motion
    private let positionControl = NSSegmentedControl()
    private let topOffsetSlider = NSSlider()
    private let topOffsetLabel = NSTextField(labelWithString: "")
    private let hMarginSlider = NSSlider()
    private let hMarginLabel = NSTextField(labelWithString: "")
    private let scaleSlider = NSSlider()
    private let scaleLabel = NSTextField(labelWithString: "")
    private let durationSlider = NSSlider()
    private let durationLabel = NSTextField(labelWithString: "")
    private let mislocatedDurationSlider = NSSlider()
    private let mislocatedDurationLabel = NSTextField(labelWithString: "")
    private let animSpeedSlider = NSSlider()
    private let animSpeedLabel = NSTextField(labelWithString: "")
    private let spinCheck = NSButton(checkboxWithTitle: "启用 3D 入场轴向旋转", target: nil, action: nil)
    private let spinTurnsSlider = NSSlider()
    private let spinTurnsLabel = NSTextField(labelWithString: "")
    private let percentRollCheck = NSButton(checkboxWithTitle: "启用电量数字滚动过渡", target: nil, action: nil)

    // Controls — Advanced
    private let ioServiceField = NSTextField()
    private let penSuiteField = NSTextField()

    private var isUpdatingControls = false

    init(
        settings: BannerSettings,
        onSettingsChanged: @escaping (BannerSettings) -> Void,
        onPreview: @escaping (String) -> Void,
        onClose: (() -> Void)? = nil
    ) {
        self.settings = settings
        self.onSettingsChanged = onSettingsChanged
        self.onPreview = onPreview
        self.onClose = onClose

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 536, height: 556),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = "PianoPencilBanner 设置"
        win.center()
        win.isReleasedWhenClosed = false
        super.init(window: win)
        win.delegate = self
        buildUI(in: win)
        syncControls(from: settings)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func showAndFocus(currentSettings: BannerSettings) {
        syncControls(from: currentSettings)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func syncControls(from newSettings: BannerSettings) {
        isUpdatingControls = true
        settings = newSettings.clamped()

        renderModeControl.selectedSegment = RenderMode.allCases.firstIndex(of: settings.renderMode) ?? 0
        glassModeControl.selectedSegment = GlassMode.allCases.firstIndex(of: settings.glassMode) ?? 0
        appearanceControl.selectedSegment = AppearanceMode.allCases.firstIndex(of: settings.appearanceMode) ?? 0
        menuBarCheck.state = settings.showMenuBarIcon ? .on : .off
        customNameField.stringValue = settings.customPenName
        showPercentCheck.state = settings.showBatteryPercentage ? .on : .off
        showBoltCheck.state = settings.showChargingBolt ? .on : .off
        lowBatterySlider.integerValue = settings.lowBatteryThreshold
        lowBatteryLabel.stringValue = "\(settings.lowBatteryThreshold)%"

        stylusModelPopup.selectItem(at: StylusModelPreset.allCases.firstIndex(of: settings.stylusModel) ?? 0)
        stylusColorControl.selectedSegment = StylusColorPreset.allCases.firstIndex(of: settings.stylusColorPreset) ?? 0
        wordmarkField.stringValue = settings.custom3DWordmark
        custom2DPathField.stringValue = settings.custom2DImagePath
        custom3DPathField.stringValue = settings.custom3DModelPath
        custom3DScaleSlider.doubleValue = settings.custom3DModelScale
        custom3DScaleLabel.stringValue = String(format: "%.2f×", settings.custom3DModelScale)
        let hasCustom3D = !settings.custom3DModelPath.isEmpty
        custom3DScaleSlider.isEnabled = hasCustom3D
        stylusModelPopup.isEnabled = !hasCustom3D
        stylusColorControl.isEnabled = !hasCustom3D && (settings.stylusModel == .xiaomiFocusPenWhite || settings.stylusModel == .oppoPencil2Pro)
        wordmarkField.isEnabled = !hasCustom3D
        updateStylusStatusLabel(for: settings)

        blurSlider.doubleValue = settings.blurRadius
        blurLabel.stringValue = String(format: "%.1f px", settings.blurRadius)
        satSlider.doubleValue = settings.saturation
        satLabel.stringValue = String(format: "%.2f", settings.saturation)
        darkWashSlider.doubleValue = settings.darkWashAlpha
        darkWashLabel.stringValue = String(format: "%.2f", settings.darkWashAlpha)
        lightWashSlider.doubleValue = settings.lightWashAlpha
        lightWashLabel.stringValue = String(format: "%.2f", settings.lightWashAlpha)
        rimSlider.doubleValue = settings.rimIntensity
        rimLabel.stringValue = String(format: "%.2f×", settings.rimIntensity)

        let glassEnabled = (settings.glassMode == .crystalGlass)
        for ctrl in [blurSlider, satSlider, darkWashSlider, lightWashSlider, rimSlider] {
            ctrl.isEnabled = glassEnabled
        }

        positionControl.selectedSegment = BannerPosition.allCases.firstIndex(of: settings.position) ?? 0
        topOffsetSlider.doubleValue = settings.topOffset
        topOffsetLabel.stringValue = String(format: "%.0f pt", settings.topOffset)
        hMarginSlider.doubleValue = settings.horizontalMargin
        hMarginLabel.stringValue = String(format: "%.0f pt", settings.horizontalMargin)
        hMarginSlider.isEnabled = (settings.position != .topCenter)
        scaleSlider.doubleValue = settings.bannerScale
        scaleLabel.stringValue = String(format: "%.2f×", settings.bannerScale)
        durationSlider.doubleValue = settings.displayDuration
        durationLabel.stringValue = String(format: "%.1f s", settings.displayDuration)
        mislocatedDurationSlider.doubleValue = settings.mislocatedDuration
        mislocatedDurationLabel.stringValue = String(format: "%.1f s", settings.mislocatedDuration)
        animSpeedSlider.doubleValue = settings.animationSpeed
        animSpeedLabel.stringValue = String(format: "%.2f×", settings.animationSpeed)
        spinCheck.state = settings.enableSpin3D ? .on : .off
        spinTurnsSlider.doubleValue = settings.spinTurns
        spinTurnsSlider.isEnabled = settings.enableSpin3D
        spinTurnsLabel.stringValue = String(format: "%.2f 圈", settings.spinTurns)
        percentRollCheck.state = settings.enablePercentRoll ? .on : .off

        ioServiceField.stringValue = settings.ioServiceName
        penSuiteField.stringValue = settings.penDefaultsSuite

        // Sync preset dropdown to match current settings (or show custom)
        let matchingPreset = BannerPreset.all.first { preset in
            var probe = settings
            preset.applyTo(&probe)
            return probe == settings
        }
        if let match = matchingPreset, let idx = BannerPreset.all.firstIndex(where: { $0.id == match.id }) {
            presetPopup.selectItem(at: idx)
            presetHintLabel.stringValue = match.summary
        } else {
            presetPopup.selectItem(at: BannerPreset.all.count)
            presetHintLabel.stringValue = "当前为自定义参数组合，可随时切回「作者自用」等内置预设。"
        }

        isUpdatingControls = false
    }

    func windowWillClose(_ notification: Notification) {
        onClose?()
    }

    private func buildUI(in win: NSWindow) {
        guard let content = win.contentView else { return }

        let tabView = NSTabView()
        tabView.translatesAutoresizingMaskIntoConstraints = false
        tabView.tabViewType = .topTabsBezelBorder

        tabView.addTabViewItem(makeTab(title: "常规", view: buildGeneralTab()))
        tabView.addTabViewItem(makeTab(title: "手写笔", view: buildStylusTab()))
        tabView.addTabViewItem(makeTab(title: "玻璃", view: buildGlassTab()))
        tabView.addTabViewItem(makeTab(title: "位置与动画", view: buildLayoutMotionTab()))
        tabView.addTabViewItem(makeTab(title: "高级", view: buildAdvancedTab()))

        let footer = NSStackView()
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 8
        footer.translatesAutoresizingMaskIntoConstraints = false

        let previewBtn = NSButton(title: "预览弹窗", target: self, action: #selector(handlePreviewCharging))
        previewBtn.bezelStyle = .rounded
        previewBtn.keyEquivalent = "\r"

        let lowBtn = NSButton(title: "预览低电", target: self, action: #selector(handlePreviewLow))
        lowBtn.bezelStyle = .rounded

        let misBtn = NSButton(title: "预览偏移", target: self, action: #selector(handlePreviewMislocated))
        misBtn.bezelStyle = .rounded

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let resetBtn = NSButton(title: "恢复默认", target: self, action: #selector(handleResetAll))
        resetBtn.bezelStyle = .rounded

        footer.addArrangedSubview(previewBtn)
        footer.addArrangedSubview(lowBtn)
        footer.addArrangedSubview(misBtn)
        footer.addArrangedSubview(spacer)
        footer.addArrangedSubview(resetBtn)

        content.addSubview(tabView)
        content.addSubview(footer)

        NSLayoutConstraint.activate([
            tabView.topAnchor.constraint(equalTo: content.topAnchor, constant: 14),
            tabView.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            tabView.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            tabView.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -12),

            footer.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 16),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            footer.heightAnchor.constraint(equalToConstant: 28)
        ])
    }

    private func makeTab(title: String, view: NSView) -> NSTabViewItem {
        let item = NSTabViewItem(identifier: title)
        item.label = title
        item.view = view
        return item
    }

    private func makeFormStack() -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)
        return stack
    }

    private func makeRow(label: String, control: NSView) -> NSStackView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 10
        row.translatesAutoresizingMaskIntoConstraints = false

        let lbl = NSTextField(labelWithString: label)
        lbl.alignment = .right
        lbl.font = NSFont.systemFont(ofSize: 12.5)
        lbl.translatesAutoresizingMaskIntoConstraints = false
        lbl.widthAnchor.constraint(equalToConstant: 112).isActive = true

        row.addArrangedSubview(lbl)
        row.addArrangedSubview(control)
        return row
    }

    private func configureSlider(_ slider: NSSlider, min: Double, max: Double, valueLabel: NSTextField) -> NSStackView {
        slider.minValue = min
        slider.maxValue = max
        slider.isContinuous = true
        slider.target = self
        slider.action = #selector(controlChanged(_:))
        slider.translatesAutoresizingMaskIntoConstraints = false
        slider.widthAnchor.constraint(equalToConstant: 210).isActive = true

        valueLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        valueLabel.textColor = .secondaryLabelColor
        valueLabel.alignment = .right
        valueLabel.translatesAutoresizingMaskIntoConstraints = false
        valueLabel.widthAnchor.constraint(equalToConstant: 64).isActive = true

        let wrap = NSStackView(views: [slider, valueLabel])
        wrap.orientation = .horizontal
        wrap.alignment = .centerY
        wrap.spacing = 8
        return wrap
    }

    private func makeHint(_ text: String) -> NSTextField {
        let lbl = NSTextField(wrappingLabelWithString: text)
        lbl.font = NSFont.systemFont(ofSize: 11.5)
        lbl.textColor = .secondaryLabelColor
        lbl.translatesAutoresizingMaskIntoConstraints = false
        lbl.widthAnchor.constraint(lessThanOrEqualToConstant: 410).isActive = true
        return lbl
    }

    private func buildGeneralTab() -> NSView {
        let stack = makeFormStack()

        presetPopup.removeAllItems()
        for preset in BannerPreset.all {
            presetPopup.addItem(withTitle: preset.displayName)
        }
        presetPopup.addItem(withTitle: "自定义")
        presetPopup.target = self
        presetPopup.action = #selector(presetSelected(_:))
        presetPopup.translatesAutoresizingMaskIntoConstraints = false
        presetPopup.widthAnchor.constraint(equalToConstant: 190).isActive = true

        let authorBtn = NSButton(title: "一键作者自用", target: self, action: #selector(applyAuthorPreset))
        authorBtn.bezelStyle = .rounded

        let presetRow = NSStackView(views: [presetPopup, authorBtn])
        presetRow.orientation = .horizontal
        presetRow.alignment = .centerY
        presetRow.spacing = 8
        stack.addArrangedSubview(makeRow(label: "配置预设", control: presetRow))

        presetHintLabel.font = NSFont.systemFont(ofSize: 11.2)
        presetHintLabel.textColor = .secondaryLabelColor
        presetHintLabel.translatesAutoresizingMaskIntoConstraints = false
        presetHintLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 410).isActive = true
        stack.addArrangedSubview(presetHintLabel)

        renderModeControl.segmentCount = RenderMode.allCases.count
        for (i, m) in RenderMode.allCases.enumerated() {
            renderModeControl.setLabel(m.displayName, forSegment: i)
        }
        renderModeControl.target = self
        renderModeControl.action = #selector(controlChanged(_:))
        stack.addArrangedSubview(makeRow(label: "渲染模式", control: renderModeControl))

        glassModeControl.segmentCount = GlassMode.allCases.count
        for (i, m) in GlassMode.allCases.enumerated() {
            glassModeControl.setLabel(m.displayName, forSegment: i)
        }
        glassModeControl.target = self
        glassModeControl.action = #selector(controlChanged(_:))
        stack.addArrangedSubview(makeRow(label: "玻璃材质", control: glassModeControl))

        appearanceControl.segmentCount = AppearanceMode.allCases.count
        for (i, m) in AppearanceMode.allCases.enumerated() {
            appearanceControl.setLabel(m.displayName, forSegment: i)
        }
        appearanceControl.target = self
        appearanceControl.action = #selector(controlChanged(_:))
        stack.addArrangedSubview(makeRow(label: "外观主题", control: appearanceControl))

        customNameField.placeholderString = "留空自动读取（默认 Xiaomi Focus Pen）"
        customNameField.target = self
        customNameField.action = #selector(controlChanged(_:))
        customNameField.translatesAutoresizingMaskIntoConstraints = false
        customNameField.widthAnchor.constraint(equalToConstant: 260).isActive = true
        stack.addArrangedSubview(makeRow(label: "显示名称", control: customNameField))

        stack.addArrangedSubview(makeRow(label: "低电量阈值", control: configureSlider(lowBatterySlider, min: 5, max: 40, valueLabel: lowBatteryLabel)))

        for chk in [showPercentCheck, showBoltCheck, menuBarCheck] {
            chk.target = self
            chk.action = #selector(controlChanged(_:))
            stack.addArrangedSubview(makeRow(label: "", control: chk))
        }

        stack.addArrangedSubview(makeHint("提示：隐藏菜单栏图标后，仍可通过命令行 `PianoPencilBanner --settings` 打开本窗口。更换笔身外观请切换到「手写笔」分页。"))
        return stack
    }

    private func buildStylusTab() -> NSView {
        let stack = makeFormStack()
        stack.spacing = 10

        stylusModelPopup.removeAllItems()
        for m in StylusModelPreset.allCases {
            stylusModelPopup.addItem(withTitle: m.displayName)
        }
        stylusModelPopup.target = self
        stylusModelPopup.action = #selector(stylusModelSelected(_:))
        stylusModelPopup.translatesAutoresizingMaskIntoConstraints = false
        stylusModelPopup.widthAnchor.constraint(equalToConstant: 290).isActive = true
        stack.addArrangedSubview(makeRow(label: "内置笔型", control: stylusModelPopup))

        stylusColorControl.segmentCount = StylusColorPreset.allCases.count
        for (i, p) in StylusColorPreset.allCases.enumerated() {
            stylusColorControl.setLabel(p.displayName, forSegment: i)
        }
        stylusColorControl.target = self
        stylusColorControl.action = #selector(controlChanged(_:))
        stack.addArrangedSubview(makeRow(label: "2 Pro 配色覆盖", control: stylusColorControl))

        wordmarkField.placeholderString = "留空自动（按笔型显示 xiaomi / oppo / OnePlus；填 none 隐藏）"
        wordmarkField.target = self
        wordmarkField.action = #selector(controlChanged(_:))
        wordmarkField.translatesAutoresizingMaskIntoConstraints = false
        wordmarkField.widthAnchor.constraint(equalToConstant: 290).isActive = true
        stack.addArrangedSubview(makeRow(label: "内置 3D 标识", control: wordmarkField))

        stack.addArrangedSubview(makeFileRow(
            label: "自定义 2D 图片",
            field: custom2DPathField,
            placeholder: "留空使用内置 xiaomi_focus_pen_white.png",
            chooseAction: #selector(handleChoose2DImage),
            resetAction: #selector(handleClear2DImage)
        ))

        stack.addArrangedSubview(makeFileRow(
            label: "自定义 3D 模型",
            field: custom3DPathField,
            placeholder: "留空使用内置 3D 笔（.usdz / .scn / .obj / .dae）",
            chooseAction: #selector(handleChoose3DModel),
            resetAction: #selector(handleClear3DModel)
        ))

        stack.addArrangedSubview(makeRow(
            label: "3D 模型缩放",
            control: configureSlider(custom3DScaleSlider, min: 0.50, max: 1.50, valueLabel: custom3DScaleLabel)
        ))

        stylusStatusLabel.font = NSFont.systemFont(ofSize: 11.2)
        stylusStatusLabel.textColor = .secondaryLabelColor
        stylusStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        stylusStatusLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 446).isActive = true
        stack.addArrangedSubview(stylusStatusLabel)

        let copyPromptBtn = NSButton(title: "复制 AI 画笔提示词", target: self, action: #selector(handleCopyAIPrompt))
        copyPromptBtn.bezelStyle = .rounded

        let openDocBtn = NSButton(title: "打开完整提示词文档", target: self, action: #selector(handleOpenPromptDoc))
        openDocBtn.bezelStyle = .rounded

        let promptRow = NSStackView(views: [copyPromptBtn, openDocBtn])
        promptRow.orientation = .horizontal
        promptRow.alignment = .centerY
        promptRow.spacing = 8
        stack.addArrangedSubview(makeRow(label: "AI 绘图替换", control: promptRow))

        stack.addArrangedSubview(makeHint("2D 图片要求：水平摆放、笔尖朝右、纯透明底 RGBA PNG、无投影/无多余留白。\n3D 模型要求：支持 .usdz / .scn / .obj / .dae，加载时自动居中并缩放至弹窗宽度；若文件无效将自动回退内置笔身。"))
        return stack
    }

    private func makeFileRow(
        label: String,
        field: NSTextField,
        placeholder: String,
        chooseAction: Selector,
        resetAction: Selector
    ) -> NSStackView {
        field.placeholderString = placeholder
        field.target = self
        field.action = #selector(controlChanged(_:))
        field.lineBreakMode = .byTruncatingMiddle
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: 196).isActive = true

        let chooseBtn = NSButton(title: "选择…", target: self, action: chooseAction)
        chooseBtn.bezelStyle = .rounded

        let clearBtn = NSButton(title: "默认", target: self, action: resetAction)
        clearBtn.bezelStyle = .rounded

        let wrap = NSStackView(views: [field, chooseBtn, clearBtn])
        wrap.orientation = .horizontal
        wrap.alignment = .centerY
        wrap.spacing = 6
        return makeRow(label: label, control: wrap)
    }

    private func updateStylusStatusLabel(for s: BannerSettings) {
        var parts: [String] = []
        if s.custom2DImagePath.isEmpty {
            parts.append("2D: 内置（\(s.stylusModel.shortName)）")
        } else {
            let p = Stylus2DView.resolveExpandedPath(s.custom2DImagePath)
            parts.append(FileManager.default.fileExists(atPath: p) ? "2D: 已加载自定义图片" : "2D: ⚠️ 文件不存在，已回退内置")
        }
        if s.custom3DModelPath.isEmpty {
            parts.append("3D: 内置（\(s.stylusModel.shortName)）")
        } else {
            let p = Stylus2DView.resolveExpandedPath(s.custom3DModelPath)
            parts.append(FileManager.default.fileExists(atPath: p) ? "3D: 已加载自定义模型" : "3D: ⚠️ 文件不存在，已回退内置")
        }
        stylusStatusLabel.stringValue = parts.joined(separator: "   |   ")
    }

    private func buildGlassTab() -> NSView {
        let stack = makeFormStack()
        stack.addArrangedSubview(makeHint("以下参数仅在「Crystal 水晶玻璃」模式下生效。默认值为针对 macOS 27 ClearLight 桌面小组件调校后的基准。"))
        stack.addArrangedSubview(makeRow(label: "模糊半径", control: configureSlider(blurSlider, min: 0.0, max: 12.0, valueLabel: blurLabel)))
        stack.addArrangedSubview(makeRow(label: "背景饱和度", control: configureSlider(satSlider, min: 0.0, max: 2.0, valueLabel: satLabel)))
        stack.addArrangedSubview(makeRow(label: "深色灰底", control: configureSlider(darkWashSlider, min: 0.0, max: 0.80, valueLabel: darkWashLabel)))
        stack.addArrangedSubview(makeRow(label: "浅色白底", control: configureSlider(lightWashSlider, min: 0.0, max: 0.80, valueLabel: lightWashLabel)))
        stack.addArrangedSubview(makeRow(label: "边缘高光", control: configureSlider(rimSlider, min: 0.0, max: 2.0, valueLabel: rimLabel)))

        let resetGlassBtn = NSButton(title: "恢复玻璃默认参数", target: self, action: #selector(handleResetGlass))
        resetGlassBtn.bezelStyle = .rounded
        stack.addArrangedSubview(makeRow(label: "", control: resetGlassBtn))
        return stack
    }

    private func buildLayoutMotionTab() -> NSView {
        let stack = makeFormStack()
        stack.spacing = 10

        positionControl.segmentCount = BannerPosition.allCases.count
        for (i, p) in BannerPosition.allCases.enumerated() {
            positionControl.setLabel(p.displayName, forSegment: i)
        }
        positionControl.target = self
        positionControl.action = #selector(controlChanged(_:))
        stack.addArrangedSubview(makeRow(label: "屏幕位置", control: positionControl))

        stack.addArrangedSubview(makeRow(label: "顶部间距", control: configureSlider(topOffsetSlider, min: 0.0, max: 120.0, valueLabel: topOffsetLabel)))
        stack.addArrangedSubview(makeRow(label: "左右间距", control: configureSlider(hMarginSlider, min: 0.0, max: 120.0, valueLabel: hMarginLabel)))
        stack.addArrangedSubview(makeRow(label: "弹窗缩放", control: configureSlider(scaleSlider, min: 0.80, max: 1.30, valueLabel: scaleLabel)))
        stack.addArrangedSubview(makeRow(label: "吸附停留", control: configureSlider(durationSlider, min: 1.5, max: 10.0, valueLabel: durationLabel)))
        stack.addArrangedSubview(makeRow(label: "偏移停留", control: configureSlider(mislocatedDurationSlider, min: 1.5, max: 10.0, valueLabel: mislocatedDurationLabel)))
        stack.addArrangedSubview(makeRow(label: "动画速度", control: configureSlider(animSpeedSlider, min: 0.60, max: 1.60, valueLabel: animSpeedLabel)))

        spinCheck.target = self
        spinCheck.action = #selector(controlChanged(_:))
        stack.addArrangedSubview(makeRow(label: "", control: spinCheck))
        stack.addArrangedSubview(makeRow(label: "3D 旋转圈数", control: configureSlider(spinTurnsSlider, min: 0.0, max: 2.0, valueLabel: spinTurnsLabel)))

        percentRollCheck.target = self
        percentRollCheck.action = #selector(controlChanged(_:))
        stack.addArrangedSubview(makeRow(label: "", control: percentRollCheck))
        return stack
    }

    private func buildAdvancedTab() -> NSView {
        let stack = makeFormStack()
        stack.addArrangedSubview(makeHint("驱动适配项默认接入小米平板 8 Pro（PianoPenCharger）；未加载内核驱动时自动回退监听 macOS 蓝牙手写笔电量。"))

        ioServiceField.target = self
        ioServiceField.action = #selector(controlChanged(_:))
        ioServiceField.translatesAutoresizingMaskIntoConstraints = false
        ioServiceField.widthAnchor.constraint(equalToConstant: 260).isActive = true
        stack.addArrangedSubview(makeRow(label: "IOKit 服务名", control: ioServiceField))

        penSuiteField.target = self
        penSuiteField.action = #selector(controlChanged(_:))
        penSuiteField.translatesAutoresizingMaskIntoConstraints = false
        penSuiteField.widthAnchor.constraint(equalToConstant: 260).isActive = true
        stack.addArrangedSubview(makeRow(label: "Defaults Suite", control: penSuiteField))

        stack.addArrangedSubview(makeHint("常用命令：\n• PianoPencilBanner --list-settings 查看所有可配置项\n• PianoPencilBanner --set blurRadius 2.4 即时生效\n• PianoPencilBanner --reset-settings 恢复默认设置"))
        return stack
    }

    @objc private func controlChanged(_ sender: Any?) {
        guard !isUpdatingControls else { return }
        var next = settings
        next.renderMode = RenderMode.allCases[max(0, renderModeControl.selectedSegment)]
        next.glassMode = GlassMode.allCases[max(0, glassModeControl.selectedSegment)]
        next.appearanceMode = AppearanceMode.allCases[max(0, appearanceControl.selectedSegment)]
        next.showMenuBarIcon = (menuBarCheck.state == .on)
        next.customPenName = customNameField.stringValue
        next.showBatteryPercentage = (showPercentCheck.state == .on)
        next.showChargingBolt = (showBoltCheck.state == .on)
        next.lowBatteryThreshold = lowBatterySlider.integerValue

        next.stylusColorPreset = StylusColorPreset.allCases[max(0, stylusColorControl.selectedSegment)]
        next.custom3DWordmark = wordmarkField.stringValue
        next.custom2DImagePath = custom2DPathField.stringValue
        next.custom3DModelPath = custom3DPathField.stringValue
        next.custom3DModelScale = custom3DScaleSlider.doubleValue

        next.blurRadius = blurSlider.doubleValue
        next.saturation = satSlider.doubleValue
        next.darkWashAlpha = darkWashSlider.doubleValue
        next.lightWashAlpha = lightWashSlider.doubleValue
        next.rimIntensity = rimSlider.doubleValue

        next.position = BannerPosition.allCases[max(0, positionControl.selectedSegment)]
        next.topOffset = topOffsetSlider.doubleValue
        next.horizontalMargin = hMarginSlider.doubleValue
        next.bannerScale = scaleSlider.doubleValue
        next.displayDuration = durationSlider.doubleValue
        next.mislocatedDuration = mislocatedDurationSlider.doubleValue
        next.animationSpeed = animSpeedSlider.doubleValue
        next.enableSpin3D = (spinCheck.state == .on)
        next.spinTurns = spinTurnsSlider.doubleValue
        next.enablePercentRoll = (percentRollCheck.state == .on)

        next.ioServiceName = ioServiceField.stringValue
        next.penDefaultsSuite = penSuiteField.stringValue

        let clamped = next.clamped()
        syncControls(from: clamped)
        onSettingsChanged(clamped)
    }

    @objc private func presetSelected(_ sender: NSPopUpButton) {
        guard !isUpdatingControls else { return }
        let idx = sender.indexOfSelectedItem
        guard idx >= 0 && idx < BannerPreset.all.count else { return }
        let preset = BannerPreset.all[idx]
        var next = settings
        preset.applyTo(&next)
        syncControls(from: next)
        onSettingsChanged(next)
    }

    @objc private func applyAuthorPreset() {
        guard let author = BannerPreset.find("author") else { return }
        var next = settings
        author.applyTo(&next)
        syncControls(from: next)
        onSettingsChanged(next)
    }

    @objc private func handleResetGlass() {
        var next = settings
        let def = BannerSettings.default
        next.blurRadius = def.blurRadius
        next.saturation = def.saturation
        next.darkWashAlpha = def.darkWashAlpha
        next.lightWashAlpha = def.lightWashAlpha
        next.rimIntensity = def.rimIntensity
        syncControls(from: next)
        onSettingsChanged(next)
    }

    @objc private func handleResetAll() {
        let def = BannerSettings.default
        syncControls(from: def)
        onSettingsChanged(def)
    }

    @objc private func stylusModelSelected(_ sender: NSPopUpButton) {
        guard !isUpdatingControls else { return }
        let idx = sender.indexOfSelectedItem
        guard idx >= 0 && idx < StylusModelPreset.allCases.count else { return }
        let model = StylusModelPreset.allCases[idx]
        var next = settings
        next.stylusModel = model
        next.stylusColorPreset = model.defaultColorPreset
        next.custom3DWordmark = ""
        syncControls(from: next)
        onSettingsChanged(next)
    }

    @objc private func handleChoose2DImage() {
        let panel = NSOpenPanel()
        panel.title = "选择自定义 2D 手写笔图片"
        panel.message = "推荐使用水平摆放、笔尖朝右、纯透明底的 RGBA PNG（紧贴笔身裁切）"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.png, .webP, .tiff, .jpeg]
        if panel.runModal() == .OK, let url = panel.url {
            var next = settings
            next.custom2DImagePath = url.path
            next.renderMode = .mode2D
            syncControls(from: next)
            onSettingsChanged(next)
        }
    }

    @objc private func handleClear2DImage() {
        var next = settings
        next.custom2DImagePath = ""
        syncControls(from: next)
        onSettingsChanged(next)
    }

    @objc private func handleChoose3DModel() {
        let panel = NSOpenPanel()
        panel.title = "选择自定义 3D 手写笔模型"
        panel.message = "支持 .usdz / .scn / .dae / .obj，加载后将自动居中并缩放至胶囊宽度"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = ["usdz", "scn", "dae", "obj"].compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK, let url = panel.url {
            var next = settings
            next.custom3DModelPath = url.path
            next.renderMode = .mode3D
            syncControls(from: next)
            onSettingsChanged(next)
        }
    }

    @objc private func handleClear3DModel() {
        var next = settings
        next.custom3DModelPath = ""
        next.custom3DModelScale = 1.0
        syncControls(from: next)
        onSettingsChanged(next)
    }

    private func locatePromptDocURL() -> URL? {
        if let bundled = Bundle.main.url(forResource: "AI_STYLUS_PROMPT", withExtension: "md") {
            return bundled
        }
        let repoDoc = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("docs/AI_STYLUS_PROMPT.md")
        return FileManager.default.fileExists(atPath: repoDoc.path) ? repoDoc : nil
    }

    @objc private func handleCopyAIPrompt() {
        let content: String
        if let url = locatePromptDocURL(), let text = try? String(contentsOf: url, encoding: .utf8) {
            content = text
        } else {
            content = """
            请为 macOS 悬浮弹窗项目 PianoPencilBanner 绘制一支【替换为你的手写笔型号】的 2D 透明底素材（RGBA PNG）：
            - 水平放置，笔尾在左，笔尖严格朝右，正交平视无透视畸变
            - 纯透明背景（Alpha=0），禁止白底/灰底/棋盘格，禁止烘焙投影、发光、手部或桌面装饰
            - 紧贴笔身边缘裁切（四周透明留白 ≤ 2%~4%），宽度推荐 1800~2400 px，按真实长径比换算高度
            - 柔和棚拍顶光，保留笔身材质质感与微小品牌文字，边缘抗锯齿干净利落
            """
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(content, forType: .string)
        stylusStatusLabel.stringValue = "已复制 AI 画笔提示词到剪贴板，可直接粘贴给 AI 工具使用。"
    }

    @objc private func handleOpenPromptDoc() {
        if let url = locatePromptDocURL() {
            NSWorkspace.shared.open(url)
        } else {
            stylusStatusLabel.stringValue = "未找到 AI_STYLUS_PROMPT.md，请点击「复制 AI 画笔提示词」。"
        }
    }

    @objc private func handlePreviewCharging() { onPreview("charging") }
    @objc private func handlePreviewLow() { onPreview("low") }
    @objc private func handlePreviewMislocated() { onPreview("mislocated") }
}
