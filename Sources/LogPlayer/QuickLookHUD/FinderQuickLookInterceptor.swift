import Foundation
import AppKit
import Carbon
import ApplicationServices

/// Intercepts Spacebar in Finder for N-Log videos (via CGEventTap, requires Accessibility permission)
/// AND registers a global `Option + Space` hotkey (via Carbon, works even without Accessibility permission).
public final class FinderQuickLookInterceptor {
    public var onOpenQuickLook: ((URL) -> Void)?
    public var onCloseQuickLook: (() -> Void)?
    public var isQuickLookVisible: (() -> Bool)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var hotKeyRef: EventHotKeyRef?
    private var hotKeyHandlerRef: EventHandlerRef?

    public private(set) var isSpacebarTapActive: Bool = false

    private static var activeInstance: FinderQuickLookInterceptor?

    public init() {}

    deinit {
        stop()
    }

    @MainActor
    public func refreshConfiguration() {
        let settings = AppSettings.shared

        // 1. Spacebar CGEventTap
        if settings.finderSpacebarEnabled && AXIsProcessTrusted() {
            if !isSpacebarTapActive {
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
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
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
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { proxy, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let interceptor = Unmanaged<FinderQuickLookInterceptor>.fromOpaque(refcon).takeUnretainedValue()
                return interceptor.handleCGEvent(proxy: proxy, type: type, event: event)
            },
            userInfo: userInfo
        ) else {
            isSpacebarTapActive = false
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.eventTap = tap
        self.runLoopSource = source
        self.isSpacebarTapActive = true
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
        isSpacebarTapActive = false
    }

    private func handleCGEvent(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        // Passively warm Finder selection cache on mouse clicks so Spacebar feels instant
        if type == .leftMouseUp {
            if FinderSelectionMonitor.shared.isFinderFrontmost() {
                FinderSelectionMonitor.shared.refreshCacheAsync()
            }
            return Unmanaged.passUnretained(event)
        }

        guard type == .keyDown else {
            return Unmanaged.passUnretained(event)
        }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

        // Passively warm Finder selection cache on arrow navigation in Finder
        if [123, 124, 125, 126].contains(keyCode) && FinderSelectionMonitor.shared.isFinderFrontmost() {
            FinderSelectionMonitor.shared.refreshCacheAsync()
            return Unmanaged.passUnretained(event)
        }

        // Only inspect plain Spacebar (keyCode 49, no Cmd/Opt/Ctrl/Shift modifiers)
        guard keyCode == 49 else {
            return Unmanaged.passUnretained(event)
        }

        let disallowedModifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        if !event.flags.intersection(disallowedModifiers).isEmpty {
            return Unmanaged.passUnretained(event)
        }

        // If our Quick Look HUD is already open and Finder is frontmost (or HUD is visible),
        // pressing Spacebar closes it just like macOS native Quick Look.
        if isQuickLookVisible?() == true {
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
        if FinderSelectionMonitor.shared.isFocusedOnTextInput() {
            return Unmanaged.passUnretained(event)
        }

        // Check currently selected file in Finder
        guard let snap = FinderSelectionMonitor.shared.querySelectionSync(useCacheIfFresh: true),
              snap.isVideo else {
            // Non-video (image, PDF, folder, etc.): pass straight through to native macOS Quick Look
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
            // Non-Log video in logOnly mode: pass straight through to native macOS Quick Look
            return Unmanaged.passUnretained(event)
        }

        let targetURL = snap.url
        DispatchQueue.main.async { [weak self] in
            self?.onOpenQuickLook?(targetURL)
        }
        return nil // Consume Spacebar so native Quick Look doesn't also open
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
