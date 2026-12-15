import Foundation
import AppKit
import ApplicationServices

public struct FinderSelectionSnapshot: Sendable {
    public let url: URL
    public let isVideo: Bool
    public let isLog: Bool
    public let logProfile: LogProfile
    public let timestamp: Date
}

/// Reads the currently selected item in Finder and detects whether Finder is currently
/// editing a text field (renaming a file, search bar, etc.) so Spacebar interception never interferes with typing.
public final class FinderSelectionMonitor {
    public static let shared = FinderSelectionMonitor()

    private let lock = NSLock()
    private var cachedSnapshot: FinderSelectionSnapshot?
    private let bgQueue = DispatchQueue(label: "com.charlie.LogPlayer.finderSelection", qos: .userInteractive)

    // Pre-compiled AppleScript source for fast repeated execution
    private let scriptSource = """
    tell application "Finder"
        try
            set sel to selection as alias list
            if (count of sel) > 0 then
                return POSIX path of (item 1 of sel)
            end if
        end try
        return ""
    end tell
    """

    private var compiledScript: NSAppleScript?

    private init() {
        let script = NSAppleScript(source: scriptSource)
        var err: NSDictionary?
        script?.compileAndReturnError(&err)
        self.compiledScript = script
    }

    /// Returns true if Finder is the active frontmost application.
    public func isFinderFrontmost() -> Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
    }

    /// Checks via Accessibility API whether focus is inside a text input (renaming, search box, etc.).
    public func isFocusedOnTextInput() -> Bool {
        let systemWide = AXUIElementCreateSystemWide()
        var focusedObj: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedObj)
        guard err == .success, let focused = focusedObj else {
            return false
        }

        // Safely cast CFTypeRef to AXUIElement
        let axElement = focused as! AXUIElement
        var roleObj: CFTypeRef?
        let roleErr = AXUIElementCopyAttributeValue(axElement, kAXRoleAttribute as CFString, &roleObj)
        guard roleErr == .success, let role = roleObj as? String else {
            return false
        }

        let textRoles: Set<String> = [
            kAXTextFieldRole as String,
            kAXTextAreaRole as String,
            kAXComboBoxRole as String,
            "AXSearchField"
        ]
        if textRoles.contains(role) {
            return true
        }

        // Also check subrole (e.g. AXSearchField subrole on AXTextField)
        var subroleObj: CFTypeRef?
        if AXUIElementCopyAttributeValue(axElement, kAXSubroleAttribute as CFString, &subroleObj) == .success,
           let subrole = subroleObj as? String,
           subrole == "AXSearchField" {
            return true
        }

        return false
    }

    /// Warms the selection cache asynchronously (called on mouse clicks / arrow navigation in Finder).
    public func refreshCacheAsync() {
        bgQueue.async { [weak self] in
            guard let self else { return }
            _ = self.querySelectionSync(useCacheIfFresh: false)
        }
    }

    /// Queries Finder's currently selected file URL and runs fast (<1ms) N-Log detection.
    /// Uses the warm cache if updated very recently (< 0.45s) to keep CGEventTap latency near zero.
    public func querySelectionSync(useCacheIfFresh: Bool = true) -> FinderSelectionSnapshot? {
        if useCacheIfFresh {
            lock.lock()
            let cached = cachedSnapshot
            lock.unlock()
            if let cached, Date().timeIntervalSince(cached.timestamp) < 0.45 {
                return cached
            }
        }

        guard let url = fetchFinderSelectedURL() else {
            lock.lock()
            cachedSnapshot = nil
            lock.unlock()
            return nil
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            lock.lock()
            cachedSnapshot = nil
            lock.unlock()
            return nil
        }

        let ext = url.pathExtension.lowercased()
        let isVideo = VideoPlayerController.supportedVideoExtensions.contains(ext)
        let meta = isVideo ? LogMetadataParser.inspect(url: url) : VideoLogMetadata()

        let snap = FinderSelectionSnapshot(
            url: url,
            isVideo: isVideo,
            isLog: meta.isLog,
            logProfile: meta.logProfile,
            timestamp: Date()
        )
        lock.lock()
        cachedSnapshot = snap
        lock.unlock()
        return snap
    }

    private func fetchFinderSelectedURL() -> URL? {
        // Execute AppleScript cleanly on a synchronized lock since NSAppleScript is not re-entrant.
        lock.lock()
        defer { lock.unlock() }

        let script: NSAppleScript
        if let existing = compiledScript {
            script = existing
        } else if let created = NSAppleScript(source: scriptSource) {
            compiledScript = created
            script = created
        } else {
            return nil
        }

        var errorInfo: NSDictionary?
        let descriptor = script.executeAndReturnError(&errorInfo)
        guard errorInfo == nil, let path = descriptor.stringValue, !path.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: path)
    }
}
