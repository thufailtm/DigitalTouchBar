import Foundation

/// Runs AppleScript inside the app on one serial queue. Much faster than launching osascript every time,
/// and scripts are compiled once and reused.
enum ScriptRunner {
    private static let queue = DispatchQueue(label: "touchbar.applescript", qos: .userInteractive)
    private static var cache: [String: NSAppleScript] = [:]

    /// Blocks the calling thread until the script finishes. Never call from the main thread.
    static func runSync(_ source: String) -> String? {
        queue.sync { execute(source) }
    }

    /// Fire and forget.
    static func runAsync(_ source: String) {
        queue.async { _ = execute(source) }
    }

    private static func execute(_ source: String) -> String? {
        let wrapped = "with timeout of 3 seconds\n\(source)\nend timeout"
        let script: NSAppleScript
        if let cached = cache[wrapped] {
            script = cached
        } else {
            guard let s = NSAppleScript(source: wrapped) else { return nil }
            var compileError: NSDictionary?
            _ = s.compileAndReturnError(&compileError)
            cache[wrapped] = s
            script = s
        }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        return error == nil ? result.stringValue : nil
    }
}
