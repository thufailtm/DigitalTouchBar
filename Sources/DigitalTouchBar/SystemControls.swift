import AppKit
import CoreAudio
import AudioToolbox
import CoreWLAN

/// Output volume via CoreAudio (0...1).
enum SystemVolume {
    private static func device() -> AudioDeviceID {
        var id = AudioDeviceID(0)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        return id
    }

    // 'vmvc' = virtual main volume
    private static var volumeAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: AudioObjectPropertySelector(0x766D7663),
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain)
    }

    static func get() -> Float {
        var v: Float32 = 0.5
        var addr = volumeAddress
        var size = UInt32(MemoryLayout<Float32>.size)
        AudioObjectGetPropertyData(device(), &addr, 0, nil, &size, &v)
        return v
    }

    static func set(_ value: Float) {
        var v = Float32(min(max(value, 0), 1))
        var addr = volumeAddress
        AudioObjectSetPropertyData(device(), &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
    }
}

/// Built-in display brightness via the private DisplayServices framework.
/// Falls back to stepping the brightness keys if that isn't available.
enum SystemBrightness {
    private typealias GetFn = @convention(c) (UInt32, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (UInt32, Float) -> Int32

    private static let lib = dlopen(
        "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)

    private static let getFn: GetFn? = {
        guard let l = lib, let s = dlsym(l, "DisplayServicesGetBrightness") else { return nil }
        return unsafeBitCast(s, to: GetFn.self)
    }()

    private static let setFn: SetFn? = {
        guard let l = lib, let s = dlsym(l, "DisplayServicesSetBrightness") else { return nil }
        return unsafeBitCast(s, to: SetFn.self)
    }()

    private static var display: UInt32 {
        var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        var n: UInt32 = 0
        CGGetOnlineDisplayList(8, &ids, &n)
        for i in 0..<Int(n) where CGDisplayIsBuiltin(ids[i]) != 0 { return ids[i] }
        return CGMainDisplayID()
    }

    private static var lastStep = 8

    static func get() -> Double {
        var v: Float = 0.5
        if let f = getFn { _ = f(display, &v) }
        lastStep = Int((Double(v) * 16).rounded())
        return Double(v)
    }

    static func set(_ value: Double) {
        if let f = setFn {
            _ = f(display, Float(min(max(value, 0), 1)))
        } else {
            let step = Int((value * 16).rounded())
            let diff = step - lastStep
            if diff != 0 {
                for _ in 0..<abs(diff) { postMediaKey(diff > 0 ? kBrightUp : kBrightDown) }
                lastStep = step
            }
        }
    }
}

/// Bluetooth power via the IOBluetooth framework.
enum Bluetooth {
    private typealias GetFn = @convention(c) () -> Int32
    private typealias SetFn = @convention(c) (Int32) -> Void

    private static let lib = dlopen("/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth", RTLD_LAZY)

    private static let getFn: GetFn? = {
        guard let l = lib, let s = dlsym(l, "IOBluetoothPreferenceGetControllerPowerState") else { return nil }
        return unsafeBitCast(s, to: GetFn.self)
    }()

    private static let setFn: SetFn? = {
        guard let l = lib, let s = dlsym(l, "IOBluetoothPreferenceSetControllerPowerState") else { return nil }
        return unsafeBitCast(s, to: SetFn.self)
    }()

    static var isOn: Bool { (getFn?() ?? 1) != 0 }

    /// Turns Bluetooth on if it's off. Returns true if it had to switch it on.
    @discardableResult
    static func ensureOn() -> Bool {
        guard let g = getFn, let s = setFn, g() == 0 else { return false }
        s(1)
        return true
    }
}

enum WiFiPower {
    static var isOn: Bool { CWWiFiClient.shared().interface()?.powerOn() ?? true }

    /// Turns Wi-Fi on if it's off. Returns true if it had to switch it on.
    @discardableResult
    static func ensureOn() -> Bool {
        guard let i = CWWiFiClient.shared().interface(), !i.powerOn() else { return false }
        return (try? i.setPower(true)) != nil
    }
}
