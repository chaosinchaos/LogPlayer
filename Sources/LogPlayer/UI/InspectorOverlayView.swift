import SwiftUI
import AppKit

public struct InspectorOverlayView: View {
    @ObservedObject public var controller: VideoPlayerController
    @ObservedObject private var lutLibrary = LUTLibrary.shared
    public var onImportLUT: () -> Void

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                // Section 1: LUT & Grading
                sectionHeader("LUT 色彩还原", icon: "camera.filters")

                VStack(alignment: .leading, spacing: 10) {
                    Toggle(isOn: $controller.lutEnabled) {
                        Text("启用 3D LUT 还原")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .toggleStyle(.switch)

                    HStack {
                        Text("当前 LUT")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Menu {
                            ForEach(lutLibrary.availableLUTs) { desc in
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
                            Divider()
                            Button("导入 .cube LUT 文件...") {
                                onImportLUT()
                            }
                        } label: {
                            Text(controller.activeLUTName)
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: 160, alignment: .trailing)
                        }
                        .menuStyle(.borderlessButton)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("LUT 强度")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("\(Int(round(controller.lutIntensity * 100)))%")
                                .font(.system(size: 11, design: .monospaced))
                        }
                        Slider(value: $controller.lutIntensity, in: 0...1)
                            .tint(Color(red: 1.0, green: 0.84, blue: 0.04))
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("曝光微调")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(String(format: "%+.2f EV", controller.exposureEV))
                                .font(.system(size: 11, design: .monospaced))
                        }
                        Slider(value: $controller.exposureEV, in: -2.0...2.0)
                            .tint(Color(red: 1.0, green: 0.84, blue: 0.04))
                    }

                    HStack {
                        Toggle("分屏对比 (S)", isOn: $controller.splitCompareEnabled)
                            .font(.system(size: 11))
                            .toggleStyle(.checkbox)
                        Spacer()
                        Button("重置微调") {
                            controller.lutIntensity = 1.0
                            controller.exposureEV = 0.0
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                    }
                }
                .padding(10)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))

                // Section 2: Log Detection
                sectionHeader("Log 色彩识别状态", icon: "checkmark.seal")
                VStack(alignment: .leading, spacing: 6) {
                    infoRow("Log 类型", controller.videoMetadata.logProfile.displayName, highlight: controller.videoMetadata.isLog)
                    if let gamut = controller.videoMetadata.colorGamut {
                        infoRow("源色域", gamut)
                    }
                    infoRow("判定依据", controller.videoMetadata.detectionReason)
                    if let pc = controller.videoMetadata.pictureControlName {
                        infoRow("优化校准", pc)
                    }
                    if controller.videoMetadata.isLog {
                        Button("将当前 LUT 设为 \(controller.videoMetadata.logProfile.displayName) 默认") {
                            controller.saveCurrentLUTAsProfileDefault()
                        }
                        .buttonStyle(.link)
                        .font(.system(size: 11))
                        .padding(.top, 2)
                    }
                }
                .padding(10)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))

                // Section 3: Camera EXIF
                if controller.videoMetadata.make != nil || controller.videoMetadata.model != nil || controller.videoMetadata.lensModel != nil {
                    sectionHeader("机内拍摄参数", icon: "camera")
                    VStack(alignment: .leading, spacing: 6) {
                        if let make = controller.videoMetadata.make {
                            infoRow("品牌", make)
                        }
                        if let model = controller.videoMetadata.model {
                            infoRow("机型", model)
                        }
                        if let fw = controller.videoMetadata.firmware {
                            infoRow("固件/系统", fw)
                        }
                        if let lens = controller.videoMetadata.lensModel {
                            infoRow("镜头", lens)
                        }
                        if let fl = controller.videoMetadata.focalLength {
                            infoRow("焦距", String(format: "%.0f mm", fl))
                        }
                        if let ap = controller.videoMetadata.aperture {
                            infoRow("光圈", String(format: "f/%.1f", ap))
                        }
                        if let sh = controller.videoMetadata.formattedShutter {
                            infoRow("快门", sh)
                        }
                        if let iso = controller.videoMetadata.iso {
                            infoRow("ISO", "\(iso)")
                        }
                        if let ev = controller.videoMetadata.exposureBias {
                            infoRow("曝光补偿", String(format: "%+.2f EV", ev))
                        }
                        if let date = controller.videoMetadata.captureDate {
                            infoRow("拍摄时间", date)
                        }
                    }
                    .padding(10)
                    .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                }

                // Section 4: Video Stream Specs
                sectionHeader("视频流技术规格", icon: "film")
                VStack(alignment: .leading, spacing: 6) {
                    infoRow("编码", controller.techInfo.codec.uppercased())
                    infoRow("分辨率", controller.techInfo.resolution)
                    infoRow("帧率", String(format: "%.2f fps", controller.techInfo.fps))
                    infoRow("位深", "\(controller.techInfo.bitDepth)-bit")
                    infoRow("信号范围", controller.techInfo.isFullRange ? "Full Range (0–1023)" : "Video Range (64–940)")
                    infoRow("YCbCr 矩阵", controller.techInfo.colorMatrix)
                    infoRow("输出色彩", "Rec.709 / BT.1886")
                }
                .padding(10)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            }
            .padding(14)
        }
        .frame(width: 290)
        .background(.ultraThinMaterial)
        .preferredColorScheme(.dark)
    }

    private func sectionHeader(_ title: String, icon: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color(red: 1.0, green: 0.84, blue: 0.04))
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)
        }
    }

    private func infoRow(_ label: String, _ value: String, highlight: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 66, alignment: .leading)
            Spacer(minLength: 4)
            Text(value)
                .font(.system(size: 11, weight: highlight ? .semibold : .regular, design: .monospaced))
                .foregroundStyle(highlight ? Color(red: 1.0, green: 0.84, blue: 0.04) : .primary)
                .multilineTextAlignment(.trailing)
        }
    }
}
