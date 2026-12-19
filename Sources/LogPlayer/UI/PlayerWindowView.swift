import SwiftUI
import AppKit
import UniformTypeIdentifiers

public struct PlayerWindowView: View {
    @ObservedObject public var controller: VideoPlayerController
    @ObservedObject private var lutLibrary = LUTLibrary.shared
    @ObservedObject private var settings = AppSettings.shared

    @State private var showInspector: Bool = false
    @State private var isHovering: Bool = true
    @State private var isHoveringControls: Bool = false
    @State private var hoverHideTask: Task<Void, Never>?
    @State private var importError: String?

    public var onOpenSettings: () -> Void

    private let nikonYellow = Color(red: 1.0, green: 0.84, blue: 0.04)

    public init(controller: VideoPlayerController, onOpenSettings: @escaping () -> Void) {
        self.controller = controller
        self.onOpenSettings = onOpenSettings
    }

    public var body: some View {
        ZStack {
            Color(red: 0.04, green: 0.04, blue: 0.05)
                .ignoresSafeArea()

            if controller.currentURL != nil {
                // Full-bleed Metal Video Canvas
                MetalPlayerNSView(
                    controller: controller,
                    onDropURLs: handleDroppedURLs,
                    onDoubleClick: toggleFullscreen
                )
                .ignoresSafeArea()

                // Split-screen Before / After Labels
                if controller.splitCompareEnabled {
                    splitCompareLabels
                }

                // Error overlay if decoding fails
                if let err = controller.errorMessage {
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 30))
                            .foregroundStyle(nikonYellow)
                        Text(err)
                            .font(.system(size: 13))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                    }
                    .padding(20)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }

                // Top & Bottom Floating Chrome
                VStack(spacing: 0) {
                    topBar
                        .onHover { hovering in
                            updateControlsHover(hovering)
                        }
                        .opacity(shouldShowChrome ? 1 : 0)
                        .animation(.easeInOut(duration: 0.2), value: shouldShowChrome)

                    Spacer()

                    bottomControlBar
                        .onHover { hovering in
                            updateControlsHover(hovering)
                        }
                        .opacity(shouldShowChrome ? 1 : 0)
                        .animation(.easeInOut(duration: 0.2), value: shouldShowChrome)
                }

                // Optional Inspector Side Panel
                if showInspector {
                    HStack {
                        Spacer()
                        InspectorOverlayView(controller: controller, onImportLUT: openLUTPicker)
                            .padding(.top, 56)
                            .padding(.bottom, 92)
                            .padding(.trailing, 14)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                            .shadow(color: .black.opacity(0.45), radius: 18, y: 8)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
            } else {
                emptyStateView
            }
        }
        .preferredColorScheme(.dark)
        .frame(minWidth: 780, minHeight: 480)
        .onContinuousHover { phase in
            guard controller.currentURL != nil else { return }
            switch phase {
            case .active:
                revealControlsTemporarily()
            case .ended:
                if !isHoveringControls {
                    scheduleControlsHide()
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            loadDroppedProviders(providers)
            return true
        }
        .alert("导入 LUT 失败", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(importError ?? "")
        }
        .background(KeyboardShortcutCatcher(
            onSpace: { controller.togglePlayPause() },
            onToggleLUT: { controller.toggleLUT() },
            onToggleSplit: { controller.toggleSplitCompare() },
            onToggleInspector: { withAnimation(.easeInOut(duration: 0.2)) { showInspector.toggle() } },
            onStepBackward: { controller.stepFrame(forward: false) },
            onStepForward: { controller.stepFrame(forward: true) },
            onSeekBackward: { controller.jump(by: -5) },
            onSeekForward: { controller.jump(by: 5) },
            onPrevVideo: { controller.openPreviousVideo() },
            onNextVideo: { controller.openNextVideo() },
            onToggleMute: { controller.isMuted.toggle() }
        ))
    }

    private var shouldShowChrome: Bool {
        isHovering || isHoveringControls || !controller.isPlaying || showInspector || controller.isScrubbing
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(controller.currentURL?.lastPathComponent ?? "")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if controller.siblingVideos.count > 1 {
                        Text("\(controller.currentSiblingIndex + 1)/\(controller.siblingVideos.count)")
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.65))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.1), in: Capsule())
                    }

                    lutStatusBadge
                }

                if !controller.videoMetadata.compactSummary.isEmpty {
                    Text(controller.videoMetadata.compactSummary)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                }
            }

            Spacer()

            // LUT Picker
            Menu {
                let cubeLUTs = lutLibrary.availableLUTs.filter { $0.kind != .builtInMath }
                let builtInLUTs = lutLibrary.availableLUTs.filter { $0.kind == .builtInMath }

                if !cubeLUTs.isEmpty {
                    Section(".cube LUT 文件") {
                        ForEach(cubeLUTs) { desc in
                            Button {
                                controller.selectLUT(desc)
                            } label: {
                                HStack {
                                    Text(desc.name)
                                    if controller.selectedLUTID == desc.id {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                }

                if !builtInLUTs.isEmpty {
                    Section("内置官方曲线还原") {
                        ForEach(builtInLUTs) { desc in
                            Button {
                                controller.selectLUT(desc)
                            } label: {
                                HStack {
                                    Text(desc.name)
                                    if controller.selectedLUTID == desc.id {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    }
                }

                Divider()
                if controller.videoMetadata.isLog {
                    Button("将当前 LUT 设为 \(controller.videoMetadata.logProfile.displayName) 默认") {
                        controller.saveCurrentLUTAsProfileDefault()
                    }
                }
                Button("导入自定义 .cube LUT...") {
                    openLUTPicker()
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "cube.fill")
                        .font(.system(size: 11))
                    Text(shortLUTName)
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .frame(maxWidth: 150)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.12), in: Capsule())
            }
            .menuStyle(.borderlessButton)
            .help("选择或导入 3D .cube LUT")

            // LUT Toggle Button
            Button {
                controller.toggleLUT()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: controller.lutEnabled ? "sparkles" : "circle.slash")
                    Text("LUT")
                }
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(controller.lutEnabled ? .black : .white.opacity(0.85))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(controller.lutEnabled ? nikonYellow : Color.white.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)
            .help("开关 LUT 还原 (快捷键 L)")

            // Split Compare Button
            Button {
                controller.toggleSplitCompare()
            } label: {
                Image(systemName: "rectangle.split.2x1")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(controller.splitCompareEnabled ? nikonYellow : .white.opacity(0.85))
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(controller.splitCompareEnabled ? 0.2 : 0.1), in: Circle())
            }
            .buttonStyle(.plain)
            .help("左右分屏对比原片 / LUT (快捷键 S，可拖动分割线)")

            // Inspector Toggle
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    showInspector.toggle()
                }
            } label: {
                Image(systemName: "info.circle")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(showInspector ? nikonYellow : .white.opacity(0.85))
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(showInspector ? 0.2 : 0.1), in: Circle())
            }
            .buttonStyle(.plain)
            .help("显示拍摄参数与 LUT 微调面板 (快捷键 I)")

            // Open File
            Button {
                openVideoPicker()
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.1), in: Circle())
            }
            .buttonStyle(.plain)
            .help("打开视频文件 (⌘O)")

            // Settings
            Button {
                onOpenSettings()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 28, height: 28)
                    .background(Color.white.opacity(0.1), in: Circle())
            }
            .buttonStyle(.plain)
            .help("设置与 Finder 快速查看配置 (⌘,)")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.75), Color.black.opacity(0.0)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }

    private var lutStatusBadge: some View {
        let profile = controller.videoMetadata.logProfile
        let isLog = profile.isLog
        let label: String
        let bg: Color
        let fg: Color

        if isLog && controller.lutEnabled {
            label = "\(profile.shortBadge) → REC.709"
            bg = nikonYellow.opacity(0.22)
            fg = nikonYellow
        } else if isLog {
            label = "\(profile.shortBadge) 原片"
            bg = Color.white.opacity(0.14)
            fg = .white.opacity(0.8)
        } else if controller.lutEnabled {
            label = "LUT ON"
            bg = Color.green.opacity(0.22)
            fg = .green
        } else {
            label = profile.shortBadge
            bg = Color.white.opacity(0.12)
            fg = .white.opacity(0.7)
        }

        return Text(label)
            .font(.system(size: 10, weight: .bold, design: .monospaced))
            .foregroundStyle(fg)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(bg, in: Capsule())
            .overlay(Capsule().stroke(fg.opacity(0.35), lineWidth: 0.7))
    }

    private var shortLUTName: String {
        let name = controller.activeLUTName
        if name.hasPrefix("Built-in: ") {
            return String(name.dropFirst("Built-in: ".count))
        }
        if name.contains("N-Log") && name.contains("REC709") {
            return "N-Log → Rec.709"
        }
        return name
    }

    // MARK: - Split Compare Labels

    private var splitCompareLabels: some View {
        VStack {
            HStack {
                Text(controller.videoMetadata.isLog ? "\(controller.videoMetadata.logProfile.shortBadge) 原片" : "原片")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.6), in: Capsule())
                Spacer()
                Text("LUT 还原 (拖动黄线对比)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(nikonYellow)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.6), in: Capsule())
            }
            .padding(.horizontal, 20)
            .padding(.top, 64)
            Spacer()
        }
        .allowsHitTesting(false)
    }

    // MARK: - Bottom Playback Bar

    private var bottomControlBar: some View {
        VStack(spacing: 8) {
            // Scrubber
            HStack(spacing: 10) {
                Text(formatTime(controller.currentTime))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 62, alignment: .trailing)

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
                .frame(height: 22)

                Text(formatTime(controller.duration))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(width: 62, alignment: .leading)
            }

            // Transport Controls
            HStack(spacing: 14) {
                // Previous / Next in folder
                HStack(spacing: 6) {
                    Button {
                        controller.openPreviousVideo()
                    } label: {
                        Image(systemName: "backward.end.fill")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.plain)
                    .disabled(controller.siblingVideos.count <= 1)
                    .opacity(controller.siblingVideos.count > 1 ? 0.9 : 0.35)
                    .help("同目录上一个视频 ([)")

                    Button {
                        controller.openNextVideo()
                    } label: {
                        Image(systemName: "forward.end.fill")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.plain)
                    .disabled(controller.siblingVideos.count <= 1)
                    .opacity(controller.siblingVideos.count > 1 ? 0.9 : 0.35)
                    .help("同目录下一个视频 (])")
                }

                Spacer()

                // Frame step back, Play/Pause, Frame step forward
                HStack(spacing: 16) {
                    Button {
                        controller.stepFrame(forward: false)
                    } label: {
                        Image(systemName: "backward.frame.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .buttonStyle(.plain)
                    .help("上一帧 (,)")

                    Button {
                        controller.togglePlayPause()
                    } label: {
                        Image(systemName: controller.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 36, height: 36)
                            .background(nikonYellow, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .help("播放 / 暂停 (空格)")

                    Button {
                        controller.stepFrame(forward: true)
                    } label: {
                        Image(systemName: "forward.frame.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .buttonStyle(.plain)
                    .help("下一帧 (.)")
                }

                Spacer()

                // Speed, Loop, Volume
                HStack(spacing: 10) {
                    Menu {
                        ForEach([0.25, 0.5, 1.0, 1.5, 2.0] as [Float], id: \.self) { rate in
                            Button {
                                controller.playbackRate = rate
                            } label: {
                                HStack {
                                    Text(rate == 1.0 ? "1.0× 原速" : String(format: "%.2g×", rate))
                                    if abs(controller.playbackRate - rate) < 0.01 {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        Text(String(format: "%.2g×", controller.playbackRate))
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(controller.playbackRate != 1.0 ? nikonYellow : .white.opacity(0.85))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.12), in: Capsule())
                    }
                    .menuStyle(.borderlessButton)
                    .help("播放倍速（支持 120p 慢动作回放）")

                    Button {
                        settings.loopPlayback.toggle()
                    } label: {
                        Image(systemName: "repeat")
                            .font(.system(size: 12))
                            .foregroundStyle(settings.loopPlayback ? nikonYellow : .white.opacity(0.5))
                    }
                    .buttonStyle(.plain)
                    .help("循环播放")

                    Button {
                        controller.isMuted.toggle()
                    } label: {
                        Image(systemName: controller.isMuted || controller.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .buttonStyle(.plain)
                    .help("静音 (M)")

                    Slider(value: Binding(
                        get: { Double(controller.isMuted ? 0 : controller.volume) },
                        set: { val in
                            controller.isMuted = false
                            controller.volume = Float(val)
                        }
                    ), in: 0...1)
                    .frame(width: 66)
                    .tint(.white.opacity(0.8))
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.12), lineWidth: 0.8))
        .padding(.horizontal, 18)
        .padding(.bottom, 16)
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 22) {
            ZStack {
                RoundedRectangle(cornerRadius: 22)
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.08), Color.white.opacity(0.03)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 84, height: 84)
                    .overlay(RoundedRectangle(cornerRadius: 22).stroke(nikonYellow.opacity(0.35), lineWidth: 1))

                Image(systemName: "play.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(nikonYellow)
                    .offset(x: 2)
            }

            VStack(spacing: 6) {
                Text("LogPlayer")
                    .font(.system(size: 24, weight: .bold))
                    .foregroundStyle(.white)
                Text("拖入 Log 视频（MOV / MP4）或 .cube LUT 文件开始播放")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.65))
            }

            HStack(spacing: 12) {
                Button {
                    openVideoPicker()
                } label: {
                    Label("打开视频文件", systemImage: "folder.badge.plus")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(nikonYellow, in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    onOpenSettings()
                } label: {
                    Label("Finder 空格预览设置", systemImage: "sparkles.rectangle.stack")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(Color.white.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
            }

            // Quick tips card
            VStack(alignment: .leading, spacing: 8) {
                tipRow("支持品牌", "Nikon N-Log · Sony S-Log3 · Canon C-Log/2/3 · Apple Log · Fujifilm F-Log/2")
                tipRow("Space (Finder 中)", "选中 Log 视频按空格直接浮窗还原预览（需开启辅助功能权限）")
                tipRow("⌥ + Space", "随时快速预览 Finder 当前选中视频并自动匹配对应机型 LUT")
                tipRow("L / S / I", "切换原片对比 · 左右拖动分屏对比 · 查看拍摄元数据与 LUT 微调")
            }
            .padding(14)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.08), lineWidth: 1))
            .frame(maxWidth: 520)
        }
        .padding(40)
    }

    private func tipRow(_ key: String, _ desc: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(key)
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(nikonYellow)
                .frame(width: 128, alignment: .leading)
            Text(desc)
                .font(.system(size: 11.5))
                .foregroundStyle(.white.opacity(0.72))
        }
    }

    // MARK: - Actions

    private func updateControlsHover(_ hovering: Bool) {
        isHoveringControls = hovering
        if hovering {
            isHovering = true
            hoverHideTask?.cancel()
        } else {
            scheduleControlsHide()
        }
    }

    private func revealControlsTemporarily() {
        isHovering = true
        if isHoveringControls {
            hoverHideTask?.cancel()
        } else {
            scheduleControlsHide()
        }
    }

    private func scheduleControlsHide() {
        hoverHideTask?.cancel()
        guard !isHoveringControls else { return }
        hoverHideTask = Task {
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                if controller.isPlaying && !controller.isScrubbing && !isHoveringControls {
                    isHovering = false
                }
            }
        }
    }

    private func openVideoPicker() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.quickTimeMovie, .mpeg4Movie, .movie]
        if panel.runModal() == .OK, let url = panel.url {
            controller.open(url: url, autoPlay: true)
        }
    }

    private func openLUTPicker() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let cubeType = UTType(filenameExtension: "cube") {
            panel.allowedContentTypes = [cubeType]
        }
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let desc = try LUTLibrary.shared.importLUT(from: url)
                controller.selectLUT(desc)
            } catch {
                importError = error.localizedDescription
            }
        }
    }

    private func handleDroppedURLs(_ urls: [URL]) {
        for url in urls {
            let ext = url.pathExtension.lowercased()
            if ext == "cube" {
                do {
                    let desc = try LUTLibrary.shared.importLUT(from: url)
                    controller.selectLUT(desc)
                } catch {
                    importError = error.localizedDescription
                }
            } else if VideoPlayerController.supportedVideoExtensions.contains(ext) {
                controller.open(url: url, autoPlay: true)
                break
            }
        }
    }

    private func loadDroppedProviders(_ providers: [NSItemProvider]) {
        for provider in providers {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let data = item as? Data,
                      let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                Task { @MainActor in
                    handleDroppedURLs([url])
                }
            }
        }
    }

    private func toggleFullscreen() {
        NSApp.keyWindow?.toggleFullScreen(nil)
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00.0" }
        let mins = Int(seconds) / 60
        let secs = Int(seconds) % 60
        let tenths = Int((seconds - floor(seconds)) * 10)
        return String(format: "%02d:%02d.%d", mins, secs, tenths)
    }
}

// MARK: - Local Keyboard Handler for Main Player Window

private struct KeyboardShortcutCatcher: NSViewRepresentable {
    var onSpace: () -> Void
    var onToggleLUT: () -> Void
    var onToggleSplit: () -> Void
    var onToggleInspector: () -> Void
    var onStepBackward: () -> Void
    var onStepForward: () -> Void
    var onSeekBackward: () -> Void
    var onSeekForward: () -> Void
    var onPrevVideo: () -> Void
    var onNextVideo: () -> Void
    var onToggleMute: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.install(for: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.parent = self
    }

    final class Coordinator {
        var parent: KeyboardShortcutCatcher
        private var monitor: Any?
        weak var hostView: NSView?

        init(parent: KeyboardShortcutCatcher) {
            self.parent = parent
        }

        func install(for view: NSView) {
            self.hostView = view
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self,
                      let window = self.hostView?.window,
                      window.isKeyWindow else {
                    return event
                }
                // Don't hijack shortcuts if user is typing in a text field or holding Cmd
                if event.modifierFlags.contains(.command) { return event }
                if let responder = window.firstResponder, responder is NSTextView {
                    return event
                }

                switch event.keyCode {
                case 49: // Space
                    self.parent.onSpace()
                    return nil
                case 123: // Left arrow
                    self.parent.onSeekBackward()
                    return nil
                case 124: // Right arrow
                    self.parent.onSeekForward()
                    return nil
                default:
                    break
                }

                switch event.charactersIgnoringModifiers?.lowercased() {
                case "l":
                    self.parent.onToggleLUT()
                    return nil
                case "s":
                    self.parent.onToggleSplit()
                    return nil
                case "i":
                    self.parent.onToggleInspector()
                    return nil
                case ",":
                    self.parent.onStepBackward()
                    return nil
                case ".":
                    self.parent.onStepForward()
                    return nil
                case "[":
                    self.parent.onPrevVideo()
                    return nil
                case "]":
                    self.parent.onNextVideo()
                    return nil
                case "m":
                    self.parent.onToggleMute()
                    return nil
                default:
                    return event
                }
            }
        }

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
    }
}
