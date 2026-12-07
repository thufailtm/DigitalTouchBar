import AppKit
import Combine
import IOKit.ps

/// Battery level via IOKit power sources.
enum Battery {
    struct Info { let percent: Int; let charging: Bool }

    static func read() -> Info? {
        guard let snap = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(snap)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(snap, ps)?.takeUnretainedValue() as? [String: Any],
                  let cur = d["Current Capacity"] as? Int,
                  let max = d["Max Capacity"] as? Int, max > 0 else { continue }
            let charging = (d["Is Charging"] as? Bool) ?? false
            let onAC = (d["Power Source State"] as? String) == "AC Power"
            // "charging" here means plugged in: the charger can pause (e.g. at 80%) while still connected
            return Info(percent: min(100, cur * 100 / max), charging: charging || onAC)
        }
        return nil
    }
}

/// AirDrop counts as "on" when Bluetooth and Wi-Fi are on and receiving isn't set to Off.
enum AirDropStatus {
    static func isOn() -> Bool {
        guard Bluetooth.isOn, WiFiPower.isOn else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        p.arguments = ["read", "com.apple.sharingd", "DiscoverableMode"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return true }
        p.waitUntilExit()
        let mode = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return mode != "Off"
    }
}

/// Things the bar shows the state of: battery and AirDrop.
final class SystemState: ObservableObject {
    @Published var airDropOn = false
    @Published var batteryPercent = 100
    @Published var charging = false
    @Published var hasBattery = true

    private var airDropBusy = false
    private var powerSource: CFRunLoopSource?

    /// macOS tells us the moment the charger is plugged in or removed.
    func startPowerNotifications() {
        guard powerSource == nil else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        let source = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let me = Unmanaged<SystemState>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.async { me.syncBattery() }
        }, context)?.takeRetainedValue()
        if let source {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, CFRunLoopMode.commonModes)
            powerSource = source
        }
    }

    init() { sync() }

    func syncBattery() {
        if let b = Battery.read() {
            if hasBattery != true { hasBattery = true }
            if batteryPercent != b.percent { batteryPercent = b.percent }
            if charging != b.charging { charging = b.charging }
        } else if hasBattery {
            hasBattery = false
        }
    }

    func sync() {
        syncBattery()

        guard !airDropBusy else { return }
        airDropBusy = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let on = AirDropStatus.isOn()
            DispatchQueue.main.async {
                guard let self else { return }
                self.airDropBusy = false
                if self.airDropOn != on { self.airDropOn = on }
            }
        }
    }
}

/// Switches AirDrop receiving on or off (the same setting Control Center changes).
enum AirDrop {
    static func set(on: Bool, mode: String) {
        DispatchQueue.global(qos: .userInitiated).async {
            if on {
                // AirDrop needs Bluetooth and Wi-Fi
                let bt = Bluetooth.ensureOn()
                let wifi = WiFiPower.ensureOn()
                if bt || wifi { Thread.sleep(forTimeInterval: 1.0) }
                write(mode)
            } else {
                write("Off")
            }
        }
    }

    private static func write(_ mode: String) {
        run("/usr/bin/defaults", ["write", "com.apple.sharingd", "DiscoverableMode", "-string", mode])
        run("/usr/bin/killall", ["sharingd"])   // sharingd restarts by itself and picks up the change
    }

    private static func run(_ path: String, _ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
        p.waitUntilExit()
    }
}
