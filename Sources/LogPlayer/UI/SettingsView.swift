import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers

public struct SettingsView: View {
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var lutLibrary = LUTLibrary.shared
    @State private var isAccessibilityTrusted: Bool = AXIsProcessTrusted()
    @State private var importError: String?

    public var onSettingsChanged: () -> Void
    public var onRequestAccessibility: () -> Void

    private let timer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    public init(
        onSettingsChanged: @escaping () -> Void,
        onRequestAccessibility: @escaping () -> Void
    ) {
        self.onSettingsChanged = onSettingsChanged
        self.onRequestAccessibility = onRequestAccessibility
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
        .frame(width: 600, height: 460)
        .onReceive(timer) { _ in
            let trusted = AXIsProcessTrusted()
            if trusted != isAccessibilityTrusted {
                isAccessibilityTrusted = trusted
                onSettingsChanged()
            }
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
                    .onChange(of: settings.finderSpacebarEnabled) { _ in onSettingsChanged() }

                Picker("空格键接管范围", selection: $settings.finderSpacebarScope) {
                    ForEach(FinderSpacebarScope.allCases) { scope in
                        Text(scope.title).tag(scope)
                    }
                }
                .disabled(!settings.finderSpacebarEnabled)

                Toggle("启用全局快捷键 ⌥ + Space 预览 Finder 当前选中视频", isOn: $settings.optionSpaceHotkeyEnabled)
                    .onChange(of: settings.optionSpaceHotkeyEnabled) { _ in onSettingsChanged() }

                Toggle("关闭主窗口后保持菜单栏常驻（使 Finder 快速查看持续可用）", isOn: $settings.keepMenuBarRunning)
            } header: {
                Text("类 Quick Look 悬浮预览")
            }

            Section {
                HStack {
                    Image(systemName: isAccessibilityTrusted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(isAccessibilityTrusted ? .green : .orange)
                        .font(.system(size: 16))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(isAccessibilityTrusted ? "辅助功能权限：已授权" : "辅助功能权限：未授权")
                            .font(.system(size: 12, weight: .semibold))
                        Text(isAccessibilityTrusted
                             ? "Finder 空格键智能接管已就绪，选中 Nikon/Sony/Canon/Apple/Fujifilm Log 视频按空格即可预览。"
                             : "监听 Finder 空格键需要辅助功能权限；不授权仍可使用 ⌥ + Space 快捷键。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !isAccessibilityTrusted {
                        Button("前往授权") {
                            onRequestAccessibility()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("系统权限状态")
            }
        }
        .formStyle(.grouped)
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
