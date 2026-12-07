import AppKit
import ApplicationServices

let app = NSApplication.shared
app.setActivationPolicy(.accessory)   // no Dock icon

// Needed so we can send media keys and shortcuts
let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
_ = AXIsProcessTrustedWithOptions(opts)

let controller = Controller()
controller.start()
app.run()
