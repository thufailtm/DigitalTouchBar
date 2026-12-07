import AppKit

enum Action {
    case mediaKey(Int32)
    case open(String)          // app name, /path, ~/path or URL
    case keys(CGKeyCode, CGEventFlags)
    case airDrop            // toggles AirDrop on / off
    case airDropWindow      // just opens the AirDrop window
    case shell(String)
}

struct BarItem: Identifiable {
    let id = UUID()
    let symbol: String
    let label: String
    let action: Action
    /// true = bar stays open after pressing
    var keepsOpen = false
    /// the play/pause button swaps its icon to match what's playing
    var isPlayPause = false
    /// optional full-colour icon (e.g. the real app icon) shown instead of the symbol
    var icon: NSImage? = nil
    /// what lights this button up in the accent colour
    var active: ActiveKind = .none
}

enum ActiveKind { case none, playing, airdrop }

enum SliderKind { case volume, brightness }

enum Segment {
    case buttons([BarItem])
    case slider(SliderKind)
    case nowPlaying
    case battery
}

// NX_KEYTYPE_* codes
let kSoundUp: Int32 = 0, kSoundDown: Int32 = 1
let kBrightUp: Int32 = 2, kBrightDown: Int32 = 3
let kMute: Int32 = 7
let kPlay: Int32 = 16, kNext: Int32 = 17, kPrev: Int32 = 18

func runAction(_ action: Action) {
    switch action {
    case .mediaKey(let key): postMediaKey(key)
    case .open(let target): openTarget(target)
    case .keys(let code, let flags): postKey(code, flags)
    case .airDrop: AirDrop.set(on: !AirDropStatus.isOn(), mode: "Contacts Only")
    case .airDropWindow: startAirDrop()
    case .shell(let cmd):
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/zsh")
        p.arguments = ["-lc", cmd]
        try? p.run()
    }
}

func openTarget(_ v: String) {
    if v.contains("://"), let url = URL(string: v) {
        NSWorkspace.shared.open(url)
    } else if v.hasPrefix("/") || v.hasPrefix("~") {
        NSWorkspace.shared.open(URL(fileURLWithPath: (v as NSString).expandingTildeInPath))
    } else {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-a", v]
        try? p.run()
    }
}

func postMediaKey(_ key: Int32) {
    func send(down: Bool) {
        let flags: Int = down ? 0xa00 : 0xb00
        let data1 = Int(key << 16) | flags
        let event = NSEvent.otherEvent(
            with: .systemDefined, location: .zero,
            modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(flags)),
            timestamp: 0, windowNumber: 0, context: nil,
            subtype: 8, data1: data1, data2: -1)
        event?.cgEvent?.post(tap: .cghidEventTap)
    }
    send(down: true)
    send(down: false)
}

func postKey(_ code: CGKeyCode, _ flags: CGEventFlags) {
    let src = CGEventSource(stateID: .hidSystemState)
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
        e?.flags = flags
        e?.post(tap: .cghidEventTap)
    }
}

/// Like tapping AirDrop on an iPhone: make sure Bluetooth and Wi-Fi are on, then open AirDrop.
func startAirDrop() {
    let btChanged = Bluetooth.ensureOn()
    let wifiChanged = WiFiPower.ensureOn()
    let delay: TimeInterval = (btChanged || wifiChanged) ? 1.2 : 0
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { openAirDropWindow() }
}

func openAirDropWindow() {
    let path = "/System/Library/CoreServices/Finder.app/Contents/Applications/AirDrop.app"
    if FileManager.default.fileExists(atPath: path) {
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    } else {
        // Finder, then its AirDrop shortcut (Cmd+Shift+R)
        NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            postKey(15, [.maskCommand, .maskShift])
        }
    }
}
