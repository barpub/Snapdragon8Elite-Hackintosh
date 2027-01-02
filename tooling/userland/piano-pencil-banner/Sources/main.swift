import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var banner: BannerController!
    private var settings: BannerSettings = .load()
    private var statusItem: NSStatusItem?
    private var settingsWindow: SettingsWindowController?
    private var standaloneSettingsMode = false

    private var timer: Timer?
    private var currentInterval: TimeInterval = 0
    private var isSleeping = false
    private var lastRaw: RawChargerSnapshot?
    private var lastBluetooth: BluetoothStylusSnapshot?
    private var lastMislocatedAlertAt: TimeInterval = 0
    private var pendingAttachWork: DispatchWorkItem?
    private let rawArgs = CommandLine.arguments
    private lazy var args = Set(rawArgs)

    private func argValue(_ flag: String) -> String? {
        guard let idx = rawArgs.firstIndex(of: flag), idx + 1 < rawArgs.count else { return nil }
        return rawArgs[idx + 1]
    }

    private func argPairs(_ flag: String) -> [(String, String)] {
        var pairs: [(String, String)] = []
        var i = 0
        while i < rawArgs.count {
            if rawArgs[i] == flag, i + 2 < rawArgs.count {
                pairs.append((rawArgs[i + 1], rawArgs[i + 2]))
                i += 3
            } else {
                i += 1
            }
        }
        return pairs
    }

    private func printHelp() {
        let text = """
        PianoPencilBanner — 小米平板 8 Pro / 小米焦点触控笔 macOS 悬浮弹窗 HUD

        常用命令:
          --settings                 打开图形设置窗口（若后台已运行则唤起后台窗口）
          --show-now                 触发后台常驻进程立即弹出一次演示
          --print-state              打印当前配置与硬件状态
          --list-settings            列出所有可调节设置项及当前值
          --list-presets             列出所有内置预设（含「作者自用」）
          --preset <id>              应用预设并即时生效（如: author | native | minimal2d | showcase）
          --get <key>                读取单个设置项的值
          --set <key> <value>        修改设置项并即时生效（可重复使用多次）
          --reset-settings           恢复全部设置项为默认值
          --help, -h                 显示此帮助

        兼容快捷命令:
          --set-mode <3d|2d>
          --set-glass <crystal|native|self>
          --set-appearance <auto|light|dark>

        单次演示 / 离屏渲染:
          --mode <3d|2d> --glass <crystal|native|self> --appearance <auto|light|dark>
          --demo | --demo-charging | --demo-full | --demo-low | --demo-mislocated
          --once                     单次运行后自动退出
          --render-preview <path>    渲染 2x 静态预览 PNG（配合 --spin-angle <deg>）
        """
        print(text)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if args.contains("--help") || args.contains("-h") {
            printHelp()
            NSApp.terminate(nil)
            return
        }

        if args.contains("--list-presets") {
            for preset in BannerPreset.all {
                print("\(preset.id)  (\(preset.displayName)) — \(preset.summary)")
            }
            NSApp.terminate(nil)
            return
        }

        if args.contains("--list-settings") {
            let current = BannerSettings.load()
            for item in BannerSettings.allDescriptors {
                let val = current.valueString(for: item.key) ?? ""
                print("\(item.key) = \(val)   [\(item.rangeLabel)]  \(item.summary)")
            }
            NSApp.terminate(nil)
            return
        }

        if let getKey = argValue("--get") {
            let current = BannerSettings.load()
            if let val = current.valueString(for: getKey) {
                print(val)
                NSApp.terminate(nil)
                return
            } else {
                fputs("未知设置项: \(getKey)\n", stderr)
                exit(1)
            }
        }

        if args.contains("--reset-settings") {
            settings = BannerSettings.resetAll(broadcast: true)
            print("已恢复全部默认设置")
            if !args.contains("--show-now") && !args.contains("--demo") && !args.contains("--settings") {
                NSApp.terminate(nil)
                return
            }
        }

        if args.contains("--print-state") {
            let current = BannerSettings.load()
            ChargerReader.shared.configure(serviceName: current.ioServiceName)
            if let raw = ChargerReader.shared.readFast() {
                let s = PenChargerState.resolveFull(from: raw, settings: current)
                let macDesc = raw.penMac ?? "none"
                print("mode=\(current.renderMode.rawValue) glass=\(current.glassMode.rawValue) appearance=\(current.appearanceMode.rawValue) pen=\(s.penName) attached=\(s.attached) mislocated=\(s.mislocated) placeErr=\(raw.placeErr) mislocatedCount=\(raw.mislocatedCount) charging=\(s.charging) full=\(s.full) soc=\(s.soc.map(String.init) ?? "nil") mac=\(macDesc) vout=\(raw.txVoutMv)mV iout=\(raw.txIoutMa)mA ss=\(raw.txSs) irq=\(raw.irqMode) phase=\(raw.phase) source=\(s.socSource)")
            } else if let bt = PenChargerState.readBluetoothStylus(matching: current.customPenName.isEmpty ? current.stylusModel.shortName : current.customPenName) {
                let s = PenChargerState.resolveFromBluetooth(bt, settings: current)
                print("mode=\(current.renderMode.rawValue) glass=\(current.glassMode.rawValue) appearance=\(current.appearanceMode.rawValue) \(current.ioServiceName)=unavailable btPen=\(s.penName) connected=\(bt.connected) charging=\(s.charging) full=\(s.full) soc=\(s.soc.map(String.init) ?? "nil") source=\(s.socSource)")
            } else {
                print("mode=\(current.renderMode.rawValue) glass=\(current.glassMode.rawValue) appearance=\(current.appearanceMode.rawValue) \(current.ioServiceName)=unavailable btPen=none")
            }
            NSApp.terminate(nil)
            return
        }

        var didPersistSetting = false
        var updated = BannerSettings.load()

        if let presetId = argValue("--preset") {
            guard let preset = BannerPreset.find(presetId) else {
                fputs("未知预设: \(presetId)（运行 --list-presets 查看所有预设）\n", stderr)
                exit(1)
            }
            preset.applyTo(&updated)
            print("Applied preset \(preset.id) (\(preset.displayName))")
            didPersistSetting = true
        }

        for (k, v) in argPairs("--set") {
            if let err = updated.applyKeyValue(k, v) {
                fputs("设置失败 \(k)=\(v): \(err)\n", stderr)
                exit(1)
            }
            print("Saved \(k)=\(updated.valueString(for: k) ?? v)")
            didPersistSetting = true
        }

        if let setModeRaw = argValue("--set-mode") {
            if let err = updated.applyKeyValue("renderMode", setModeRaw) {
                fputs("设置失败 renderMode=\(setModeRaw): \(err)\n", stderr)
                exit(1)
            }
            print("Saved default RenderMode=\(updated.renderMode.rawValue)")
            didPersistSetting = true
        }

        if let setGlassRaw = argValue("--set-glass") {
            if let err = updated.applyKeyValue("glassMode", setGlassRaw) {
                fputs("设置失败 glassMode=\(setGlassRaw): \(err)\n", stderr)
                exit(1)
            }
            print("Saved default GlassMode=\(updated.glassMode.rawValue)")
            didPersistSetting = true
        }

        if let setAppRaw = argValue("--set-appearance") {
            if let err = updated.applyKeyValue("appearanceMode", setAppRaw) {
                fputs("设置失败 appearanceMode=\(setAppRaw): \(err)\n", stderr)
                exit(1)
            }
            print("Saved default AppearanceMode=\(updated.appearanceMode.rawValue)")
            didPersistSetting = true
        }

        if didPersistSetting {
            updated.save(broadcast: true)
            settings = updated
        }

        if didPersistSetting && !args.contains("--show-now") && !args.contains("--demo") && !args.contains("--settings") && argValue("--render-preview") == nil {
            NSApp.terminate(nil)
            return
        }

        let isOneShotOrDemo = args.contains("--once") || argValue("--render-preview") != nil || hasDemoFlag()

        if args.contains("--settings") && !isOneShotOrDemo {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "org.piano.pencilbanner")
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if !running.isEmpty {
                DistributedNotificationCenter.default().postNotificationName(
                    BannerIPC.openSettings,
                    object: nil,
                    userInfo: nil,
                    deliverImmediately: true
                )
                NSApp.terminate(nil)
                return
            }
            standaloneSettingsMode = true
        }

        if args.contains("--show-now") && !args.contains("--once") && argValue("--render-preview") == nil {
            DistributedNotificationCenter.default().postNotificationName(
                BannerIPC.triggerDemo,
                object: argValue("--mode"),
                userInfo: nil,
                deliverImmediately: true
            )
            NSApp.terminate(nil)
            return
        }

        settings = BannerSettings.load()
        let modeOverride = argValue("--mode").flatMap { RenderMode(rawValue: $0.lowercased()) }
        let glassOverride = argValue("--glass").flatMap { GlassMode(rawValue: $0.lowercased()) }
        let appearanceOverride = argValue("--appearance").flatMap { AppearanceMode(rawValue: $0.lowercased()) }

        ChargerReader.shared.configure(serviceName: settings.ioServiceName)
        banner = BannerController(
            settings: settings,
            modeOverride: modeOverride,
            glassOverride: glassOverride,
            appearanceOverride: appearanceOverride
        )
        lastRaw = ChargerReader.shared.readFast()
        lastBluetooth = PenChargerState.readBluetoothStylus(matching: resolvedFallbackName())

        let demoState = resolveDemoState()

        if let exportDir = argValue("--export-stylus-pngs") {
            let exporter = Stylus3DView(frame: NSRect(x: 0, y: 0, width: 250, height: 38))
            var okCount = 0
            for model in StylusModelPreset.allCases {
                let out = URL(fileURLWithPath: exportDir).appendingPathComponent("\(model.rawValue).png").path
                if exporter.exportTransparentStylusPNG(model: model, to: out, canvasWidth: 2400) {
                    print("Exported \(out)")
                    okCount += 1
                } else {
                    fputs("Failed to export \(model.rawValue)\n", stderr)
                    exit(1)
                }
            }
            print("Done exporting \(okCount) built-in stylus PNGs.")
            NSApp.terminate(nil)
            return
        }

        if let outPath = argValue("--render-preview") {
            let state = demoState ?? PenChargerState(attached: true, mislocated: false, charging: true, full: false, soc: 78, penName: resolvedFallbackName(), socSource: "demo")
            let angleDeg = CGFloat(Double(argValue("--spin-angle") ?? "0") ?? 0.0)
            banner.renderSnapshot(state: state, spinAngleDegrees: angleDeg, to: outPath)
            NSApp.terminate(nil)
            return
        }

        if let state = demoState {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                self?.banner.show(state: state)
            }
        }

        if args.contains("--once") {
            let wait = max(settings.displayDuration, settings.mislocatedDuration) + 0.9
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                NSApp.terminate(nil)
            }
            return
        }

        if standaloneSettingsMode {
            openSettingsWindow()
            return
        }

        updateStatusItemVisibility()
        registerIPCNotifications()
        registerPowerNotifications()
        updatePollCadence()
    }

    private func hasDemoFlag() -> Bool {
        args.contains("--demo") || args.contains("--demo-charging") ||
        args.contains("--demo-full") || args.contains("--demo-low") ||
        args.contains("--demo-mislocated") || args.contains("--show-now")
    }

    private func resolvedFallbackName() -> String {
        settings.customPenName.isEmpty ? settings.stylusModel.shortName : settings.customPenName
    }

    private func makeDemoState(kind: String) -> PenChargerState {
        let name = resolvedFallbackName()
        switch kind.lowercased() {
        case "charging":
            return PenChargerState(attached: true, mislocated: false, charging: true, full: false, soc: 64, penName: name, socSource: "demo")
        case "full":
            return PenChargerState(attached: true, mislocated: false, charging: true, full: true, soc: 100, penName: name, socSource: "demo")
        case "low":
            return PenChargerState(attached: true, mislocated: false, charging: true, full: false, soc: max(1, settings.lowBatteryThreshold - 6), penName: name, socSource: "demo")
        case "mislocated":
            return PenChargerState(attached: true, mislocated: true, charging: false, full: false, soc: 82, penName: name, socSource: "demo")
        default:
            return PenChargerState.readCurrent(settings: settings) ?? PenChargerState(attached: true, mislocated: false, charging: true, full: true, soc: 100, penName: name, socSource: "demo")
        }
    }

    private func resolveDemoState() -> PenChargerState? {
        if args.contains("--demo-charging") { return makeDemoState(kind: "charging") }
        if args.contains("--demo-full") { return makeDemoState(kind: "full") }
        if args.contains("--demo-low") { return makeDemoState(kind: "low") }
        if args.contains("--demo-mislocated") { return makeDemoState(kind: "mislocated") }
        if args.contains("--demo") || args.contains("--show-now") { return makeDemoState(kind: "live") }
        return nil
    }

    // MARK: - Menu Bar & Settings Window

    private func updateStatusItemVisibility() {
        if settings.showMenuBarIcon {
            guard statusItem == nil else {
                rebuildStatusMenu()
                return
            }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            if let button = item.button {
                if let img = NSImage(systemSymbolName: "applepencil.gen2", accessibilityDescription: "PianoPencilBanner") {
                    img.isTemplate = true
                    button.image = img
                } else {
                    button.title = "✎"
                }
            }
            statusItem = item
            rebuildStatusMenu()
        } else if let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    private func rebuildStatusMenu() {
        guard let item = statusItem else { return }
        let menu = NSMenu()

        let previewItem = NSMenuItem(title: "立即预览弹窗", action: #selector(menuPreviewCharging), keyEquivalent: "")
        previewItem.target = self
        menu.addItem(previewItem)

        let findPenItem = NSMenuItem(title: "查找触控笔（长震）", action: #selector(menuFindPen), keyEquivalent: "")
        findPenItem.target = self
        menu.addItem(findPenItem)

        let repairBleItem = NSMenuItem(title: "重连 / 修复触控笔配对", action: #selector(menuRepairBle), keyEquivalent: "")
        repairBleItem.target = self
        menu.addItem(repairBleItem)

        let presetMenu = NSMenu()
        for preset in BannerPreset.all {
            let pi = NSMenuItem(title: preset.displayName, action: #selector(menuSelectPreset(_:)), keyEquivalent: "")
            pi.target = self
            pi.representedObject = preset.id
            var probe = settings
            preset.applyTo(&probe)
            pi.state = (probe == settings) ? .on : .off
            presetMenu.addItem(pi)
        }
        let presetParent = NSMenuItem(title: "预设", action: nil, keyEquivalent: "")
        presetParent.submenu = presetMenu
        menu.addItem(presetParent)

        let modeMenu = NSMenu()
        for m in RenderMode.allCases {
            let mi = NSMenuItem(title: m.displayName, action: #selector(menuSelectRenderMode(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = m.rawValue
            mi.state = (settings.renderMode == m) ? .on : .off
            modeMenu.addItem(mi)
        }
        let modeParent = NSMenuItem(title: "渲染模式", action: nil, keyEquivalent: "")
        modeParent.submenu = modeMenu
        menu.addItem(modeParent)

        let glassMenu = NSMenu()
        for g in GlassMode.allCases {
            let gi = NSMenuItem(title: g.displayName, action: #selector(menuSelectGlassMode(_:)), keyEquivalent: "")
            gi.target = self
            gi.representedObject = g.rawValue
            gi.state = (settings.glassMode == g) ? .on : .off
            glassMenu.addItem(gi)
        }
        let glassParent = NSMenuItem(title: "玻璃材质", action: nil, keyEquivalent: "")
        glassParent.submenu = glassMenu
        menu.addItem(glassParent)

        let appMenu = NSMenu()
        for a in AppearanceMode.allCases {
            let ai = NSMenuItem(title: a.displayName, action: #selector(menuSelectAppearance(_:)), keyEquivalent: "")
            ai.target = self
            ai.representedObject = a.rawValue
            ai.state = (settings.appearanceMode == a) ? .on : .off
            appMenu.addItem(ai)
        }
        let appParent = NSMenuItem(title: "外观主题", action: nil, keyEquivalent: "")
        appParent.submenu = appMenu
        menu.addItem(appParent)

        menu.addItem(NSMenuItem.separator())

        let settingsItem = NSMenuItem(title: "设置…", action: #selector(openSettingsWindow), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: "退出 PianoPencilBanner", action: #selector(menuQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
    }

    private func applyAndPersist(_ newSettings: BannerSettings) {
        settings = newSettings.clamped()
        settings.save(broadcast: false)
        ChargerReader.shared.configure(serviceName: settings.ioServiceName)
        banner.applySettings(settings)
        updateStatusItemVisibility()
    }

    @objc private func menuPreviewCharging() {
        banner.show(state: makeDemoState(kind: "live"))
        updatePollCadence()
    }

    @objc private func menuFindPen() {
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name("org.piano.pen.command"),
            object: "find-pen",
            userInfo: nil,
            deliverImmediately: true
        )
    }

    @objc private func menuRepairBle() {
        DistributedNotificationCenter.default().postNotificationName(
            NSNotification.Name("org.piano.pen.command"),
            object: "repair-ble",
            userInfo: nil,
            deliverImmediately: true
        )
    }

    @objc private func menuSelectPreset(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String, let preset = BannerPreset.find(id) else { return }
        var next = settings
        preset.applyTo(&next)
        applyAndPersist(next)
        settingsWindow?.syncControls(from: next)
    }

    @objc private func menuSelectRenderMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = RenderMode(rawValue: raw) else { return }
        var next = settings
        next.renderMode = mode
        applyAndPersist(next)
        settingsWindow?.syncControls(from: next)
    }

    @objc private func menuSelectGlassMode(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = GlassMode(rawValue: raw) else { return }
        var next = settings
        next.glassMode = mode
        applyAndPersist(next)
        settingsWindow?.syncControls(from: next)
    }

    @objc private func menuSelectAppearance(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let mode = AppearanceMode(rawValue: raw) else { return }
        var next = settings
        next.appearanceMode = mode
        applyAndPersist(next)
        settingsWindow?.syncControls(from: next)
    }

    @objc private func openSettingsWindow() {
        if settingsWindow == nil {
            settingsWindow = SettingsWindowController(
                settings: settings,
                onSettingsChanged: { [weak self] next in
                    self?.applyAndPersist(next)
                },
                onPreview: { [weak self] kind in
                    guard let self = self else { return }
                    self.banner.show(state: self.makeDemoState(kind: kind))
                    self.updatePollCadence()
                },
                onClose: { [weak self] in
                    if self?.standaloneSettingsMode == true {
                        NSApp.terminate(nil)
                    }
                }
            )
        }
        settingsWindow?.showAndFocus(currentSettings: settings)
    }

    @objc private func menuQuit() {
        NSApp.terminate(nil)
    }

    // MARK: - IPC & Power

    private func registerIPCNotifications() {
        let dnc = DistributedNotificationCenter.default()
        dnc.addObserver(forName: BannerIPC.settingsChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            let loaded = BannerSettings.load()
            self.settings = loaded
            ChargerReader.shared.configure(serviceName: loaded.ioServiceName)
            self.banner.applySettings(loaded)
            self.updateStatusItemVisibility()
            self.settingsWindow?.syncControls(from: loaded)
        }
        dnc.addObserver(forName: BannerIPC.modeChanged, object: nil, queue: .main) { [weak self] note in
            guard let self = self,
                  let raw = note.object as? String,
                  let newMode = RenderMode(rawValue: raw.lowercased()) else { return }
            self.settings.renderMode = newMode
            self.banner.setMode(newMode)
            self.rebuildStatusMenu()
            self.settingsWindow?.syncControls(from: self.settings)
        }
        dnc.addObserver(forName: BannerIPC.glassChanged, object: nil, queue: .main) { [weak self] note in
            guard let self = self,
                  let raw = note.object as? String,
                  let newGlass = GlassMode(rawValue: raw.lowercased()) else { return }
            self.settings.glassMode = newGlass
            self.banner.setGlassMode(newGlass)
            self.rebuildStatusMenu()
            self.settingsWindow?.syncControls(from: self.settings)
        }
        dnc.addObserver(forName: BannerIPC.appearanceChanged, object: nil, queue: .main) { [weak self] note in
            guard let self = self,
                  let raw = note.object as? String,
                  let newApp = AppearanceMode(rawValue: raw.lowercased()) else { return }
            self.settings.appearanceMode = newApp
            self.banner.setAppearanceMode(newApp)
            self.rebuildStatusMenu()
            self.settingsWindow?.syncControls(from: self.settings)
        }
        dnc.addObserver(forName: BannerIPC.openSettings, object: nil, queue: .main) { [weak self] _ in
            self?.openSettingsWindow()
        }
        dnc.addObserver(forName: BannerIPC.triggerDemo, object: nil, queue: .main) { [weak self] note in
            guard let self = self else { return }
            if let raw = note.object as? String, let mode = RenderMode(rawValue: raw.lowercased()) {
                self.banner.setMode(mode)
            }
            self.banner.show(state: self.makeDemoState(kind: "live"))
            self.updatePollCadence()
        }
    }

    private func registerPowerNotifications() {
        let nc = NSWorkspace.shared.notificationCenter
        let pauseNames: [NSNotification.Name] = [
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification
        ]
        for name in pauseNames {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.pausePolling()
            }
        }

        let resumeNames: [NSNotification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification
        ]
        for name in resumeNames {
            nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.resumePolling()
            }
        }
    }

    private func pausePolling() {
        isSleeping = true
        timer?.invalidate()
        timer = nil
        currentInterval = 0
        pendingAttachWork?.cancel()
        pendingAttachWork = nil
    }

    private func resumePolling() {
        guard isSleeping else { return }
        isSleeping = false
        lastRaw = ChargerReader.shared.readFast()
        lastBluetooth = PenChargerState.readBluetoothStylus(matching: resolvedFallbackName())
        updatePollCadence()
    }

    private func updatePollCadence() {
        guard !isSleeping else { return }

        let desired: TimeInterval
        let tolerance: TimeInterval
        if banner.isBannerVisible {
            desired = 0.35
            tolerance = 0.05
        } else if lastRaw == nil {
            // Standalone Bluetooth fallback (no PianoPenCharger kext loaded):
            // back off aggressively with generous coalescing leeway for ~0% idle CPU.
            desired = 2.50
            tolerance = 0.60
        } else if lastRaw?.attached == true {
            desired = 1.20
            tolerance = 0.30
        } else {
            desired = 0.65
            tolerance = 0.20
        }

        if abs(currentInterval - desired) < 0.01, timer != nil {
            return
        }

        timer?.invalidate()
        currentInterval = desired
        let t = Timer(timeInterval: desired, repeats: true) { [weak self] _ in
            self?.poll()
        }
        t.tolerance = tolerance
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func poll() {
        guard let current = ChargerReader.shared.readFast() else {
            // Standalone Bluetooth fallback when PianoPenCharger kext is not loaded:
            // show the Xiaomi Focus Pen HUD on Bluetooth connect or charging-state change.
            let btNow = PenChargerState.readBluetoothStylus(matching: resolvedFallbackName())
            defer {
                lastBluetooth = btNow
                updatePollCadence()
            }
            if let nowBt = btNow {
                let wasConnected = lastBluetooth?.connected ?? false
                let chargingStarted = !(lastBluetooth?.charging ?? false) && nowBt.charging
                if !wasConnected || chargingStarted {
                    banner.show(state: PenChargerState.resolveFromBluetooth(nowBt, settings: settings))
                } else if banner.isBannerVisible,
                          (lastBluetooth?.soc != nowBt.soc || lastBluetooth?.charging != nowBt.charging) {
                    banner.updateIfVisible(state: PenChargerState.resolveFromBluetooth(nowBt, settings: settings))
                }
            } else if lastBluetooth?.connected == true, banner.isBannerVisible {
                banner.hide()
            }
            return
        }
        defer {
            lastRaw = current
            updatePollCadence()
        }
        guard let prev = lastRaw else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let mislocatedCountBumped = current.mislocatedCount > prev.mislocatedCount
        let mislocatedTurnedOn = !prev.mislocated && current.mislocated

        // Detect mislocation regardless of `attached`, and catch brief pulses via `MislocatedCount`
        if mislocatedCountBumped || mislocatedTurnedOn {
            pendingAttachWork?.cancel()
            pendingAttachWork = nil
            lastMislocatedAlertAt = now
            let fullState = PenChargerState.resolveFull(from: current, settings: settings, forceMislocated: true)
            banner.show(state: fullState, duration: settings.mislocatedDuration)
            return
        }

        if !prev.attached && current.attached {
            pendingAttachWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self = self,
                      let settledRaw = ChargerReader.shared.readFast(),
                      settledRaw.attached else { return }
                let settled = PenChargerState.resolveFull(from: settledRaw, settings: self.settings)
                if settled.mislocated {
                    self.lastMislocatedAlertAt = ProcessInfo.processInfo.systemUptime
                    self.banner.show(state: settled, duration: self.settings.mislocatedDuration)
                } else {
                    self.banner.show(state: settled)
                }
                self.updatePollCadence()
            }
            pendingAttachWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
            return
        }

        if prev.attached && !current.attached {
            pendingAttachWork?.cancel()
            pendingAttachWork = nil
            // Keep a just-triggered mislocation warning visible so the user can actually read it
            if now - lastMislocatedAlertAt >= 1.5 {
                banner.hide()
            }
            return
        }

        if current.attached && prev.mislocated && !current.mislocated {
            let fullState = PenChargerState.resolveFull(from: current, settings: settings)
            banner.show(state: fullState, duration: min(settings.displayDuration, 2.8))
            return
        }

        if banner.isBannerVisible && current.attached &&
            (prev.full != current.full || prev.chargerSOC != current.chargerSOC || prev.charging != current.charging) {
            let fullState = PenChargerState.resolveFull(from: current, settings: settings)
            banner.updateIfVisible(state: fullState)
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
