import SwiftUI
import AppKit
import UniformTypeIdentifiers

@main
public struct LogPlayerMain {
    public static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private let playerController = VideoPlayerController()
    private let quickLookHUD = QuickLookHUDManager()
    private let finderInterceptor = FinderQuickLookInterceptor()

    private var mainWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var statusMenu = NSMenu()

    public func applicationDidFinishLaunching(_ notification: Notification) {
        if CommandLine.arguments.contains("--diagnose-permissions") {
            finderInterceptor.refreshConfiguration()
            let d = finderInterceptor.currentDiagnostics()
            print("isAccessibilityTrusted=\(d.isAccessibilityTrusted)")
            print("isFinderAccessibilityTrusted=\(d.isFinderAccessibilityTrusted)")
            print("isAllAppsAccessibilityTrusted=\(d.isAllAppsAccessibilityTrusted)")
            print("isInputMonitoringGranted=\(d.isInputMonitoringGranted)")
            print("isPostEventGranted=\(d.isPostEventGranted)")
            print("isSpacebarTapActive=\(d.isSpacebarTapActive)")
            print("tapMode=\(d.tapModeDescription)")
            print("lastEventTrace=\(d.lastEventTrace)")
            NSApp.terminate(nil)
            return
        }

        setupMainMenu()
        setupStatusBarItem()
        setupFinderQuickLook()

        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.finderInterceptor.refreshConfiguration()
                self?.rebuildStatusBarMenu()
            }
        }

        // Check command line arguments for direct file opening (e.g. `LogPlayer Z8V_9418.MOV`)
        let cliArgs = CommandLine.arguments.dropFirst()
        var openedFromCLI = false
        for arg in cliArgs where !arg.hasPrefix("-") {
            let url = URL(fileURLWithPath: arg)
            if FileManager.default.fileExists(atPath: url.path) {
                openURL(url)
                openedFromCLI = true
                break
            }
        }

        if !openedFromCLI && mainWindow == nil {
            showMainWindow()
        }
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            openURL(url)
        }
    }

    public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showMainWindow()
        }
        return true
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return !AppSettings.shared.keepMenuBarRunning
    }

    public func applicationWillTerminate(_ notification: Notification) {
        finderInterceptor.stop()
        quickLookHUD.close(restorePreviousFocus: false)
        playerController.cleanup()
    }

    // MARK: - Open File Routing

    private func openURL(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        if ext == "cube" {
            if let desc = try? LUTLibrary.shared.importLUT(from: url) {
                playerController.selectLUT(desc)
                showMainWindow()
            }
            return
        }
        showMainWindow()
        playerController.open(url: url, autoPlay: true)
    }

    // MARK: - Main Player Window

    @objc private func showMainWindow() {
        if let existing = mainWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let contentView = PlayerWindowView(
            controller: playerController,
            onOpenSettings: { [weak self] in self?.showSettingsWindow() }
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 680),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "LogPlayer"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.backgroundColor = NSColor(calibratedRed: 0.04, green: 0.04, blue: 0.05, alpha: 1.0)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: contentView)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        self.mainWindow = window
    }

    public func windowWillClose(_ notification: Notification) {
        if let win = notification.object as? NSWindow, win === mainWindow {
            playerController.pause()
        }
    }

    // MARK: - Settings Window

    @objc private func showSettingsWindow() {
        if let existing = settingsWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let view = SettingsView(
            getDiagnostics: { [weak self] in
                self?.finderInterceptor.currentDiagnostics() ?? FinderPermissionDiagnostics(
                    isAccessibilityTrusted: false,
                    isFinderAccessibilityTrusted: false,
                    isAllAppsAccessibilityTrusted: false,
                    isInputMonitoringGranted: false,
                    isPostEventGranted: false,
                    isSpacebarTapActive: false,
                    tapModeDescription: "未激活",
                    lastEventTrace: "未初始化"
                )
            },
            onSettingsChanged: { [weak self] in
                self?.finderInterceptor.refreshConfiguration()
                self?.rebuildStatusBarMenu()
            },
            onRequestAccessibility: {
                FinderQuickLookInterceptor.requestAccessibilityPermission()
            },
            onRequestInputMonitoring: {
                FinderQuickLookInterceptor.requestInputMonitoringPermission()
            },
            onRelaunchApp: { [weak self] in
                self?.relaunchSelf()
            }
        )

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 520),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "LogPlayer 设置"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        self.settingsWindow = window
    }

    // MARK: - Finder Quick Look Setup

    private func setupFinderQuickLook() {
        quickLookHUD.onOpenInMainPlayer = { [weak self] url, seekTime in
            guard let self else { return }
            let orderedSiblings = self.quickLookHUD.controller.siblingVideos
            self.showMainWindow()
            self.playerController.open(
                url: url,
                autoPlay: true,
                customSiblings: orderedSiblings.isEmpty ? nil : orderedSiblings
            )
            if seekTime > 0.2 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    self.playerController.seek(to: seekTime)
                }
            }
        }

        finderInterceptor.isQuickLookVisible = { [weak self] in
            self?.quickLookHUD.isVisible ?? false
        }

        finderInterceptor.onOpenQuickLook = { [weak self] url in
            self?.quickLookHUD.show(url: url)
        }

        finderInterceptor.onUpdateQuickLookSilently = { [weak self] url in
            self?.quickLookHUD.updateSilently(url: url)
        }

        finderInterceptor.onCloseQuickLook = { [weak self] in
            self?.quickLookHUD.close()
        }

        finderInterceptor.refreshConfiguration()
    }

    // MARK: - Menu Bar Agent

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "film.stack", accessibilityDescription: "LogPlayer")
            button.image?.isTemplate = true
            button.toolTip = "LogPlayer（Finder 快速查看常驻）"
        }
        statusMenu.delegate = self
        item.menu = statusMenu
        self.statusItem = item
        rebuildStatusBarMenu()
    }

    public func menuWillOpen(_ menu: NSMenu) {
        if menu === statusMenu {
            finderInterceptor.refreshConfiguration()
            rebuildStatusBarMenu()
        }
    }

    private func rebuildStatusBarMenu() {
        let menu = statusMenu
        menu.removeAllItems()
        let settings = AppSettings.shared
        let diag = finderInterceptor.currentDiagnostics()

        let statusTitle: String
        if settings.finderSpacebarEnabled && diag.isReady {
            statusTitle = "Finder 空格 Log 预览：已启用（\(diag.tapModeDescription)）"
        } else if settings.finderSpacebarEnabled && !diag.isReady {
            statusTitle = "Finder 空格预览：需辅助功能与输入监控权限"
        } else {
            statusTitle = "Finder 空格预览：已关闭"
        }

        let header = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        let previewNow = NSMenuItem(title: "快速预览 Finder 当前选中视频 (⌥Space)", action: #selector(previewFinderSelectionNow), keyEquivalent: "")
        previewNow.target = self
        menu.addItem(previewNow)

        let openWindow = NSMenuItem(title: "打开 LogPlayer 主窗口", action: #selector(showMainWindow), keyEquivalent: "")
        openWindow.target = self
        menu.addItem(openWindow)

        let openFile = NSMenuItem(title: "打开视频文件...", action: #selector(openFileDialog), keyEquivalent: "o")
        openFile.target = self
        menu.addItem(openFile)

        menu.addItem(.separator())

        let toggleSpace = NSMenuItem(title: "启用 Finder 空格键智能接管", action: #selector(toggleFinderSpacebar), keyEquivalent: "")
        toggleSpace.target = self
        toggleSpace.state = settings.finderSpacebarEnabled ? .on : .off
        menu.addItem(toggleSpace)

        if !diag.isReady {
            let perm = NSMenuItem(title: "打开辅助功能权限设置...", action: #selector(requestAccessibility), keyEquivalent: "")
            perm.target = self
            menu.addItem(perm)

            let listenPerm = NSMenuItem(title: "打开输入监控权限设置...", action: #selector(requestInputMonitoring), keyEquivalent: "")
            listenPerm.target = self
            menu.addItem(listenPerm)
        }

        let prefs = NSMenuItem(title: "设置与 LUT 管理...", action: #selector(showSettingsWindow), keyEquivalent: ",")
        prefs.target = self
        menu.addItem(prefs)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "退出 LogPlayer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    @objc private func requestInputMonitoring() {
        FinderQuickLookInterceptor.requestInputMonitoringPermission()
    }

    private func relaunchSelf() {
        let bundleURL = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: bundleURL, configuration: config) { _, _ in
            Task { @MainActor in
                NSApp.terminate(nil)
            }
        }
    }

    @objc private func previewFinderSelectionNow() {
        if let snap = FinderSelectionMonitor.shared.querySelectionSync(useCacheIfFresh: false),
           snap.isVideo {
            quickLookHUD.show(url: snap.url)
        } else {
            let alert = NSAlert()
            alert.messageText = "未在 Finder 中选中视频文件"
            alert.informativeText = "请先在 Finder 中选中一个 .MOV 或 .MP4 视频文件，然后按空格（或 ⌥+Space）预览。"
            alert.runModal()
        }
    }

    @objc private func toggleFinderSpacebar() {
        AppSettings.shared.finderSpacebarEnabled.toggle()
        finderInterceptor.refreshConfiguration()
        rebuildStatusBarMenu()
    }

    @objc private func requestAccessibility() {
        FinderQuickLookInterceptor.requestAccessibilityPermission()
    }

    @objc private func openFileDialog() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.quickTimeMovie, .mpeg4Movie, .movie]
        if panel.runModal() == .OK, let url = panel.url {
            openURL(url)
        }
    }

    // MARK: - App Main Menu

    private func setupMainMenu() {
        let mainMenu = NSMenu()

        // App menu
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "关于 LogPlayer", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let prefsItem = NSMenuItem(title: "设置...", action: #selector(showSettingsWindow), keyEquivalent: ",")
        prefsItem.target = self
        appMenu.addItem(prefsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "隐藏 LogPlayer", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "退出 LogPlayer", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu

        // File menu
        let fileMenuItem = NSMenuItem()
        mainMenu.addItem(fileMenuItem)
        let fileMenu = NSMenu(title: "文件")
        let openItem = NSMenuItem(title: "打开视频...", action: #selector(openFileDialog), keyEquivalent: "o")
        openItem.target = self
        fileMenu.addItem(openItem)
        fileMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileMenuItem.submenu = fileMenu

        // Playback / LUT menu
        let playbackMenuItem = NSMenuItem()
        mainMenu.addItem(playbackMenuItem)
        let playbackMenu = NSMenu(title: "播放与色彩")
        let lutItem = NSMenuItem(title: "开关 3D LUT 还原", action: #selector(menuToggleLUT), keyEquivalent: "l")
        lutItem.target = self
        playbackMenu.addItem(lutItem)
        let splitItem = NSMenuItem(title: "左右分屏原片对比", action: #selector(menuToggleSplit), keyEquivalent: "s")
        splitItem.target = self
        playbackMenu.addItem(splitItem)
        playbackMenuItem.submenu = playbackMenu

        // Window menu
        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "窗口")
        windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "全屏", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        windowMenuItem.submenu = windowMenu

        NSApp.mainMenu = mainMenu
    }

    @objc private func menuToggleLUT() {
        playerController.toggleLUT()
    }

    @objc private func menuToggleSplit() {
        playerController.toggleSplitCompare()
    }
}
