import SwiftUI
import AppKit

/// Floating borderless Quick Look-style HUD window for instant Finder preview with real-time Metal 3D LUT.
@MainActor
public final class QuickLookHUDManager {
    public let controller = VideoPlayerController()
    public var onOpenInMainPlayer: ((URL, Double) -> Void)?

    private var panel: QuickLookFloatingPanel?
    private var localKeyMonitor: Any?
    private var previousFrontmostApp: NSRunningApplication?

    public var isVisible: Bool {
        panel?.isVisible ?? false
    }

    public init() {}

    public func show(url: URL) {
        if !isVisible,
           let front = NSWorkspace.shared.frontmostApplication,
           front.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousFrontmostApp = front
        }

        let targetPanel = ensurePanel()
        controller.open(url: url, autoPlay: true)

        // Resize cleanly to match video aspect ratio once loaded (or immediately using metadata width/height)
        resizePanel(targetPanel, for: controller.videoMetadata)

        targetPanel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        installKeyMonitor()
    }

    public func close(restorePreviousFocus: Bool = true) {
        removeKeyMonitor()
        controller.pause()
        controller.renderer?.clearFrame()
        panel?.orderOut(nil)

        let appToRestore = previousFrontmostApp
        previousFrontmostApp = nil

        if restorePreviousFocus, let appToRestore, !appToRestore.isTerminated {
            if #available(macOS 14.0, *) {
                NSApp.yieldActivation(to: appToRestore)
                appToRestore.activate()
            } else {
                appToRestore.activate(options: [.activateIgnoringOtherApps])
            }
        }
    }

    private func ensurePanel() -> QuickLookFloatingPanel {
        if let existing = panel {
            return existing
        }

        let initialRect = NSRect(x: 0, y: 0, width: 1080, height: 648)
        let newPanel = QuickLookFloatingPanel(
            contentRect: initialRect,
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.titleVisibility = .hidden
        newPanel.titlebarAppearsTransparent = true
        newPanel.isMovableByWindowBackground = true
        newPanel.isFloatingPanel = true
        newPanel.level = .floating
        newPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        newPanel.backgroundColor = NSColor(calibratedRed: 0.05, green: 0.05, blue: 0.06, alpha: 1.0)
        newPanel.isOpaque = false
        newPanel.hasShadow = true
        newPanel.minSize = NSSize(width: 560, height: 340)
        newPanel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        newPanel.standardWindowButton(.zoomButton)?.isHidden = true

        newPanel.onCloseRequested = { [weak self] in
            self?.close()
        }

        let rootView = QuickLookHUDView(
            controller: controller,
            onClose: { [weak self] in self?.close() },
            onOpenInMainPlayer: { [weak self] in
                guard let self, let url = self.controller.currentURL else { return }
                let time = self.controller.currentTime
                self.close(restorePreviousFocus: false)
                self.onOpenInMainPlayer?(url, time)
            }
        )
        newPanel.contentView = NSHostingView(rootView: rootView)
        newPanel.center()
        self.panel = newPanel
        return newPanel
    }

    private func resizePanel(_ panel: NSPanel, for meta: VideoLogMetadata) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let maxW = visible.width * 0.74
        let maxH = visible.height * 0.78

        let aspect: CGFloat
        if let w = meta.width, let h = meta.height, w > 0, h > 0 {
            aspect = CGFloat(w) / CGFloat(h)
        } else {
            aspect = 16.0 / 9.0
        }

        var targetW = maxW
        var targetH = targetW / aspect
        if targetH > maxH {
            targetH = maxH
            targetW = targetH * aspect
        }
        targetW = max(620, targetW)
        targetH = max(380, targetH)

        let originX = visible.midX - targetW / 2
        let originY = visible.midY - targetH / 2
        panel.setFrame(NSRect(x: originX, y: originY, width: targetW, height: targetH), display: true)
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, panel.isVisible, panel.isKeyWindow else {
                return event
            }

            switch event.keyCode {
            case 49, 53: // Space or Escape -> Close HUD (matches macOS Quick Look)
                self.close()
                return nil
            case 36: // Enter -> Open in Full Player
                if let url = self.controller.currentURL {
                    let time = self.controller.currentTime
                    self.close(restorePreviousFocus: false)
                    self.onOpenInMainPlayer?(url, time)
                }
                return nil
            case 123, 126: // Left / Up -> Previous video in folder
                self.controller.openPreviousVideo()
                return nil
            case 124, 125: // Right / Down -> Next video in folder
                self.controller.openNextVideo()
                return nil
            default:
                break
            }

            switch event.charactersIgnoringModifiers?.lowercased() {
            case "l":
                self.controller.toggleLUT()
                return nil
            case "s":
                self.controller.toggleSplitCompare()
                return nil
            case "p", "k":
                self.controller.togglePlayPause()
                return nil
            case ",":
                self.controller.stepFrame(forward: false)
                return nil
            case ".":
                self.controller.stepFrame(forward: true)
                return nil
            case "m":
                self.controller.isMuted.toggle()
                return nil
            default:
                return event
            }
        }
    }

    private func removeKeyMonitor() {
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyMonitor = nil
        }
    }
}

private final class QuickLookFloatingPanel: NSPanel {
    var onCloseRequested: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCloseRequested?()
    }

    override func close() {
        onCloseRequested?()
    }
}

private struct QuickLookHUDView: View {
    @ObservedObject var controller: VideoPlayerController
    var onClose: () -> Void
    var onOpenInMainPlayer: () -> Void

    @State private var isHovering: Bool = true
    @State private var isHoveringControls: Bool = false
    @State private var hoverHideTask: Task<Void, Never>?

    private let nikonYellow = Color(red: 1.0, green: 0.84, blue: 0.04)

    var body: some View {
        ZStack {
            Color(red: 0.04, green: 0.04, blue: 0.05)
                .ignoresSafeArea()

            MetalPlayerNSView(controller: controller)
                .ignoresSafeArea()

            if controller.splitCompareEnabled {
                VStack {
                    HStack {
                        Text(controller.videoMetadata.isLog ? "\(controller.videoMetadata.logProfile.shortBadge) 原片" : "原片")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.6), in: Capsule())
                        Spacer()
                        Text("LUT 还原")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(nikonYellow)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.6), in: Capsule())
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 52)
                    Spacer()
                }
                .allowsHitTesting(false)
            }

            VStack(spacing: 0) {
                // Top Quick Look Header
                HStack(spacing: 10) {
                    Spacer().frame(width: 24) // Leave room for traffic close button

                    Text(controller.currentURL?.lastPathComponent ?? "")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text(hudBadgeText)
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                        .foregroundStyle(controller.lutEnabled ? .black : .white.opacity(0.8))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(controller.lutEnabled ? nikonYellow : Color.white.opacity(0.16), in: Capsule())

                    if !controller.videoMetadata.compactSummary.isEmpty {
                        Text(controller.videoMetadata.compactSummary)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.65))
                            .lineLimit(1)
                    }

                    Spacer()

                    Button {
                        controller.toggleLUT()
                    } label: {
                        Text(controller.lutEnabled ? "原片对比 (L)" : "开启 LUT (L)")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        controller.toggleSplitCompare()
                    } label: {
                        Image(systemName: "rectangle.split.2x1")
                            .font(.system(size: 11))
                            .foregroundStyle(controller.splitCompareEnabled ? nikonYellow : .white.opacity(0.85))
                            .frame(width: 24, height: 24)
                            .background(Color.white.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("分屏对比 (S)")

                    Button {
                        onOpenInMainPlayer()
                    } label: {
                        Label("用完整播放器打开", systemImage: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("在完整播放器窗口打开 (Enter)")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(
                    LinearGradient(
                        colors: [Color.black.opacity(0.75), Color.black.opacity(0.0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )

                Spacer()

                // Bottom Quick Look Transport Bar
                HStack(spacing: 12) {
                    Button {
                        controller.togglePlayPause()
                    } label: {
                        Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 26, height: 26)
                            .background(nikonYellow, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("播放 / 暂停 (P)")

                    Text(formatTime(controller.currentTime))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 52, alignment: .trailing)

                    VideoScrubberView(
                        currentTime: controller.currentTime,
                        duration: controller.duration,
                        onScrubBegin: {
                            controller.beginScrubbing()
                        },
                        onScrubChange: { sec in
                            controller.scrub(to: sec)
                        },
                        onScrubEnd: { sec in
                            controller.endScrubbing(at: sec)
                        }
                    )
                    .frame(height: 20)

                    Text(formatTime(controller.duration))
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.65))
                        .frame(width: 52, alignment: .leading)

                    Menu {
                        ForEach([0.25, 0.5, 1.0, 1.5, 2.0] as [Float], id: \.self) { r in
                            Button(String(format: "%.2g×", r)) {
                                controller.playbackRate = r
                            }
                        }
                    } label: {
                        Text(String(format: "%.2g×", controller.playbackRate))
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                    .menuStyle(.borderlessButton)
                    .frame(width: 36)

                    Button {
                        controller.isMuted.toggle()
                    } label: {
                        Image(systemName: controller.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .buttonStyle(.plain)

                    Text("Space 关闭 · ←→ 切换")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.white.opacity(0.45))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.12), lineWidth: 0.7))
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
                .onHover { hovering in
                    isHoveringControls = hovering
                    if hovering {
                        hoverHideTask?.cancel()
                        withAnimation(.easeInOut(duration: 0.18)) {
                            isHovering = true
                        }
                    } else {
                        scheduleHide()
                    }
                }
                .opacity(shouldShowBottomBar ? 1 : 0)
                .animation(.easeInOut(duration: 0.18), value: shouldShowBottomBar)
            }
        }
        .preferredColorScheme(.dark)
        .onContinuousHover { phase in
            switch phase {
            case .active:
                revealTemporarily()
            case .ended:
                if !isHoveringControls {
                    scheduleHide()
                }
            }
        }
    }

    private var shouldShowBottomBar: Bool {
        isHovering || isHoveringControls || !controller.isPlaying || controller.isScrubbing
    }

    private func revealTemporarily() {
        if !isHovering {
            withAnimation(.easeInOut(duration: 0.18)) {
                isHovering = true
            }
        }
        if isHoveringControls {
            hoverHideTask?.cancel()
        } else {
            scheduleHide()
        }
    }

    private func scheduleHide() {
        hoverHideTask?.cancel()
        guard !isHoveringControls else { return }
        hoverHideTask = Task {
            try? await Task.sleep(nanoseconds: 2_200_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if controller.isPlaying && !controller.isScrubbing && !isHoveringControls {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        isHovering = false
                    }
                }
            }
        }
    }

    private var hudBadgeText: String {
        let profile = controller.videoMetadata.logProfile
        if profile.isLog {
            return controller.lutEnabled ? "\(profile.shortBadge) → REC.709" : "\(profile.shortBadge) 原片"
        }
        return controller.lutEnabled ? "LUT ON" : profile.shortBadge
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00.0" }
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        let tenths = Int((seconds - floor(seconds)) * 10)
        return String(format: "%02d:%02d.%d", mins, secs, tenths)
    }
}
