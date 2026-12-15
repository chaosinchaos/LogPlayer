import Foundation
import AVFoundation
import CoreVideo
import CoreMedia
import Combine
import AppKit

public struct VideoTrackTechInfo: Sendable {
    public var codec: String = "-"
    public var resolution: String = "-"
    public var fps: Double = 30.0
    public var bitDepth: Int = 8
    public var isFullRange: Bool = false
    public var colorMatrix: String = "BT.709"
    public var colorPrimaries: String = "BT.709"
    public var transferFunction: String = "BT.709"
    public var durationSeconds: Double = 0
    public var displaySize: CGSize = CGSize(width: 1920, height: 1080)
    public var rotationDegrees: Int32 = 0
}

@MainActor
public final class VideoPlayerController: ObservableObject {
    public let renderer: MetalVideoRenderer?

    @Published public private(set) var currentURL: URL?
    @Published public private(set) var isPlaying: Bool = false
    @Published public private(set) var currentTime: Double = 0
    @Published public private(set) var duration: Double = 0
    @Published public private(set) var isLoaded: Bool = false
    @Published public private(set) var errorMessage: String?

    @Published public var playbackRate: Float = 1.0 {
        didSet {
            if isPlaying {
                player.rate = playbackRate
            }
        }
    }

    @Published public var volume: Float = 1.0 {
        didSet {
            player.volume = isMuted ? 0 : volume
        }
    }

    @Published public var isMuted: Bool = false {
        didSet {
            player.isMuted = isMuted
            player.volume = isMuted ? 0 : volume
        }
    }

    // LUT & Color controls
    @Published public var lutEnabled: Bool = true {
        didSet { renderer?.lutEnabled = lutEnabled }
    }

    @Published public var lutIntensity: Double = 1.0 {
        didSet { renderer?.lutIntensity = Float(lutIntensity) }
    }

    @Published public var splitCompareEnabled: Bool = false {
        didSet { renderer?.splitEnabled = splitCompareEnabled }
    }

    @Published public var splitPosition: Double = 0.5 {
        didSet { renderer?.splitPosition = Float(splitPosition) }
    }

    @Published public var exposureEV: Double = 0.0 {
        didSet { renderer?.exposureEV = Float(exposureEV) }
    }

    @Published public var selectedLUTID: String? {
        didSet { applySelectedLUT() }
    }

    @Published public private(set) var activeLUTName: String = "未加载 LUT"
    @Published public private(set) var videoMetadata = VideoLogMetadata()
    @Published public private(set) var techInfo = VideoTrackTechInfo()

    // Folder playlist navigation
    @Published public private(set) var siblingVideos: [URL] = []
    @Published public private(set) var currentSiblingIndex: Int = 0

    @Published public private(set) var isScrubbing: Bool = false

    private let player = AVPlayer()
    private nonisolated(unsafe) var videoOutput: AVPlayerItemVideoOutput?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObserver: NSKeyValueObservation?
    private var loadTask: Task<Void, Never>?

    private var wasPlayingBeforeScrub: Bool = false
    private var isSeekInFlight: Bool = false
    private var pendingScrubTime: Double?

    public nonisolated static let supportedVideoExtensions: Set<String> = ["mov", "mp4", "m4v"]

    public init() {
        self.renderer = MetalVideoRenderer()
        self.selectedLUTID = AppSettings.shared.selectedLUTID ?? LUTLibrary.shared.defaultLUTDescriptor?.id
        self.lutIntensity = AppSettings.shared.defaultLUTIntensity

        player.actionAtItemEnd = .none

        renderer?.frameProvider = { [weak self] in
            self?.copyCurrentPixelBuffer()
        }

        applySelectedLUT()
        setupTimeObserver()
    }

    deinit {
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
    }

    public func cleanup() {
        loadTask?.cancel()
        pause()
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        statusObserver?.invalidate()
        statusObserver = nil
        player.replaceCurrentItem(with: nil)
        videoOutput = nil
        renderer?.clearFrame()
    }

    public func applySelectedLUT() {
        let library = LUTLibrary.shared
        let lut = library.loadLUT(byID: selectedLUTID)
        renderer?.setLUT(lut)
        if let lut {
            activeLUTName = lut.title
        } else {
            activeLUTName = "未找到 .cube LUT"
        }
    }

    public func open(url: URL, autoPlay: Bool = true) {
        loadTask?.cancel()
        errorMessage = nil
        currentURL = url
        isLoaded = false
        currentTime = 0
        duration = 0
        isScrubbing = false
        wasPlayingBeforeScrub = false
        isSeekInFlight = false
        pendingScrubTime = nil
        renderer?.clearFrame()

        // 1. Instant multi-brand Log metadata parse (< 2ms)
        let meta = LogMetadataParser.inspect(url: url)
        self.videoMetadata = meta

        // 2. Automatically select mapped LUT for detected Log profile & set auto-enable state
        if meta.isLog {
            self.selectedLUTID = AppSettings.shared.resolvedLUTID(
                for: meta.logProfile,
                colorGamut: meta.colorGamut
            )
        } else if self.selectedLUTID == nil {
            self.selectedLUTID = AppSettings.shared.selectedLUTID ?? LUTLibrary.shared.defaultLUTDescriptor?.id
        }

        switch AppSettings.shared.lutAutoMode {
        case .smartAuto:
            self.lutEnabled = meta.isLog
        case .alwaysOn:
            self.lutEnabled = true
        }
        self.lutIntensity = AppSettings.shared.defaultLUTIntensity
        self.exposureEV = 0.0
        applySelectedLUT()

        // 3. Scan sibling videos in same folder
        refreshSiblings(for: url)

        // 4. Load AVAsset track format asynchronously and configure zero-copy video output
        loadTask = Task { [weak self] in
            guard let self else { return }
            let asset = AVURLAsset(url: url)

            do {
                let loadedDuration = try await asset.load(.duration)
                let tracks = try await asset.loadTracks(withMediaType: .video)
                guard !Task.isCancelled else { return }

                var info = VideoTrackTechInfo()
                info.durationSeconds = loadedDuration.seconds.isFinite ? max(loadedDuration.seconds, 0) : 0

                var preferredPixelFormat: OSType = kCVPixelFormatType_32BGRA

                if let track = tracks.first {
                    let naturalSize = try await track.load(.naturalSize)
                    let preferredTransform = try await track.load(.preferredTransform)
                    let nominalFPS = try await track.load(.nominalFrameRate)
                    let formatDescs = try await track.load(.formatDescriptions)

                    let rotation = Self.rotationDegrees(from: preferredTransform)
                    info.rotationDegrees = rotation
                    let isRotated90 = (rotation == 90 || rotation == 270)
                    info.displaySize = isRotated90
                        ? CGSize(width: naturalSize.height, height: naturalSize.width)
                        : naturalSize
                    info.resolution = "\(Int(naturalSize.width))×\(Int(naturalSize.height))"
                    info.fps = nominalFPS > 0 ? Double(nominalFPS) : (meta.fps ?? 30.0)

                    if let desc = formatDescs.first {
                        let subType = CMFormatDescriptionGetMediaSubType(desc)
                        info.codec = Self.fourCCString(subType)

                        if let ext = CMFormatDescriptionGetExtensions(desc) as? [String: Any] {
                            if let bits = ext["BitsPerComponent"] as? Int {
                                info.bitDepth = bits
                            } else if let mBits = meta.bitDepth {
                                info.bitDepth = mBits
                            }
                            if let fullRange = ext["FullRangeVideo"] as? Int {
                                info.isFullRange = (fullRange == 1)
                            } else if let fullRangeBool = ext["FullRangeVideo"] as? Bool {
                                info.isFullRange = fullRangeBool
                            }
                            if let matrix = ext[kCVImageBufferYCbCrMatrixKey as String] as? String {
                                info.colorMatrix = Self.readableColorTag(matrix)
                            }
                            if let primaries = ext[kCVImageBufferColorPrimariesKey as String] as? String {
                                info.colorPrimaries = Self.readableColorTag(primaries)
                            }
                            if let transfer = ext[kCVImageBufferTransferFunctionKey as String] as? String {
                                info.transferFunction = Self.readableColorTag(transfer)
                            }
                        }

                        preferredPixelFormat = Self.chooseOptimalPixelFormat(
                            codec: info.codec,
                            bitDepth: info.bitDepth,
                            isFullRange: info.isFullRange
                        )
                    }
                }

                guard !Task.isCancelled else { return }

                self.techInfo = info
                self.duration = info.durationSeconds
                self.renderer?.videoRotationDegrees = info.rotationDegrees
                self.renderer?.lutEnabled = self.lutEnabled
                self.renderer?.lutIntensity = Float(self.lutIntensity)
                self.renderer?.splitEnabled = self.splitCompareEnabled
                self.renderer?.splitPosition = Float(self.splitPosition)
                self.renderer?.exposureEV = Float(self.exposureEV)

                let outputAttrs: [String: Any] = [
                    kCVPixelBufferPixelFormatTypeKey as String: preferredPixelFormat,
                    kCVPixelBufferMetalCompatibilityKey as String: true
                ]
                let output = AVPlayerItemVideoOutput(pixelBufferAttributes: outputAttrs)
                output.suppressesPlayerRendering = true

                let item = AVPlayerItem(asset: asset)
                item.add(output)
                self.videoOutput = output

                if let endObserver = self.endObserver {
                    NotificationCenter.default.removeObserver(endObserver)
                }
                self.endObserver = NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemDidPlayToEndTime,
                    object: item,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.handlePlaybackEnded()
                    }
                }

                self.statusObserver?.invalidate()
                self.statusObserver = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if observedItem.status == .failed {
                            self.errorMessage = observedItem.error?.localizedDescription ?? "无法解码此视频文件"
                        } else if observedItem.status == .readyToPlay {
                            self.isLoaded = true
                            // Pull initial frame immediately even if paused
                            if let pb = self.copyPixelBufferForced() {
                                self.renderer?.setExplicitPixelBuffer(pb)
                            }
                            if autoPlay {
                                self.play()
                            }
                        }
                    }
                }

                self.player.replaceCurrentItem(with: item)
                self.player.volume = self.isMuted ? 0 : self.volume
                self.player.isMuted = self.isMuted
            } catch {
                guard !Task.isCancelled else { return }
                self.errorMessage = "打开视频失败：\(error.localizedDescription)"
            }
        }
    }

    public func play() {
        if duration > 0 && currentTime >= duration - 0.05 {
            seek(to: 0)
        }
        player.playImmediately(atRate: playbackRate)
        isPlaying = true
    }

    public func pause() {
        player.pause()
        isPlaying = false
    }

    public func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    public func beginScrubbing() {
        guard !isScrubbing else { return }
        wasPlayingBeforeScrub = isPlaying
        isScrubbing = true
        pendingScrubTime = nil
        if isPlaying {
            player.pause()
            isPlaying = false
        }
    }

    public func scrub(to seconds: Double) {
        if !isScrubbing {
            beginScrubbing()
        }
        let clamped = max(0, min(seconds, max(duration, 0)))
        currentTime = clamped

        if isSeekInFlight {
            pendingScrubTime = clamped
            return
        }
        performCoalescedScrubSeek(to: clamped)
    }

    public func endScrubbing(at seconds: Double) {
        let clamped = max(0, min(seconds, max(duration, 0)))
        let shouldResume = wasPlayingBeforeScrub
        wasPlayingBeforeScrub = false
        pendingScrubTime = nil
        currentTime = clamped

        let cmTime = CMTime(seconds: clamped, preferredTimescale: 6000)
        isSeekInFlight = true
        player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSeekInFlight = false
                self.isScrubbing = false
                if let pb = self.copyPixelBufferForced() {
                    self.renderer?.setExplicitPixelBuffer(pb)
                }
                if shouldResume {
                    if self.duration > 0 && clamped >= self.duration - 0.05 && !AppSettings.shared.loopPlayback {
                        self.isPlaying = false
                    } else {
                        self.play()
                    }
                }
            }
        }
    }

    private func performCoalescedScrubSeek(to seconds: Double) {
        isSeekInFlight = true
        let cmTime = CMTime(seconds: seconds, preferredTimescale: 6000)
        let tol = CMTime(seconds: 0.04, preferredTimescale: 600)
        player.seek(to: cmTime, toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let pb = self.copyPixelBufferForced() {
                    self.renderer?.setExplicitPixelBuffer(pb)
                }
                if self.isScrubbing, let next = self.pendingScrubTime {
                    self.pendingScrubTime = nil
                    self.performCoalescedScrubSeek(to: next)
                } else {
                    self.isSeekInFlight = false
                }
            }
        }
    }

    public func seek(to seconds: Double) {
        let clamped = max(0, min(seconds, max(duration, 0)))
        let cmTime = CMTime(seconds: clamped, preferredTimescale: 6000)
        currentTime = clamped
        player.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let pb = self.copyPixelBufferForced() {
                    self.renderer?.setExplicitPixelBuffer(pb)
                }
            }
        }
    }

    public func stepFrame(forward: Bool) {
        pause()
        let frameDuration = 1.0 / max(techInfo.fps, 1.0)
        let target = currentTime + (forward ? frameDuration : -frameDuration)
        seek(to: target)
    }

    public func jump(by seconds: Double) {
        seek(to: currentTime + seconds)
    }

    public func toggleLUT() {
        lutEnabled.toggle()
    }

    public func toggleSplitCompare() {
        splitCompareEnabled.toggle()
    }

    public func selectLUT(_ descriptor: LUTDescriptor) {
        selectedLUTID = descriptor.id
        if !videoMetadata.isLog {
            AppSettings.shared.selectedLUTID = descriptor.id
        }
        if !lutEnabled {
            lutEnabled = true
        }
    }

    public func saveCurrentLUTAsProfileDefault() {
        guard videoMetadata.isLog, let id = selectedLUTID else { return }
        AppSettings.shared.setDefaultLUT(id, for: videoMetadata.logProfile)
    }

    public func openNextVideo() {
        guard siblingVideos.count > 1 else { return }
        let nextIdx = (currentSiblingIndex + 1) % siblingVideos.count
        open(url: siblingVideos[nextIdx], autoPlay: true)
    }

    public func openPreviousVideo() {
        guard siblingVideos.count > 1 else { return }
        let prevIdx = (currentSiblingIndex - 1 + siblingVideos.count) % siblingVideos.count
        open(url: siblingVideos[prevIdx], autoPlay: true)
    }

    private func handlePlaybackEnded() {
        guard !isScrubbing else { return }
        if AppSettings.shared.loopPlayback {
            seek(to: 0)
            play()
        } else {
            isPlaying = false
        }
    }

    private func setupTimeObserver() {
        let interval = CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600)
        timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] cmTime in
            Task { @MainActor [weak self] in
                guard let self, !self.isScrubbing else { return }
                let sec = cmTime.seconds
                if sec.isFinite && sec >= 0 {
                    self.currentTime = sec
                }
            }
        }
    }

    /// Frame fetch called from MTKView draw loop (always runs on main thread).
    private nonisolated func copyCurrentPixelBuffer() -> CVPixelBuffer? {
        guard let output = self.videoOutput else { return nil }
        let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
        guard itemTime.isValid, output.hasNewPixelBuffer(forItemTime: itemTime) else {
            return nil
        }
        return output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil)
    }

    private func copyPixelBufferForced() -> CVPixelBuffer? {
        guard let output = videoOutput else { return nil }
        let t = player.currentTime()
        guard t.isValid else { return nil }
        return output.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: nil)
    }

    private func refreshSiblings(for url: URL) {
        let dir = url.deletingLastPathComponent()
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            siblingVideos = [url]
            currentSiblingIndex = 0
            return
        }

        let videos = contents
            .filter { Self.supportedVideoExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        siblingVideos = videos.isEmpty ? [url] : videos
        let targetPath = url.standardizedFileURL.path
        currentSiblingIndex = siblingVideos.firstIndex(where: { $0.standardizedFileURL.path == targetPath }) ?? 0
    }

    private static func chooseOptimalPixelFormat(codec: String, bitDepth: Int, isFullRange: Bool) -> OSType {
        let lower = codec.lowercased()
        // ProRes 422 family -> 10-bit 4:2:2 bi-planar
        if lower.hasPrefix("apch") || lower.hasPrefix("apcn") || lower.hasPrefix("apcs") || lower.hasPrefix("apco") {
            return isFullRange
                ? kCVPixelFormatType_422YpCbCr10BiPlanarFullRange
                : kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange
        }
        // 10-bit HEVC / H.264 -> 10-bit 4:2:0 bi-planar
        if bitDepth >= 10 {
            return isFullRange
                ? kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
                : kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        }
        // Standard 8-bit -> 8-bit 4:2:0 bi-planar
        return isFullRange
            ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    }

    private static func rotationDegrees(from transform: CGAffineTransform) -> Int32 {
        let angle = atan2(transform.b, transform.a) * 180.0 / .pi
        let rounded = Int(round(angle))
        switch (rounded % 360 + 360) % 360 {
        case 90: return 90
        case 180: return 180
        case 270: return 270
        default: return 0
        }
    }

    private static func fourCCString(_ code: FourCharCode) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF)
        ]
        return String(bytes: bytes, encoding: .ascii) ?? "\(code)"
    }

    private static func readableColorTag(_ raw: String) -> String {
        if raw.contains("2020") { return "BT.2020" }
        if raw.contains("709") { return "BT.709" }
        if raw.contains("601") { return "BT.601" }
        if raw.contains("HLG") { return "HLG" }
        if raw.contains("PQ") || raw.contains("2084") { return "PQ" }
        if raw.contains("P3") { return "Display P3" }
        return raw
    }
}
