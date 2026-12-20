import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

public struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var lutLibrary = LUTLibrary.shared
    @State private var diagnostics: FinderPermissionDiagnostics
    @State private var finderTestResult: String?
    @State private var importError: String?

    public var getDiagnostics: () -> FinderPermissionDiagnostics
    public var onSettingsChanged: () -> Void
    public var onRequestAccessibility: () -> Void
    public var onRequestInputMonitoring: () -> Void
    public var onRelaunchApp: () -> Void

    private let timer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    public init(
        getDiagnostics: @escaping () -> FinderPermissionDiagnostics,
        onSettingsChanged: @escaping () -> Void,
        onRequestAccessibility: @escaping () -> Void,
        onRequestInputMonitoring: @escaping () -> Void,
        onRelaunchApp: @escaping () -> Void
    ) {
        self.getDiagnostics = getDiagnostics
        self.onSettingsChanged = onSettingsChanged
        self.onRequestAccessibility = onRequestAccessibility
        self.onRequestInputMonitoring = onRequestInputMonitoring
        self.onRelaunchApp = onRelaunchApp
        self._diagnostics = State(initialValue: getDiagnostics())
    }

    public var body: some View {
        TabView {
            profileMappingTab
                .tabItem {
                    Label("分机型 LUT 映射", systemImage: "camera.aperture")
                }

            quickLookTab
                .tabItem {
                    Label("Finder 快速查看", systemImage: "eye")
                }

            lutLibraryTab
                .tabItem {
                    Label("LUT 库与播放", systemImage: "camera.filters")
                }
        }
        .frame(width: 620, height: 500)
        .onReceive(timer) { _ in
            refreshDiagnostics()
        }
        .alert("导入 LUT 失败", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(importError ?? "")
        }
    }

    private func refreshDiagnostics() {
        onSettingsChanged()
        let latest = getDiagnostics()
        if latest != diagnostics {
            diagnostics = latest
        }
    }

    // MARK: - Per-Profile LUT Mapping Tab

    private var profileMappingTab: some View {
        Form {
            Section {
                ForEach(LogProfile.logProfiles) { profile in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(profile.displayName)
                                .font(.system(size: 12.5, weight: .semibold))
                            Text(profile.shortBadge)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        .frame(width: 130, alignment: .leading)

                        Spacer()

                        Picker("", selection: Binding(
                            get: { settings.resolvedLUTID(for: profile) },
                            set: { newID in
                                settings.setDefaultLUT(newID, for: profile)
                            }
                        )) {
                            ForEach(lutLibrary.availableLUTs) { desc in
                                Text(desc.name).tag(desc.id)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 360)
                    }
                }

                HStack {
                    Button("导入 .cube LUT...") {
                        importCustomLUT()
                    }
                    Spacer()
                    Button("恢复全部默认映射") {
                        settings.resetAllProfileMappings()
                    }
                }
                .padding(.top, 4)
            } header: {
                Text("各品牌 Log 曲线自动匹配的默认还原 LUT")
            } footer: {
                Text("播放视频时自动解析机内元数据（Nikon NCTG / Sony NonRealTimeMeta / Canon CMT3 / Apple customgamma / Fujifilm MVTG），并自动加载此处配置的 LUT。")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Quick Look Tab

    private var quickLookTab: some View {
        Form {
            Section {
                Toggle("在 Finder 中按空格键智能接管 Log 视频预览", isOn: $settings.finderSpacebarEnabled)
                    .onChange(of: settings.finderSpacebarEnabled) { _ in refreshDiagnostics() }

                Picker("空格键接管范围", selection: $settings.finderSpacebarScope) {
                    ForEach(FinderSpacebarScope.allCases) { scope in
                        Text(scope.title).tag(scope)
                    }
                }
                .disabled(!settings.finderSpacebarEnabled)

                Toggle("启用全局快捷键 ⌥ + Space 预览 Finder 当前选中视频", isOn: $settings.optionSpaceHotkeyEnabled)
                    .onChange(of: settings.optionSpaceHotkeyEnabled) { _ in refreshDiagnostics() }

                Toggle("关闭主窗口后保持菜单栏常驻（使 Finder 快速查看持续可用）", isOn: $settings.keepMenuBarRunning)
            } header: {
                Text("类 Quick Look 悬浮预览")
            }

            Section {
                // Overall EventTap Status
                HStack {
                    Image(systemName: diagnostics.isReady ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(diagnostics.isReady ? .green : .orange)
                        .font(.system(size: 16))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(diagnostics.isReady
                             ? "空格键监听：已就绪（\(diagnostics.tapModeDescription)）"
                             : "空格键监听：尚未激活")
                            .font(.system(size: 12, weight: .semibold))
                        Text(diagnostics.isReady
                             ? "在 Finder 选中 Log 视频按空格即可预览。"
                             : "需在系统设置授予权限后才能拦截 Finder 空格键；不授权仍可使用 ⌥ + Space。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding(.vertical, 2)

                // Accessibility Row
                HStack {
                    Image(systemName: (diagnostics.isAllAppsAccessibilityTrusted || diagnostics.isFinderAccessibilityTrusted) ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle((diagnostics.isAllAppsAccessibilityTrusted || diagnostics.isFinderAccessibilityTrusted) ? .green : .secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("辅助功能（控制整台 Mac / 访达）")
                            .font(.system(size: 11.5, weight: .medium))
                        Text(accessibilityStatusText)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("打开辅助功能") {
                        onRequestAccessibility()
                    }
                }

                // Input Monitoring Row (Required on macOS 27+ for CGEventTap)
                HStack {
                    Image(systemName: diagnostics.isInputMonitoringGranted ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(diagnostics.isInputMonitoringGranted ? .green : .secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("输入监控（监听 Finder 空格按键）")
                            .font(.system(size: 11.5, weight: .medium))
                        Text(diagnostics.isInputMonitoringGranted ? "已授权" : "未授权（macOS 27+ 必须允许此项）")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("打开输入监控") {
                        onRequestInputMonitoring()
                    }
                }

                HStack {
                    Button("重新检测权限") {
                        refreshDiagnostics()
                    }
                    Button("测试读取 Finder 选中文件") {
                        runFinderSelectionTest()
                    }
                    Spacer()
                    Button("重启 LogPlayer 使权限生效") {
                        onRelaunchApp()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.top, 2)

                // Live Event Trace & Finder Selection Test Result
                VStack(alignment: .leading, spacing: 4) {
                    Text("最近空格事件：\(diagnostics.lastEventTrace)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    if let testResult = finderTestResult {
                        Text("Finder 读取测试：\(testResult)")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.primary)
                            .textSelection(.enabled)
                    }
                }
                .padding(.top, 2)
            } header: {
                Text("系统权限状态（适配 macOS 27+ 细粒度权限）")
            } footer: {
                Text("在 macOS 27+ 中，请同时确认「辅助功能」与「输入监控」均已勾选 LogPlayer；若辅助功能列表内有右侧 (i) 按钮，点开确认已允许控制，授权后点击「重启 LogPlayer」即可生效。")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func runFinderSelectionTest() {
        if let snap = FinderSelectionMonitor.shared.querySelectionSync(useCacheIfFresh: false) {
            let logText = snap.isLog ? "Log (\(snap.logProfile.displayName))" : "非 Log (\(snap.logProfile.displayName))"
            var extra = ""
            if let ordered = FinderSelectionMonitor.shared.fetchOrderedVideosWithInfo(around: snap.url) {
                let previewNames = ordered.videos.prefix(3).map(\.lastPathComponent).joined(separator: " → ")
                extra = "\n排序方式：\(ordered.methodDescription) | 前几项：\(previewNames)"
            }
            finderTestResult = "成功 [\(snap.source)]：\(snap.url.lastPathComponent) · \(logText)\(extra)"
        } else {
            finderTestResult = "失败：\(FinderSelectionMonitor.shared.lastErrorDescription() ?? "未选中文件")"
        }
    }

    private var accessibilityStatusText: String {
        if diagnostics.isAllAppsAccessibilityTrusted {
            return "已授权（全局）"
        } else if diagnostics.isFinderAccessibilityTrusted {
            return "已授权（仅限访达）"
        } else if diagnostics.isAccessibilityTrusted {
            return "已授权"
        } else {
            return "未授权"
        }
    }

    // MARK: - LUT Library & Playback Tab

    private var lutLibraryTab: some View {
        Form {
            Section {
                Picker("打开视频时自动套用策略", selection: $settings.lutAutoMode) {
                    ForEach(LUTAutoMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }

                HStack {
                    Text("默认 LUT 强度")
                    Slider(value: $settings.defaultLUTIntensity, in: 0...1)
                    Text("\(Int(round(settings.defaultLUTIntensity * 100)))%")
                        .font(.system(size: 11, design: .monospaced))
                        .frame(width: 40, alignment: .trailing)
                }

                Toggle("视频播放结束后自动循环", isOn: $settings.loopPlayback)
            } header: {
                Text("色彩还原与播放行为")
            }

            Section {
                List {
                    ForEach(lutLibrary.availableLUTs) { desc in
                        HStack {
                            Image(systemName: desc.kind == .builtInMath ? "function" : "cube.fill")
                                .foregroundStyle(desc.kind == .userCube ? .cyan : Color(red: 1.0, green: 0.84, blue: 0.04))
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(desc.name)
                                    .font(.system(size: 12, weight: .medium))
                                Text(desc.subtitle)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if desc.kind == .userCube {
                                Button(role: .destructive) {
                                    lutLibrary.removeCustomLUT(desc)
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }
                .frame(height: 155)

                HStack {
                    Button("导入自定义 .cube LUT...") {
                        importCustomLUT()
                    }
                    Button("打开自定义 LUT 目录") {
                        NSWorkspace.shared.open(lutLibrary.userLUTDirectory)
                    }
                    Spacer()
                }
            } header: {
                Text("已加载的 3D LUT（支持拖入任意 .cube 文件）")
            }
        }
        .formStyle(.grouped)
    }

    private func importCustomLUT() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if let cubeType = UTType(filenameExtension: "cube") {
            panel.allowedContentTypes = [cubeType]
        }
        if panel.runModal() == .OK, let url = panel.url {
            do {
                _ = try LUTLibrary.shared.importLUT(from: url)
            } catch {
                importError = error.localizedDescription
            }
        }
    }
}
