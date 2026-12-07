import AppKit
import SwiftUI
import ServiceManagement

/// Never takes focus, so clicking a button doesn't pull you out of the app you're typing in.
final class BarPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private func makePanel<V: View>(_ view: V) -> BarPanel {
    let host = NSHostingView(rootView: view)
    let panel = BarPanel(
        contentRect: NSRect(origin: .zero, size: host.fittingSize),
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered, defer: false)
    panel.contentView = host
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.level = .floating
    panel.hidesOnDeactivate = false
    panel.isMovable = false
    panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    return panel
}

final class Controller: NSObject, NSMenuDelegate {
    private let nowPlaying = NowPlaying()
    private var barModel = BarModel()
    private let volume = SliderModel(read: { Double(SystemVolume.get()) },
                                     write: { SystemVolume.set(Float($0)) })
    private let brightness = SliderModel(read: SystemBrightness.get,
                                         write: SystemBrightness.set)

    // From config.json
    private var segments: [Segment] = []
    private var hideAfterPress = true
    private var hideDelay = 0.1
    private var configStamp: Date?
    private var accent = Color.purple
    private var airdropMode = "Contacts Only"
    private let systemState = SystemState()

    private var bar: BarPanel!
    private var revealed = false          // cursor summoned the bar
    private var pinned = false            // pinned open from the menu bar item
    private var suppressed = false        // just pressed a button; wait for the cursor to leave the edge
    private var fullscreen = false
    private var hideDeadline: Date?
    private var hideWork: DispatchWorkItem?
    private var currentScreen: NSScreen?
    private var tickCount = 0
    private var timer: Timer?
    private var statusItem: NSStatusItem?
    private var loginItem: NSMenuItem?

    private var barWanted: Bool { (revealed || pinned) && !fullscreen }

    func start() {
        setupStatusItem()
        ConfigStore.ensureExists()
        loadConfig(userInitiated: false)
        setupLoginItem()
        systemState.startPowerNotifications()
        let t = Timer(timeInterval: 0.04, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main) { [weak self] _ in self?.refresh() }
    }

    // MARK: Config

    private func loadConfig(userInitiated: Bool) {
        configStamp = ConfigStore.modificationDate()
        do {
            apply(try ConfigStore.load())
        } catch {
            if bar == nil, let fallback = try? ConfigStore.parse(ConfigStore.defaultData) {
                apply(fallback)   // first launch with a broken file: still show something
            }
            if userInitiated || bar == nil {
                showError("Couldn't read config.json",
                          "\(error.localizedDescription)\n\nKeeping the previous layout.")
            }
        }
    }

    private func apply(_ layout: Layout) {
        segments = layout.segments
        accent = Color(nsColor: layout.accent)
        airdropMode = layout.airdropMode
        hideAfterPress = layout.hideAfterPress
        hideDelay = layout.hideDelay
        rebuildBar()
    }

    private func rebuildBar() {
        bar?.orderOut(nil)
        barModel = BarModel()
        bar = makePanel(
            BarView(segments: segments, model: barModel, nowPlaying: nowPlaying,
                    volume: volume, brightness: brightness, state: systemState, accent: accent,
                    onPress: { [weak self] item in self?.press(item) },
                    onOpenNowPlaying: { [weak self] in self?.openNowPlaying() }))
        nowPlaying.refresh()
        volume.sync()
        brightness.sync()
        systemState.sync()
        refresh()
    }

    private func showError(_ title: String, _ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.runModal()
    }

    // MARK: Actions

    private func press(_ item: BarItem) {
        // Spotify / Music are controlled directly; browsers fall back to the media keys
        var handled = false
        if case .mediaKey(let k) = item.action {
            handled = nowPlaying.control(k)
        } else if case .airDrop = item.action {
            handled = true
            if NSEvent.modifierFlags.contains(.option) {
                startAirDrop()   // Option-click: open the AirDrop window
            } else {
                let target = !systemState.airDropOn   // flip right away, confirmed by the next sync
                systemState.airDropOn = target
                AirDrop.set(on: target, mode: airdropMode)
            }
        }
        if !handled { runAction(item.action) }
        if item.isPlayPause { nowPlaying.togglePlayingOptimistically() }   // icon flips instantly
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in self?.systemState.sync() }
        if item.keepsOpen || !hideAfterPress {
            hideDeadline = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in
                self?.nowPlaying.refresh()
            }
        } else if !pinned {
            hideNow()
        }
    }

    private func openNowPlaying() {
        nowPlaying.openSource()
        if hideAfterPress && !pinned { hideNow() }
    }

    private func hideNow() {
        revealed = false
        suppressed = true
        hideDeadline = nil
        refresh()
    }

    // MARK: Cursor tracking (20 times a second)

    private func tick() {
        tickCount += 1
        if tickCount % 16 == 0 {
            let fs = isFullscreen()
            if fs != fullscreen {
                fullscreen = fs
                if fs { revealed = false }
                refresh()
            }
        }
        if tickCount % 12 == 0, barWanted { systemState.syncBattery() }
        if tickCount % 20 == 0,
           let m = ConfigStore.modificationDate(), m != configStamp {
            loadConfig(userInitiated: false)   // picked up an edit to config.json
        }
        if tickCount % 40 == 0, barWanted {
            nowPlaying.refresh()
            volume.sync()
            brightness.sync()
            systemState.sync()
        }
        guard !fullscreen else { return }
        updateHover()
    }

    private func updateHover() {
        let loc = NSEvent.mouseLocation
        let barW = bar.frame.width

        var atEdge = false
        var edgeScreen: NSScreen?
        if let scr = NSScreen.screens.first(where: { NSMouseInRect(loc, $0.frame, false) }) {
            atEdge = loc.y <= scr.frame.minY + 2 && abs(loc.x - scr.visibleFrame.midX) <= barW / 2
            edgeScreen = scr
        }

        if revealed {
            guard let scr = currentScreen else { return }
            let region = NSRect(x: bar.frame.minX, y: scr.frame.minY,
                                width: bar.frame.width,
                                height: max(0, bar.frame.maxY - 14 - scr.frame.minY))
            // Never hide while the mouse button is held (e.g. dragging a slider)
            if region.contains(loc) || pinned || NSEvent.pressedMouseButtons != 0 {
                hideDeadline = nil
            } else if let d = hideDeadline {
                if Date() > d { revealed = false; hideDeadline = nil; refresh() }
            } else {
                hideDeadline = Date().addingTimeInterval(hideDelay)
            }
        } else {
            if suppressed && !atEdge { suppressed = false }
            if atEdge && !suppressed {
                currentScreen = edgeScreen
                revealed = true
                nowPlaying.refresh()
                volume.sync()
                brightness.sync()
                systemState.sync()
                refresh()
            }
        }
    }

    // MARK: Show / hide (the animation itself lives in SwiftUI, see BarView)

    private func place() {
        guard let screen = currentScreen ?? NSScreen.main else { return }
        let area = screen.visibleFrame   // respects the left-side Dock
        bar.setFrameOrigin(NSPoint(x: area.midX - bar.frame.width / 2, y: area.minY + 2))
    }

    private func refresh() {
        hideWork?.cancel()
        guard let bar = bar else { return }
        if barWanted {
            place()
            bar.ignoresMouseEvents = false
            bar.orderFrontRegardless()
            let model = barModel
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                guard let self, self.barWanted else { return }
                model.shown = true
            }
        } else {
            barModel.shown = false
            bar.ignoresMouseEvents = true
            let work = DispatchWorkItem { [weak self] in
                guard let self, !self.barWanted else { return }
                self.bar.orderOut(nil)
            }
            hideWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
        }
    }

    /// True when another app has a window covering the whole screen (fullscreen apps, games, video).
    private func isFullscreen() -> Bool {
        guard let screen = NSScreen.main,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        for w in list {
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value != me,
                  let dict = w[kCGWindowBounds as String] as? NSDictionary,
                  let b = CGRect(dictionaryRepresentation: dict) else { continue }
            if b.width >= screen.frame.width - 1 && b.height >= screen.frame.height - 1 { return true }
        }
        return false
    }

    // MARK: Menu bar item

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "rectangle.bottomthird.inset.filled",
                                     accessibilityDescription: "Touch Bar")
        let menu = NSMenu()
        menu.delegate = self

        func add(_ title: String, _ sel: Selector, key: String = "") -> NSMenuItem {
            let mi = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            mi.target = self
            menu.addItem(mi)
            return mi
        }
        _ = add("Pin / Unpin Bar", #selector(togglePin))
        menu.addItem(.separator())
        _ = add("Edit Config…", #selector(editConfig))
        _ = add("Reload Config", #selector(reloadConfig))
        _ = add("Reset Config to Default", #selector(resetConfig))
        menu.addItem(.separator())
        loginItem = add("Launch at Login", #selector(toggleLogin))
        menu.addItem(.separator())
        _ = add("Quit", #selector(quitApp), key: "q")

        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        loginItem?.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    @objc private func togglePin() {
        pinned.toggle()
        if pinned {
            currentScreen = NSScreen.main
            nowPlaying.refresh()
            volume.sync()
            brightness.sync()
            systemState.sync()
        }
        refresh()
    }

    @objc private func editConfig() {
        ConfigStore.ensureExists()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-t", ConfigStore.fileURL.path]   // opens in your default text editor
        try? p.run()
    }

    @objc private func reloadConfig() { loadConfig(userInitiated: true) }

    @objc private func resetConfig() {
        ConfigStore.reset()   // your old file is kept as config.backup.json
        loadConfig(userInitiated: true)
    }

    // MARK: Launch at login

    private func setupLoginItem() {
        guard Bundle.main.bundlePath.hasSuffix(".app") else { return }
        let key = "didAutoEnableLoginItem"
        if !UserDefaults.standard.bool(forKey: key) {
            UserDefaults.standard.set(true, forKey: key)
            try? SMAppService.mainApp.register()
        }
    }

    @objc private func toggleLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            showError("Couldn't change Launch at Login",
                      "\(error.localizedDescription)\n\nYou can also add DigitalTouchBar.app in System Settings > General > Login Items.")
        }
    }

    @objc private func quitApp() { NSApp.terminate(nil) }
}
