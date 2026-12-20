import Foundation
import AppKit
import Carbon
import ApplicationServices
import Darwin

public struct FinderPermissionDiagnostics: Equatable, Sendable {
    public let isAccessibilityTrusted: Bool
    public let isFinderAccessibilityTrusted: Bool
    public let isAllAppsAccessibilityTrusted: Bool
    public let isInputMonitoringGranted: Bool
    public let isPostEventGranted: Bool
    public let isSpacebarTapActive: Bool
    public let tapModeDescription: String
    public let lastEventTrace: String

    /// True when the Spacebar EventTap is actually created and enabled by macOS.
    public var isReady: Bool { isSpacebarTapActive }
}

/// Intercepts Spacebar in Finder for Log videos via CGEventTap (supporting both global session tap
/// and macOS 27.3+ Finder-PID targeted tap fallback) AND registers a global `Option + Space` hotkey
/// via Carbon (which works even without Accessibility / Input Monitoring permissions).
public final class FinderQuickLookInterceptor {
    public var onOpenQuickLook: ((URL) -> Void)?
    public var onUpdateQuickLookSilently: ((URL) -> Void)?
    public var onCloseQuickLook: (() -> Void)?
    public var isQuickLookVisible: (() -> Bool)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var tappedFinderPID: pid_t?
    private var tapModeDescription: String = "未启动"
    private var lastEventTrace: String = "尚未收到 Finder 空格键事件"

    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyHandlerRef: EventHandlerRef?
    private var workspaceObserver: NSObjectProtocol?

    public private(set) var isSpacebarTapActive: Bool = false

    private static var activeInstance: FinderQuickLookInterceptor?

    public init() {
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier == "com.apple.finder" else {
                return
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                // Re-attach if we were using Finder-PID targeted tap and Finder relaunched
                if self.tappedFinderPID != nil {
                    self.stopEventTap()
                    self.refreshConfiguration()
                }
            }
        }
    }

    deinit {
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
        }
        stop()
    }

    // MARK: - macOS 27.3+ Dynamic Symbol Helpers (backward-compatible with Xcode 15–27)

    private static func loadCFStringSymbol(_ name: String) -> CFString? {
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { // RTLD_DEFAULT
            return nil
        }
        let ptr = sym.assumingMemoryBound(to: CFString?.self)
        return ptr.pointee
    }

    public static func isAccessibilityTrustedForFinder() -> Bool {
        if let targetKey = loadCFStringSymbol("kAXTrustedCheckOptionTargetBundleIdentifier") {
            let opts = [targetKey as String: "com.apple.finder" as CFString] as CFDictionary
            if AXIsProcessTrustedWithOptions(opts) {
                return true
            }
        }
        return AXIsProcessTrusted()
    }

    public static func isAccessibilityTrustedForAllApps() -> Bool {
        if let targetKey = loadCFStringSymbol("kAXTrustedCheckOptionTargetBundleIdentifier"),
           let allAppsVal = loadCFStringSymbol("kAXTrustedCheckTargetAllApplications") {
            let opts = [targetKey as String: allAppsVal] as CFDictionary
            return AXIsProcessTrustedWithOptions(opts)
        }
        return AXIsProcessTrusted()
    }

    public func currentDiagnostics() -> FinderPermissionDiagnostics {
        let tapAlive: Bool
        if let tap = eventTap {
            tapAlive = CGEvent.tapIsEnabled(tap: tap)
        } else {
            tapAlive = false
        }
        isSpacebarTapActive = tapAlive

        return FinderPermissionDiagnostics(
            isAccessibilityTrusted: AXIsProcessTrusted(),
            isFinderAccessibilityTrusted: Self.isAccessibilityTrustedForFinder(),
            isAllAppsAccessibilityTrusted: Self.isAccessibilityTrustedForAllApps(),
            isInputMonitoringGranted: CGPreflightListenEventAccess(),
            isPostEventGranted: CGPreflightPostEventAccess(),
            isSpacebarTapActive: tapAlive,
            tapModeDescription: tapAlive ? tapModeDescription : "未激活",
            lastEventTrace: lastEventTrace
        )
    }

    @MainActor
    public func refreshConfiguration() {
        let settings = AppSettings.shared

        // 1. Spacebar CGEventTap: attempt creation directly without gating solely on legacy AXIsProcessTrusted(),
        //    so macOS 27.3 fine-grained Finder permissions and Input Monitoring work seamlessly.
        if settings.finderSpacebarEnabled {
            if let tap = eventTap, CGEvent.tapIsEnabled(tap: tap) {
                isSpacebarTapActive = true
            } else {
                stopEventTap()
                startEventTap()
            }
        } else {
            stopEventTap()
        }

        // 2. Option + Space Carbon Global Hotkey
        if settings.optionSpaceHotkeyEnabled {
            registerOptionSpaceHotKey()
        } else {
            unregisterOptionSpaceHotKey()
        }
    }

    public func stop() {
        stopEventTap()
        unregisterOptionSpaceHotKey()
    }

    public static func requestAccessibilityPermission() {
        // Request full Accessibility access (macOS 27.3 uses kAXTrustedCheckTargetAllApplications when available)
        var options: [String: Any] = [
            kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true
        ]
        if let targetKey = loadCFStringSymbol("kAXTrustedCheckOptionTargetBundleIdentifier"),
           let allAppsVal = loadCFStringSymbol("kAXTrustedCheckTargetAllApplications") {
            options[targetKey as String] = allAppsVal
        }
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)

        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    public static func requestInputMonitoringPermission() {
        _ = CGRequestListenEventAccess()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - CGEventTap (Finder Spacebar)

    private func startEventTap() {
        guard eventTap == nil else { return }

        let mask: CGEventMask =
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.leftMouseUp.rawValue)

        let userInfo = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { proxy, type, event, refcon -> Unmanaged<CGEvent>? in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let interceptor = Unmanaged<FinderQuickLookInterceptor>.fromOpaque(refcon).takeUnretainedValue()
            return interceptor.handleCGEvent(proxy: proxy, type: type, event: event)
        }

        // On macOS 27.3+ when user granted per-app Finder permission (global PostEvent denied,
        // per-target Finder allowed), prefer Finder-PID targeted tap FIRST so WindowServer permits
        // active event filtering (swallowing Spacebar) for Finder!
        let hasGlobalPostEvent = CGPreflightPostEventAccess()

        if !hasGlobalPostEvent {
            if let finderPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier,
               let pidTap = CGEvent.tapCreateForPid(
                   pid: finderPID,
                   place: .headInsertEventTap,
                   options: .defaultTap,
                   eventsOfInterest: mask,
                   callback: callback,
                   userInfo: userInfo
               ) {
                attachTap(pidTap, finderPID: finderPID, mode: "访达进程监听 (macOS 27.3 细粒度)")
                return
            }
        }

        // Session-wide EventTap (works when full Accessibility / PostEvent is granted)
        if let sessionTap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: userInfo
        ) {
            let mode = hasGlobalPostEvent ? "全局会话监听" : "全局会话监听 (PostEvent 受限)"
            attachTap(sessionTap, finderPID: nil, mode: mode)
            return
        }

        // Final fallback: Finder-PID targeted EventTap
        if let finderPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier,
           let pidTap = CGEvent.tapCreateForPid(
               pid: finderPID,
               place: .headInsertEventTap,
               options: .defaultTap,
               eventsOfInterest: mask,
               callback: callback,
               userInfo: userInfo
           ) {
            attachTap(pidTap, finderPID: finderPID, mode: "访达进程监听 (macOS 27.3 细粒度)")
            return
        }

        isSpacebarTapActive = false
        tapModeDescription = "未激活"
    }

    private func attachTap(_ tap: CFMachPort, finderPID: pid_t?, mode: String) {
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.eventTap = tap
        self.runLoopSource = source
        self.tappedFinderPID = finderPID
        self.tapModeDescription = mode
        self.isSpacebarTapActive = CGEvent.tapIsEnabled(tap: tap)
    }

    private func stopEventTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
        tappedFinderPID = nil
        tapModeDescription = "未激活"
        isSpacebarTapActive = false
    }

    private func handleCGEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        // Invalidate cache on mouse-up / arrow keys so we never return a pre-navigation stale file.
        // If our Quick Look HUD is open while user interacts directly with Finder, live-follow Finder's new selection!
        if type == .leftMouseUp {
            if FinderSelectionMonitor.shared.isFinderFrontmost() {
                FinderSelectionMonitor.shared.invalidateCache()
                if isQuickLookVisible?() == true {
                    scheduleLiveFollowFinderSelection()
                }
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

        if [123, 124, 125, 126].contains(keyCode) && FinderSelectionMonitor.shared.isFinderFrontmost() {
            FinderSelectionMonitor.shared.invalidateCache()
            if isQuickLookVisible?() == true {
                scheduleLiveFollowFinderSelection()
            }
            return Unmanaged.passUnretained(event)
        }

        // Only inspect plain Spacebar (keyCode 49, no Cmd/Opt/Ctrl/Shift modifiers)
        guard keyCode == 49 else {
            return Unmanaged.passUnretained(event)
        }

        // Ignore Spacebar key-repeat so holding Space slightly never flickers HUD open/closed
        if event.getIntegerValueField(.keyboardEventAutorepeat) != 0 {
            if isQuickLookVisible?() == true || FinderSelectionMonitor.shared.isFinderFrontmost() {
                return nil
            }
            return Unmanaged.passUnretained(event)
        }

        let disallowedModifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        if !event.flags.intersection(disallowedModifiers).isEmpty {
            return Unmanaged.passUnretained(event)
        }

        // If our Quick Look HUD is already open, pressing Spacebar closes it just like macOS native Quick Look.
        if isQuickLookVisible?() == true {
            recordTrace("收到空格 → 关闭悬浮预览窗")
            DispatchQueue.main.async { [weak self] in
                self?.onCloseQuickLook?()
            }
            return nil
        }

        // Only intercept when Finder is the active frontmost app
        guard FinderSelectionMonitor.shared.isFinderFrontmost() else {
            return Unmanaged.passUnretained(event)
        }

        // Never intercept if user is renaming a file or typing in Finder's search box
        if let textRole = FinderSelectionMonitor.shared.focusedTextInputRole() {
            recordTrace("放行：焦点在文本输入框 (\(textRole))")
            return Unmanaged.passUnretained(event)
        }

        // Always query Finder's live selection directly on Spacebar (<2ms via AXUIElement)
        // so fast arrow-down + Spacebar sequences never hit a stale cached file.
        guard let snap = FinderSelectionMonitor.shared.querySelectionSync(useCacheIfFresh: false) else {
            let reason = FinderSelectionMonitor.shared.lastErrorDescription() ?? "未读取到选中文件"
            recordTrace("放行：\(reason)")
            return Unmanaged.passUnretained(event)
        }

        guard snap.isVideo else {
            recordTrace("放行：选中非视频文件 \(snap.url.lastPathComponent) [\(snap.source)]")
            return Unmanaged.passUnretained(event)
        }

        let scopeRaw = UserDefaults.standard.string(forKey: "finderSpacebarScope") ?? FinderSpacebarScope.logOnly.rawValue
        let scope: FinderSpacebarScope = (scopeRaw == "nlogOnly")
            ? .logOnly
            : (FinderSpacebarScope(rawValue: scopeRaw) ?? .logOnly)

        let shouldIntercept: Bool
        switch scope {
        case .logOnly:
            shouldIntercept = snap.isLog
        case .allVideos:
            shouldIntercept = snap.isVideo
        }

        guard shouldIntercept else {
            recordTrace("放行：\(snap.url.lastPathComponent) 识别为非 Log (\(snap.logProfile.displayName))")
            return Unmanaged.passUnretained(event)
        }

        recordTrace("拦截成功 → \(snap.url.lastPathComponent) (\(snap.logProfile.displayName)) [\(snap.source)]")
        let targetURL = snap.url
        DispatchQueue.main.async { [weak self] in
            self?.onOpenQuickLook?(targetURL)
        }
        return nil
    }

    private func scheduleLiveFollowFinderSelection() {
        // Wait briefly so Finder finishes applying the click / arrow-key selection change
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            guard let self, self.isQuickLookVisible?() == true,
                  FinderSelectionMonitor.shared.isFinderFrontmost() else { return }

            guard let snap = FinderSelectionMonitor.shared.querySelectionSync(useCacheIfFresh: false),
                  snap.isVideo else {
                // User selected a non-video (photo/folder) in Finder -> dismiss HUD cleanly
                self.onCloseQuickLook?()
                return
            }

            let scopeRaw = UserDefaults.standard.string(forKey: "finderSpacebarScope") ?? FinderSpacebarScope.logOnly.rawValue
            let scope: FinderSpacebarScope = (scopeRaw == "nlogOnly")
                ? .logOnly
                : (FinderSpacebarScope(rawValue: scopeRaw) ?? .logOnly)

            let matches = (scope == .allVideos) ? snap.isVideo : snap.isLog
            if matches {
                self.onUpdateQuickLookSilently?(snap.url)
            } else {
                self.onCloseQuickLook?()
            }
        }
    }

    private func recordTrace(_ msg: String) {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        lastEventTrace = "[\(df.string(from: Date()))] \(msg)"
    }

    // MARK: - Carbon Global Hotkey (Option + Space)

    private func registerOptionSpaceHotKey() {
        guard hotKeyRef == nil else { return }
        FinderQuickLookInterceptor.activeInstance = self

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, _ -> OSStatus in
                FinderQuickLookInterceptor.activeInstance?.handleOptionSpaceHotkey()
                return noErr
            },
            1,
            &eventSpec,
            nil,
            &hotKeyHandlerRef
        )

        let hotKeyID = EventHotKeyID(signature: OSType(0x4E4C4F47), id: 1) // 'NLOG'
        RegisterEventHotKey(
            UInt32(kVK_Space),
            UInt32(optionKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }

    private func unregisterOptionSpaceHotKey() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        if let handler = hotKeyHandlerRef {
            RemoveEventHandler(handler)
            hotKeyHandlerRef = nil
        }
    }

    private func handleOptionSpaceHotkey() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.isQuickLookVisible?() == true {
                self.onCloseQuickLook?()
                return
            }
            if let snap = FinderSelectionMonitor.shared.querySelectionSync(useCacheIfFresh: false),
               snap.isVideo {
                self.onOpenQuickLook?(snap.url)
            } else {
                NSSound.beep()
            }
        }
    }
}
