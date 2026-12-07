import AppKit
import Combine

/// Reads the current track from Spotify / Apple Music, or a YouTube tab in Chrome, Brave, Edge or Safari.
/// Only looks at apps that are already running.
final class NowPlaying: ObservableObject {
    @Published var title = ""
    @Published var artist = ""
    @Published var isPlaying = false
    @Published var artwork: NSImage?
    @Published var artVersion = 0

    struct Source {
        let app: String
        let bundle: String
        var windowIndex: Int? = nil
        var tabIndex: Int? = nil
    }

    private(set) var source: Source?
    private var busy = false
    private var artKey = ""
    private var browserPlaying = true   // browsers don't tell us if a video is paused, so we track our own presses

    /// Flip the play/pause icon right away; the next refresh confirms it.
    func togglePlayingOptimistically() {
        isPlaying.toggle()
        browserPlaying = isPlaying
    }

    private struct Track {
        let title: String
        let artist: String
        let playing: Bool
        let artURL: String?
        let source: Source
    }

    private static let players: [(name: String, bundle: String)] = [
        ("Spotify", "com.spotify.client"),
        ("Music", "com.apple.Music"),
    ]

    private static let browsers: [(name: String, bundle: String, prop: String)] = [
        ("Google Chrome", "com.google.Chrome", "title"),
        ("Brave Browser", "com.brave.Browser", "title"),
        ("Microsoft Edge", "com.microsoft.edgemac", "title"),
        ("Safari", "com.apple.Safari", "name"),
    ]

    func refresh() {
        guard !busy else { return }
        let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })
        let apps = Self.players.filter { running.contains($0.bundle) }
        let browsers = Self.browsers.filter { running.contains($0.bundle) }
        busy = true

        DispatchQueue.global(qos: .utility).async { [weak self] in
            var best: Track?
            for p in apps {
                guard let t = Self.queryPlayer(p.name, bundle: p.bundle) else { continue }
                if t.playing { best = t; break }
                if best == nil { best = t }
            }
            // Nothing actively playing in a music app: look for a YouTube tab
            if best?.playing != true {
                for b in browsers {
                    if let t = Self.queryBrowser(b) { best = t; break }
                }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                let key = best.map { "\($0.source.app)|\($0.title)|\($0.artist)" } ?? ""
                let isBrowser = best?.source.windowIndex != nil
                if key != self.artKey, isBrowser { self.browserPlaying = true }
                let t = best?.title ?? "", a = best?.artist ?? ""
                let p = best.map { isBrowser ? self.browserPlaying : $0.playing } ?? false
                if self.title != t { self.title = t }
                if self.artist != a { self.artist = a }
                if self.isPlaying != p { self.isPlaying = p }
                self.source = best?.source

                if key != self.artKey {
                    self.artKey = key
                    if let track = best { self.loadArtwork(track, key: key) } else { self.setArt(nil) }
                }
            }
        }
    }

    // MARK: Transport controls

    /// Sends play/pause, next or previous straight to Spotify / Apple Music.
    /// Returns false when the source is a browser tab (the caller then uses the media keys).
    func control(_ key: Int32) -> Bool {
        let cmd: String
        switch key {
        case kPlay: cmd = "playpause"
        case kNext: cmd = "next track"
        case kPrev: cmd = "previous track"
        default: return false
        }

        var app: String?
        if let s = source {
            if s.windowIndex == nil { app = s.app }
        } else {
            // Nothing detected (e.g. Spotify is open but stopped): still target the music app, not the media keys
            let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })
            app = Self.players.first { running.contains($0.bundle) }?.name
        }
        guard let target = app else { return false }

        ScriptRunner.runAsync("tell application \"\(target)\" to \(cmd)")
        return true
    }

    // MARK: Jump to the source

    func openSource() {
        guard let s = source else { return }
        if let wi = s.windowIndex, let ti = s.tabIndex {
            let script: String
            if s.app == "Safari" {
                script = """
                tell application "Safari"
                    set current tab of window \(wi) to tab \(ti) of window \(wi)
                    set index of window \(wi) to 1
                    activate
                end tell
                """
            } else {
                script = """
                tell application "\(s.app)"
                    set active tab index of window \(wi) to \(ti)
                    set index of window \(wi) to 1
                    activate
                end tell
                """
            }
            DispatchQueue.global(qos: .userInitiated).async { _ = Self.runOsascript(script) }
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: s.bundle) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    // MARK: Artwork

    private func setArt(_ image: NSImage?) {
        artwork = image
        artVersion += 1
    }

    private func finishArt(key: String, image: NSImage?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.artKey == key else { return }
            self.setArt(image)
        }
    }

    private func loadArtwork(_ track: Track, key: String) {
        if track.source.app == "Music" {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                self?.finishArt(key: key, image: Self.musicArtwork())
            }
        } else {
            guard let s = track.artURL?.replacingOccurrences(of: "http://", with: "https://"),
                  let url = URL(string: s) else { finishArt(key: key, image: nil); return }
            URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
                let img = data.flatMap { NSImage(data: $0) }
                self?.finishArt(key: key, image: img)
            }.resume()
        }
    }

    private static func musicArtwork() -> NSImage? {
        let path = NSTemporaryDirectory() + "dtb_art.bin"
        let script = """
        tell application "Music"
            try
                set theArt to raw data of artwork 1 of current track
                set f to open for access POSIX file "\(path)" with write permission
                set eof f to 0
                write theArt to f
                close access f
                return "ok"
            on error
                try
                    close access POSIX file "\(path)"
                end try
                return ""
            end try
        end tell
        """
        guard runOsascript(script) == "ok",
              let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return NSImage(data: data)
    }

    // MARK: Queries

    private static func queryPlayer(_ app: String, bundle: String) -> Track? {
        let extra = app == "Spotify" ? " & tab & (artwork url of current track)" : ""
        let script = """
        tell application "\(app)"
            try
                return (player state as string) & tab & (name of current track) & tab & (artist of current track)\(extra)
            on error
                return ""
            end try
        end tell
        """
        guard let s = runOsascript(script), !s.isEmpty else { return nil }
        let parts = s.components(separatedBy: "\t")
        guard parts.count >= 3, !parts[1].isEmpty else { return nil }
        return Track(title: parts[1], artist: parts[2],
                     playing: parts[0] == "playing",
                     artURL: parts.count > 3 ? parts[3] : nil,
                     source: Source(app: app, bundle: bundle))
    }

    private static func queryBrowser(_ b: (name: String, bundle: String, prop: String)) -> Track? {
        let script = """
        tell application "\(b.name)"
            try
                repeat with wi from 1 to count of windows
                    set us to URL of tabs of window wi
                    repeat with ti from 1 to count of us
                        set u to item ti of us
                        if u contains "youtube.com/watch" then
                            return (\(b.prop) of tab ti of window wi) & tab & u & tab & wi & tab & ti
                        end if
                    end repeat
                end repeat
            end try
            return ""
        end tell
        """
        guard let s = runOsascript(script), !s.isEmpty else { return nil }
        let parts = s.components(separatedBy: "\t")
        guard parts.count >= 4, let wi = Int(parts[2]), let ti = Int(parts[3]) else { return nil }
        let url = parts[1]
        let title = parts[0]
            .replacingOccurrences(of: "^\\(\\d+\\)\\s*", with: "", options: .regularExpression)
            .replacingOccurrences(of: " - YouTube Music", with: "")
            .replacingOccurrences(of: " - YouTube", with: "")
        guard !title.isEmpty else { return nil }

        var art: String?
        if let id = URLComponents(string: url)?.queryItems?.first(where: { $0.name == "v" })?.value {
            art = "https://i.ytimg.com/vi/\(id)/mqdefault.jpg"
        }
        return Track(title: title,
                     artist: url.contains("music.youtube.com") ? "YouTube Music" : "YouTube",
                     playing: true, artURL: art,
                     source: Source(app: b.name, bundle: b.bundle, windowIndex: wi, tabIndex: ti))
    }

    private static func runOsascript(_ script: String) -> String? {
        ScriptRunner.runSync(script)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
