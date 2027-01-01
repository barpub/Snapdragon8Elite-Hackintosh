import AppKit
import IOKit
import IOKit.ps

// macOS private/SPI signature used by `pmset -g accps` for Bluetooth accessory batteries
@_silgen_name("IOPSCopyPowerSourcesByType")
private func IOPSCopyPowerSourcesByType(_ type: Int32) -> Unmanaged<CFTypeRef>?

struct RawChargerSnapshot: Equatable {
    let attached: Bool
    let mislocated: Bool
    let mislocatedCount: Int
    let charging: Bool
    let full: Bool
    let chargerSOC: Int?
}

struct BluetoothStylusSnapshot: Equatable {
    let connected: Bool
    let name: String
    let soc: Int?
    let charging: Bool
}

final class ChargerReader {
    static let shared = ChargerReader()
    private var cachedService: io_service_t = IO_OBJECT_NULL
    private var serviceName: String = "PianoPenCharger"

    func configure(serviceName: String) {
        let trimmed = serviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = trimmed.isEmpty ? "PianoPenCharger" : trimmed
        if target != self.serviceName {
            self.serviceName = target
            resetService()
        }
    }

    deinit {
        if cachedService != IO_OBJECT_NULL {
            IOObjectRelease(cachedService)
        }
    }

    private func getService() -> io_service_t {
        if cachedService != IO_OBJECT_NULL {
            return cachedService
        }
        let matching = IOServiceMatching(serviceName)
        cachedService = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        return cachedService
    }

    private func resetService() {
        if cachedService != IO_OBJECT_NULL {
            IOObjectRelease(cachedService)
            cachedService = IO_OBJECT_NULL
        }
    }

    /// Ultra-lightweight idle poll: single cached IOKit property read.
    func readFast() -> RawChargerSnapshot? {
        for attempt in 0..<2 {
            let service = getService()
            guard service != IO_OBJECT_NULL else { return nil }

            if let cfDict = IORegistryEntryCreateCFProperty(
                service,
                "PenCharger" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any] {
                let attached = (cfDict["Attached"] as? Bool) ?? ((cfDict["Attached"] as? NSNumber)?.boolValue ?? false)
                let mislocated = (cfDict["Mislocated"] as? Bool) ?? ((cfDict["Mislocated"] as? NSNumber)?.boolValue ?? false)
                let mislocatedCount = (cfDict["MislocatedCount"] as? NSNumber)?.intValue ?? 0
                let charging = (cfDict["Charging"] as? Bool) ?? ((cfDict["Charging"] as? NSNumber)?.boolValue ?? false)
                let full = (cfDict["Full"] as? Bool) ?? ((cfDict["Full"] as? NSNumber)?.boolValue ?? false)

                var chargerSOC: Int? = nil
                if let rawSOC = cfDict["PenSOC"] as? NSNumber {
                    let v = rawSOC.intValue
                    if v >= 1 && v <= 100 {
                        chargerSOC = v
                    }
                }
                return RawChargerSnapshot(
                    attached: attached,
                    mislocated: mislocated,
                    mislocatedCount: mislocatedCount,
                    charging: charging,
                    full: full,
                    chargerSOC: chargerSOC
                )
            }

            if attempt == 0 {
                resetService()
            }
        }
        return nil
    }
}

struct PenChargerState: Equatable {
    let attached: Bool
    let mislocated: Bool
    let charging: Bool
    let full: Bool
    let soc: Int?
    let penName: String
    let socSource: String

    private static let xiaomiPenKeywords: [String] = [
        "xiaomi focus pen",
        "xiaomi smart pen",
        "mi smart pen",
        "focus pen",
        "小米焦点触控笔",
        "小米灵感触控笔",
        "m80p",
        "pencil",
        "stylus"
    ]

    static func readBluetoothStylus(matching penName: String) -> BluetoothStylusSnapshot? {
        // Type 4 = kIOPSSourcesAccessory (Bluetooth accessories including Xiaomi Focus Pen)
        guard let blob = IOPSCopyPowerSourcesByType(4)?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return nil
        }

        let needle = penName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for ps in list {
            guard let desc = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  let name = desc["Name"] as? String else {
                continue
            }
            let lower = name.lowercased()
            let matched = (!needle.isEmpty && lower == needle) ||
                          xiaomiPenKeywords.contains(where: { lower.contains($0) })
            guard matched else { continue }

            var soc: Int? = nil
            if let cap = desc["Current Capacity"] as? NSNumber {
                let v = cap.intValue
                if v >= 1 && v <= 100 {
                    soc = v
                }
            }
            let isCharging = (desc["Is Charging"] as? Bool) ??
                             ((desc["Is Charging"] as? NSNumber)?.boolValue ?? false)
            return BluetoothStylusSnapshot(connected: true, name: name, soc: soc, charging: isCharging)
        }
        return nil
    }

    static func readBluetoothBattery(matching penName: String) -> Int? {
        readBluetoothStylus(matching: penName)?.soc
    }

    static func resolveFromBluetooth(_ bt: BluetoothStylusSnapshot, settings: BannerSettings = .load()) -> PenChargerState {
        let name = settings.customPenName.isEmpty ? bt.name : settings.customPenName
        let isFull = (bt.soc == 100)
        return PenChargerState(
            attached: bt.connected,
            mislocated: false,
            charging: bt.charging && !isFull,
            full: isFull,
            soc: bt.soc,
            penName: name,
            socSource: bt.soc != nil ? "bluetooth" : "bluetooth-no-soc"
        )
    }

    static func resolveFull(from raw: RawChargerSnapshot, settings: BannerSettings = .load(), forceMislocated: Bool = false) -> PenChargerState {
        var penName = settings.stylusModel.shortName
        if !settings.customPenName.isEmpty {
            penName = settings.customPenName
        } else if !settings.penDefaultsSuite.isEmpty,
                  let penDefaults = UserDefaults(suiteName: settings.penDefaultsSuite),
                  let stateDict = penDefaults.dictionary(forKey: "State"),
                  let name = stateDict["Name"] as? String,
                  !name.isEmpty {
            penName = name
        }

        let chargerSOC = raw.chargerSOC
        let btInfo = readBluetoothStylus(matching: penName)
        let btSOC = btInfo?.soc
        if settings.customPenName.isEmpty, let btName = btInfo?.name, !btName.isEmpty {
            penName = btName
        }

        let resolvedSOC: Int?
        let source: String
        if let bt = btSOC, let chg = chargerSOC {
            resolvedSOC = chg
            source = "charger(\(chg))/bt(\(bt))"
        } else if let chg = chargerSOC {
            resolvedSOC = chg
            source = "charger"
        } else if let bt = btSOC {
            resolvedSOC = bt
            source = "bluetooth"
        } else if raw.full {
            resolvedSOC = 100
            source = "full-flag"
        } else {
            resolvedSOC = nil
            source = "none"
        }

        let isFull = raw.full || (resolvedSOC == 100)
        let isCharging = (raw.charging || (btInfo?.charging ?? false)) && !isFull

        return PenChargerState(
            attached: raw.attached,
            mislocated: raw.mislocated || forceMislocated,
            charging: isCharging,
            full: isFull,
            soc: resolvedSOC,
            penName: penName,
            socSource: source
        )
    }

    static func readCurrent(settings: BannerSettings = .load()) -> PenChargerState? {
        ChargerReader.shared.configure(serviceName: settings.ioServiceName)
        if let raw = ChargerReader.shared.readFast() {
            return resolveFull(from: raw, settings: settings)
        }
        if let bt = readBluetoothStylus(matching: settings.customPenName.isEmpty ? settings.stylusModel.shortName : settings.customPenName) {
            return resolveFromBluetooth(bt, settings: settings)
        }
        return nil
    }
}

extension NSView {
    var isDarkAppearance: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }
}

/// Shared interface implemented by both 2D HD and 3D SceneKit stylus heroes.
protocol StylusHeroProtocol: AnyObject {
    var view: NSView { get }
    func updateAppearanceShadow()
    func configureMotion(speed: Double, enableSpin: Bool, spinTurns: Double)
    func applyStylusCustomization(_ settings: BannerSettings)
    func playAttachAnimation(reduceMotion: Bool)
    func playMislocatedTilt(reduceMotion: Bool)
    func playDismissAnimation(reduceMotion: Bool)
    func setPreviewSpinAngleDegrees(_ degrees: CGFloat)
}

extension StylusHeroProtocol {
    func configureMotion(speed: Double, enableSpin: Bool, spinTurns: Double) {}
    func applyStylusCustomization(_ settings: BannerSettings) {}
}
