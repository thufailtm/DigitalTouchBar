import AppKit

// MARK: - JSON shape

struct ConfigFile: Codable {
    var version: Int?
    var accentColor: String?
    var hideAfterPress: Bool?
    var hideDelay: Double?
    var airdropMode: String?
    var layout: [LayoutEntry]
}

struct LayoutEntry: Codable {
    var type: String            // buttons | brightness | volume | nowPlaying
    var items: [ItemEntry]?
}

struct ItemEntry: Codable {
    var symbol: String
    var label: String?
    var action: String          // open | keys | media | airdrop | shell
    var value: String?
    var keepsOpen: Bool?
    var appIcon: Bool?          // show the app's real icon instead of the symbol (open actions)
}

struct Layout {
    var segments: [Segment]
    var hideAfterPress: Bool
    var hideDelay: Double
    var accent: NSColor
    var airdropMode: String
}

struct ConfigError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private struct VersionProbe: Codable { var version: Int? }

// MARK: - Loading

enum ConfigStore {
    /// Bump this when the default layout changes; older files are backed up and replaced once.
    static let currentVersion = 3

    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DigitalTouchBar")
    }
    static var fileURL: URL { directory.appendingPathComponent("config.json") }

    static var defaultData: Data { Data(defaultJSON.utf8) }

    static func ensureExists() {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: fileURL.path) {
            try? defaultData.write(to: fileURL)
        } else if let data = try? Data(contentsOf: fileURL),
                  let probe = try? JSONDecoder().decode(VersionProbe.self, from: data),
                  (probe.version ?? 1) < currentVersion {
            reset()   // old default layout: keep a backup and install the new one
        }
    }

    /// Saves the current file as config.backup.json, then writes the default config.
    static func reset() {
        let backup = directory.appendingPathComponent("config.backup.json")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.copyItem(at: fileURL, to: backup)
        try? defaultData.write(to: fileURL)
    }

    static func modificationDate() -> Date? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
        return attrs?[.modificationDate] as? Date
    }

    static func load() throws -> Layout {
        let data = try Data(contentsOf: fileURL)
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> Layout {
        let file: ConfigFile
        do {
            file = try JSONDecoder().decode(ConfigFile.self, from: data)
        } catch {
            throw ConfigError(message: "The file isn't valid (a missing comma, quote or bracket?). \(describe(error))")
        }

        var segments: [Segment] = []
        for entry in file.layout {
            switch entry.type.lowercased() {
            case "buttons":
                segments.append(.buttons(try (entry.items ?? []).map(makeItem)))
            case "volume": segments.append(.slider(.volume))
            case "brightness": segments.append(.slider(.brightness))
            case "nowplaying": segments.append(.nowPlaying)
            case "battery": segments.append(.battery)
            default:
                throw ConfigError(message: "Unknown type \"\(entry.type)\". Use buttons, brightness, volume or nowPlaying.")
            }
        }

        let accent: NSColor
        if let hex = file.accentColor {
            guard let c = colorFromHex(hex) else {
                throw ConfigError(message: "accentColor \"\(hex)\" isn't a colour. Use a hex code like #A78BFA.")
            }
            accent = c
        } else {
            accent = colorFromHex("#A78BFA") ?? .systemPurple
        }

        let airdropMode: String
        switch (file.airdropMode ?? "contacts").lowercased() {
        case "contacts", "contacts only": airdropMode = "Contacts Only"
        case "everyone": airdropMode = "Everyone"
        default:
            throw ConfigError(message: "airdropMode must be \"contacts\" or \"everyone\".")
        }

        return Layout(segments: segments,
                      hideAfterPress: file.hideAfterPress ?? true,
                      hideDelay: min(max(file.hideDelay ?? 0.1, 0), 2),
                      accent: accent,
                      airdropMode: airdropMode)
    }

    private static func makeItem(_ e: ItemEntry) throws -> BarItem {
        let v = (e.value ?? "").trimmingCharacters(in: .whitespaces)
        let action: Action
        var keeps = e.keepsOpen
        var playPause = false

        switch e.action.lowercased() {
        case "open":
            guard !v.isEmpty else {
                throw ConfigError(message: "\"\(e.symbol)\": action \"open\" needs a value (app name, /path or URL).")
            }
            action = .open(v)
        case "keys":
            guard let k = parseKeys(v) else {
                throw ConfigError(message: "\"\(e.symbol)\": can't understand keys \"\(v)\". Try something like cmd+shift+5.")
            }
            action = .keys(k.0, k.1)
        case "media":
            guard let key = mediaKeys[v.lowercased()] else {
                throw ConfigError(message: "\"\(e.symbol)\": unknown media value \"\(v)\". Use play, next, previous, mute, volumeUp, volumeDown, brightnessUp or brightnessDown.")
            }
            action = .mediaKey(key)
            if keeps == nil { keeps = true }
            playPause = (key == kPlay)
        case "airdrop":
            action = .airDrop            // one button: switches AirDrop on and off
            if keeps == nil { keeps = true }
        case "airdropwindow":
            action = .airDropWindow      // just opens the AirDrop window
        case "shell":
            guard !v.isEmpty else {
                throw ConfigError(message: "\"\(e.symbol)\": action \"shell\" needs a command in value.")
            }
            action = .shell(v)
        default:
            throw ConfigError(message: "\"\(e.symbol)\": unknown action \"\(e.action)\". Use open, keys, media, airdrop or shell.")
        }

        var icon: NSImage?
        if e.appIcon == true {
            switch action {
            case .open(let target):
                icon = appIcon(for: target)
            case .airDrop, .airDropWindow:
                let p = "/System/Library/CoreServices/Finder.app/Contents/Applications/AirDrop.app"
                if FileManager.default.fileExists(atPath: p) { icon = NSWorkspace.shared.icon(forFile: p) }
            default:
                break
            }
        }

        var active = ActiveKind.none
        switch action {
        case .mediaKey(let k) where k == kPlay || k == kNext || k == kPrev: active = .playing
        case .airDrop: active = .airdrop
        default: break
        }

        return BarItem(symbol: resolveSymbol(e.symbol, action: action),
                       label: e.label ?? e.symbol,
                       action: action,
                       keepsOpen: keeps ?? false,
                       isPlayPause: playPause,
                       icon: icon,
                       active: active)
    }

    private static func appIcon(for target: String) -> NSImage? {
        let expanded = (target as NSString).expandingTildeInPath
        if expanded.hasSuffix(".app"), FileManager.default.fileExists(atPath: expanded) {
            return NSWorkspace.shared.icon(forFile: expanded)
        }
        for dir in ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"] {
            let path = "\(dir)/\(target).app"
            if FileManager.default.fileExists(atPath: path) {
                return NSWorkspace.shared.icon(forFile: path)
            }
        }
        return nil
    }

    private static func resolveSymbol(_ name: String, action: Action) -> String {
        switch action {
        case .airDrop, .airDropWindow:
            if name == "airdrop" { return "custom.airdrop" }   // the bar draws the AirDrop logo itself
        default:
            break
        }
        if NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil { return name }
        return "questionmark.circle"
    }

    private static func describe(_ error: Error) -> String {
        if let d = error as? DecodingError {
            switch d {
            case .dataCorrupted(let c):
                if let u = c.underlyingError as NSError?,
                   let s = u.userInfo[NSDebugDescriptionErrorKey] as? String { return s }
                return c.debugDescription
            case .keyNotFound(let k, _):
                return "Missing \"\(k.stringValue)\"."
            case .typeMismatch(_, let c), .valueNotFound(_, let c):
                return c.debugDescription
            @unknown default:
                break
            }
        }
        return error.localizedDescription
    }
}

func colorFromHex(_ s: String) -> NSColor? {
    var h = s.trimmingCharacters(in: .whitespaces)
    if h.hasPrefix("#") { h.removeFirst() }
    guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
    return NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255,
                   green: CGFloat((v >> 8) & 255) / 255,
                   blue: CGFloat(v & 255) / 255,
                   alpha: 1)
}

// MARK: - Key parsing ("cmd+shift+5")

private let mediaKeys: [String: Int32] = [
    "play": kPlay, "playpause": kPlay, "next": kNext, "previous": kPrev, "prev": kPrev,
    "mute": kMute, "volumeup": kSoundUp, "volumedown": kSoundDown,
    "brightnessup": kBrightUp, "brightnessdown": kBrightDown,
]

private let keyCodes: [String: CGKeyCode] = [
    "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11,
    "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35,
    "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
    "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "9": 25, "7": 26, "8": 28, "0": 29,
    "=": 24, "-": 27, "]": 30, "[": 33, "'": 39, ";": 41, "\\": 42, ",": 43, "/": 44, ".": 47, "`": 50,
    "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
    "left": 123, "right": 124, "down": 125, "up": 126,
    "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97,
    "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
]

func parseKeys(_ s: String) -> (CGKeyCode, CGEventFlags)? {
    var flags: CGEventFlags = []
    var key: CGKeyCode?
    for raw in s.lowercased().split(separator: "+") {
        let part = raw.trimmingCharacters(in: .whitespaces)
        switch part {
        case "cmd", "command": flags.insert(.maskCommand)
        case "shift": flags.insert(.maskShift)
        case "ctrl", "control": flags.insert(.maskControl)
        case "opt", "option", "alt": flags.insert(.maskAlternate)
        default:
            guard let k = keyCodes[part] else { return nil }
            key = k
        }
    }
    guard let k = key else { return nil }
    return (k, flags)
}

// MARK: - Default config

private let defaultJSON = #"""
{
  "_help": [
    "Edit this file and save. The bar reloads by itself (or use the menu bar icon > Reload Config).",
    "accentColor lights things up when they are on (music playing, AirDrop on, dragging a slider) and the battery level, as a hex code (e.g. #A78BFA purple, #FF6B9D pink, #5AC8FA blue).",
    "layout is a left-to-right list. Each entry has a type: buttons, brightness, volume, nowPlaying or battery.",
    "Button actions: open (an app name, /path or URL), keys (e.g. cmd+shift+5), media (play, next, previous, mute, volumeUp, volumeDown, brightnessUp, brightnessDown), airdrop, shell (any terminal command in value).",
    "symbol is any SF Symbol name (the free SF Symbols app lists them). Add \"appIcon\": true to an open button (or the AirDrop button) to show the app's real icon instead.",
    "AirDrop button: click = switch AirDrop on/off, Option-click = open the AirDrop window. airdropMode is what On means: contacts or everyone.",
    "keepsOpen true keeps the bar open after the button is pressed. hideAfterPress false keeps it open after every press. hideDelay is how many seconds it waits before hiding once the cursor leaves."
  ],
  "version": 3,
  "accentColor": "#A78BFA",
  "hideAfterPress": true,
  "hideDelay": 0.1,
  "airdropMode": "contacts",
  "layout": [
    { "type": "buttons", "items": [
      { "symbol": "waveform", "label": "Siri", "action": "open", "value": "/System/Applications/Siri.app" },
      { "symbol": "sparkle", "label": "Claude", "action": "open", "value": "Claude" },
      { "symbol": "airdrop", "label": "AirDrop", "action": "airdrop" },
      { "symbol": "rectangle.3.group", "label": "Mission Control", "action": "open", "value": "/System/Applications/Mission Control.app" },
      { "symbol": "camera.viewfinder", "label": "Screenshot", "action": "keys", "value": "cmd+shift+5" }
    ]},
    { "type": "brightness" },
    { "type": "nowPlaying" },
    { "type": "buttons", "items": [
      { "symbol": "backward.fill", "label": "Previous", "action": "media", "value": "previous" },
      { "symbol": "play.fill", "label": "Play / Pause", "action": "media", "value": "play" },
      { "symbol": "forward.fill", "label": "Next", "action": "media", "value": "next" }
    ]},
    { "type": "volume" },
    { "type": "battery" },
    { "type": "buttons", "items": [
      { "symbol": "lock.fill", "label": "Lock screen", "action": "keys", "value": "cmd+ctrl+q" }
    ]}
  ]
}
"""#
