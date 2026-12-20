import XCTest
import Metal
@testable import LogPlayer

final class LogPlayerTests: XCTestCase {

    private var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // LogPlayerTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // LogPlayer
    }

    // MARK: - 1. Real Nikon Z8 N-Log MOV & Official .cube LUT

    func testParseRealNikonNLogCubeLUT() throws {
        let lutURL = repoRoot.appendingPathComponent("Resources/LUTs/N-Log_BT2020_to_REC709_BT1886_size_33.cube")
        guard FileManager.default.fileExists(atPath: lutURL.path) else {
            throw XCTSkip("Optional Nikon .cube LUT not present")
        }
        let lut = try CubeLUT.parse(contentsOf: lutURL)

        XCTAssertEqual(lut.size, 33)
        XCTAssertEqual(lut.rgbaData.count, 33 * 33 * 33 * 4)

        let black = lut.lookup(rgb: SIMD3<Float>(0, 0, 0))
        XCTAssertEqual(black.x, 0, accuracy: 0.001)

        let mid = lut.lookup(rgb: SIMD3<Float>(0.40, 0.40, 0.40))
        XCTAssertGreaterThan(mid.x, 0.2)
        XCTAssertLessThan(mid.x, 0.85)
        XCTAssertEqual(mid.x, mid.y, accuracy: 0.05)

        let white = lut.lookup(rgb: SIMD3<Float>(1, 1, 1))
        XCTAssertGreaterThan(white.x, 0.95)
    }

    func testInspectRealNikonZ8NLogMOV() throws {
        let movURL = repoRoot.appendingPathComponent("Z8V_9418.MOV")
        guard FileManager.default.fileExists(atPath: movURL.path) else {
            throw XCTSkip("Local sample Z8V_9418.MOV not present")
        }

        let start = CFAbsoluteTimeGetCurrent()
        let meta = LogMetadataParser.inspect(url: movURL)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0

        XCTAssertTrue(meta.isLog)
        XCTAssertEqual(meta.logProfile, .nikonNLog)
        XCTAssertEqual(meta.model, "NIKON Z 8")
        XCTAssertEqual(meta.width, 3840)
        XCTAssertEqual(meta.height, 2160)
        XCTAssertEqual(meta.bitDepth, 10)
        XCTAssertEqual(meta.iso, 800)
        XCTAssertTrue(meta.lensModel?.contains("NIKKOR Z 600mm") ?? false)
        XCTAssertLessThan(elapsedMs, 50.0)
    }

    // MARK: - 2. Multi-Brand Synthetic Container Tests

    func testDetectSonySLog3EmbeddedXML() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <NonRealTimeMeta xmlns="urn:schemas-professionalDisc:nonRealTimeMeta:ver.2.00">
            <Device manufacturer="Sony" modelName="ILME-FX3"/>
            <Lens modelName="FE 24-70mm F2.8 GM II"/>
            <AcquisitionRecord>
                <Group name="CameraUnitMetadataSet">
                    <Item name="CaptureGammaEquation" value="s-log3-cine"/>
                    <Item name="CaptureColorPrimaries" value="s-gamut3-cine"/>
                </Group>
            </AcquisitionRecord>
        </NonRealTimeMeta>
        """.data(using: .utf8)!

        var uuidPayload = Data(repeating: 0x33, count: 16)
        uuidPayload.append(xml)
        let movData = makeAtom("moov", payload: makeAtom("uuid", payload: uuidPayload))

        let meta = LogMetadataParser.inspect(data: movData, filename: "C0001.MP4")
        XCTAssertTrue(meta.isLog)
        XCTAssertEqual(meta.logProfile, .sonySLog3)
        XCTAssertEqual(meta.make, "Sony")
        XCTAssertEqual(meta.model, "ILME-FX3")
        XCTAssertEqual(meta.colorGamut, "S-Gamut3.Cine")
        XCTAssertEqual(meta.lensModel, "FE 24-70mm F2.8 GM II")
    }

    func testDetectAppleLogQuickTimeMeta() {
        let keysPayload = makeQTKeys([
            "com.apple.quicktime.make",
            "com.apple.quicktime.model",
            "com.apple.proapps.customgamma"
        ])
        let ilstPayload = makeQTIlst([
            (1, "Apple"),
            (2, "iPhone 16 Pro"),
            (3, "com.apple.rec2020.apple-log")
        ])

        var metaPayload = Data(repeating: 0, count: 4) // version/flags
        metaPayload.append(makeAtom("keys", payload: keysPayload))
        metaPayload.append(makeAtom("ilst", payload: ilstPayload))
        let movData = makeAtom("moov", payload: makeAtom("meta", payload: metaPayload))

        let meta = LogMetadataParser.inspect(data: movData, filename: "IMG_1234.MOV")
        XCTAssertTrue(meta.isLog)
        XCTAssertEqual(meta.logProfile, .appleLog)
        XCTAssertEqual(meta.make, "Apple")
        XCTAssertEqual(meta.model, "iPhone 16 Pro")
        XCTAssertEqual(meta.colorGamut, "BT.2020")
    }

    func testDetectCanonCLog3UUID() {
        let canonUUID: [UInt8] = [
            0x85, 0xc0, 0xb6, 0x87, 0x82, 0x0f, 0x11, 0xe0,
            0x81, 0x11, 0xf4, 0xce, 0x46, 0x2b, 0x6a, 0x48
        ]
        var uuidPayload = Data(canonUUID)
        let cncv = makeAtom("CNCV", payload: "Canon EOS R5 - Canon Log 3\0".data(using: .isoLatin1)!)
        uuidPayload.append(cncv)
        let movData = makeAtom("moov", payload: makeAtom("udta", payload: makeAtom("uuid", payload: uuidPayload)))

        let meta = LogMetadataParser.inspect(data: movData, filename: "MVI_0042.MP4")
        XCTAssertTrue(meta.isLog)
        XCTAssertEqual(meta.logProfile, .canonCLog3)
        XCTAssertEqual(meta.make, "Canon")
        XCTAssertEqual(meta.model, "Canon EOS R5")
    }

    func testDetectFujifilmFLog2MVTG() {
        // Build a valid TIFF -> ExifIFD -> FUJIFILM MakerNote containing tag 0x3803 = 0x30 (F-Log2)
        // Layout inside TIFF (little-endian):
        // 0..7:   II*\0 + offset to IFD0 (8)
        // 8..25:  IFD0 (1 entry: 0x8769 ExifIFD -> offset 26) + nextIFD(0)
        // 26..43: ExifIFD (1 entry: 0x927C MakerNote -> offset 44, len 30) + nextIFD(0)
        // 44..73: "FUJIFILM" (8B) + ifdOffset=12 (4B) + MakerNote IFD (1 entry: 0x3803 VideoRecordingMode = 0x30)
        var tiff = Data()
        tiff.append(contentsOf: [0x49, 0x49, 0x2A, 0x00]) // II*\0
        appendU32LE(&tiff, 8) // IFD0 offset

        // IFD0 at 8
        appendU16LE(&tiff, 1) // 1 entry
        appendU16LE(&tiff, 0x8769) // ExifIFD
        appendU16LE(&tiff, 4)      // LONG
        appendU32LE(&tiff, 1)      // count
        appendU32LE(&tiff, 26)     // offset to ExifIFD
        appendU32LE(&tiff, 0)      // next IFD

        // ExifIFD at 26
        appendU16LE(&tiff, 1) // 1 entry
        appendU16LE(&tiff, 0x927C) // MakerNote
        appendU16LE(&tiff, 7)      // UNDEFINED
        appendU32LE(&tiff, 30)     // length
        appendU32LE(&tiff, 44)     // offset to MakerNote
        appendU32LE(&tiff, 0)      // next IFD

        // Fujifilm MakerNote at 44 (30 bytes)
        tiff.append("FUJIFILM".data(using: .isoLatin1)!)
        appendU32LE(&tiff, 12) // IFD offset relative to "FUJIFILM" start
        appendU16LE(&tiff, 1)  // 1 entry
        appendU16LE(&tiff, 0x3803) // VideoRecordingMode
        appendU16LE(&tiff, 3)      // SHORT
        appendU32LE(&tiff, 1)      // count
        appendU16LE(&tiff, 0x0030) // 0x30 = F-Log2
        appendU16LE(&tiff, 0)      // padding
        appendU32LE(&tiff, 0)      // next IFD

        var mvtgPayload = Data(repeating: 0, count: 16)
        mvtgPayload.append(tiff)
        let movData = makeAtom("moov", payload: makeAtom("udta", payload: makeAtom("MVTG", payload: mvtgPayload)))

        let meta = LogMetadataParser.inspect(data: movData, filename: "DSCF0100.MOV")
        XCTAssertTrue(meta.isLog)
        XCTAssertEqual(meta.logProfile, .fujiFLog2)
        XCTAssertEqual(meta.make, "FUJIFILM")
    }

    // MARK: - 3. Built-in Mathematical 3D LUT Verification (All 5 Brands)

    func testAllBuiltInMathematicalLUTs() {
        // Middle gray signal values (18% reflectance) for each official camera Log whitepaper
        let midGrayChecks: [(String, Float)] = [
            (BuiltInLUTID.nikonNLog,     0.364),
            (BuiltInLUTID.sonySLog3Cine, 0.411),
            (BuiltInLUTID.sonySLog3,     0.411),
            (BuiltInLUTID.canonCLog,     0.328),
            (BuiltInLUTID.canonCLog2,    0.398),
            (BuiltInLUTID.canonCLog3,    0.331),
            (BuiltInLUTID.appleLog,      0.488),
            (BuiltInLUTID.fujiFLog,      0.459),
            (BuiltInLUTID.fujiFLog2,     0.391)
        ]

        for (lutID, grayIn) in midGrayChecks {
            guard let lut = BuiltInLUTGenerator.generate(id: lutID, size: 33) else {
                XCTFail("Failed to generate built-in LUT: \(lutID)")
                continue
            }
            XCTAssertEqual(lut.size, 33)
            XCTAssertEqual(lut.rgbaData.count, 33 * 33 * 33 * 4)

            // Neutral 18% middle gray should decode to neutral ~0.38..0.58 in Rec.709
            let midOut = lut.lookup(rgb: SIMD3<Float>(grayIn, grayIn, grayIn))
            XCTAssertGreaterThan(midOut.x, 0.35, "\(lutID) mid-gray too dark: \(midOut.x)")
            XCTAssertLessThan(midOut.x, 0.62, "\(lutID) mid-gray too bright: \(midOut.x)")
            XCTAssertEqual(midOut.x, midOut.y, accuracy: 0.015, "\(lutID) mid-gray should remain neutral")
            XCTAssertEqual(midOut.y, midOut.z, accuracy: 0.015, "\(lutID) mid-gray should remain neutral")

            // Highlights should remain bounded <= 1.0 and bright
            let whiteOut = lut.lookup(rgb: SIMD3<Float>(0.95, 0.95, 0.95))
            XCTAssertGreaterThan(whiteOut.x, 0.85, "\(lutID) highlight too low: \(whiteOut.x)")
            XCTAssertLessThanOrEqual(whiteOut.x, 1.0)
        }
    }

    @MainActor
    func testPerProfileLUTMappingResolution() {
        let settings = AppSettings.shared
        let original = settings.profileLUTMapping
        defer { settings.profileLUTMapping = original }

        settings.resetAllProfileMappings()
        XCTAssertEqual(settings.resolvedLUTID(for: .sonySLog3), BuiltInLUTID.sonySLog3Cine)
        XCTAssertEqual(settings.resolvedLUTID(for: .appleLog), BuiltInLUTID.appleLog)
        XCTAssertEqual(settings.resolvedLUTID(for: .canonCLog3), BuiltInLUTID.canonCLog3)
        XCTAssertEqual(settings.resolvedLUTID(for: .fujiFLog2), BuiltInLUTID.fujiFLog2)

        // Custom override persists and resolves
        settings.setDefaultLUT(BuiltInLUTID.sonySLog3, for: .sonySLog3)
        XCTAssertEqual(settings.resolvedLUTID(for: .sonySLog3), BuiltInLUTID.sonySLog3)
    }

    func testMetalRendererShaderAnd3DLUTTexture() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw XCTSkip("No Metal GPU available in headless test environment")
        }
        let renderer = MetalVideoRenderer(device: device)
        XCTAssertNotNil(renderer, "Embedded MSL shaders should compile cleanly on macOS Metal GPU")

        let lut = try XCTUnwrap(BuiltInLUTGenerator.generate(id: BuiltInLUTID.appleLog, size: 33))
        let tex = try XCTUnwrap(lut.makeMetalTexture(device: device))
        XCTAssertEqual(tex.pixelFormat, .rgba16Float)
        XCTAssertEqual(tex.width, 33)
        XCTAssertEqual(tex.height, 33)
        XCTAssertEqual(tex.depth, 33)
    }

    func testFinderSortSpecSizeAndNameOrder() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LogPlayerSortTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let a = tmpDir.appendingPathComponent("A_small.mov")
        let b = tmpDir.appendingPathComponent("B_large.mov")
        let c = tmpDir.appendingPathComponent("C_medium.mov")
        try Data(repeating: 0, count: 100).write(to: a)
        try Data(repeating: 0, count: 5000).write(to: b)
        try Data(repeating: 0, count: 1000).write(to: c)

        let bySizeDesc = FinderSortSpec(field: .size, ascending: false).sort(urls: [a, b, c])
        XCTAssertEqual(bySizeDesc.map(\.lastPathComponent), ["B_large.mov", "C_medium.mov", "A_small.mov"])

        let bySizeAsc = FinderSortSpec(field: .size, ascending: true).sort(urls: [a, b, c])
        XCTAssertEqual(bySizeAsc.map(\.lastPathComponent), ["A_small.mov", "C_medium.mov", "B_large.mov"])

        let byNameDesc = FinderSortSpec(field: .name, ascending: false).sort(urls: [a, b, c])
        XCTAssertEqual(byNameDesc.map(\.lastPathComponent), ["C_medium.mov", "B_large.mov", "A_small.mov"])
    }

    func testFinderSortColumnNameMapping() {
        XCTAssertEqual(FinderSelectionMonitor.mapSortColumnName("size column"), .size)
        XCTAssertEqual(FinderSelectionMonitor.mapSortColumnName("大小"), .size)
        XCTAssertEqual(FinderSelectionMonitor.mapSortColumnName("modification date column"), .dateModified)
        XCTAssertEqual(FinderSelectionMonitor.mapSortColumnName("修改日期"), .dateModified)
        XCTAssertEqual(FinderSelectionMonitor.mapSortColumnName("creation date column"), .dateCreated)
        XCTAssertEqual(FinderSelectionMonitor.mapSortColumnName("创建日期"), .dateCreated)
        XCTAssertEqual(FinderSelectionMonitor.mapSortColumnName("添加日期"), .dateAdded)
        XCTAssertEqual(FinderSelectionMonitor.mapSortColumnName("种类"), .kind)
        XCTAssertEqual(FinderSelectionMonitor.mapSortColumnName("name column"), .name)
        XCTAssertEqual(FinderSelectionMonitor.mapSortColumnName("名称"), .name)
    }

    @MainActor
    func testVideoPlayerPreservesCustomFinderSiblingOrderAndStop() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LogPlayerNavTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let a = tmpDir.appendingPathComponent("A_small.mov")
        let b = tmpDir.appendingPathComponent("B_large.mov")
        let c = tmpDir.appendingPathComponent("C_medium.mov")
        try Data(repeating: 0, count: 100).write(to: a)
        try Data(repeating: 0, count: 5000).write(to: b)
        try Data(repeating: 0, count: 1000).write(to: c)

        let sizeDescOrder = FinderSortSpec(field: .size, ascending: false).sort(urls: [a, b, c])
        XCTAssertEqual(sizeDescOrder.map(\.lastPathComponent), ["B_large.mov", "C_medium.mov", "A_small.mov"])

        let controller = VideoPlayerController()
        controller.open(url: b, autoPlay: false, customSiblings: sizeDescOrder)
        XCTAssertEqual(controller.currentURL?.lastPathComponent, "B_large.mov")
        XCTAssertEqual(controller.currentSiblingIndex, 0)

        // Next video MUST follow Size descending (C_medium.mov), NOT filename order
        XCTAssertTrue(controller.openNextVideo(wrap: false))
        XCTAssertEqual(controller.currentURL?.lastPathComponent, "C_medium.mov")
        XCTAssertEqual(controller.currentSiblingIndex, 1)

        XCTAssertTrue(controller.openNextVideo(wrap: false))
        XCTAssertEqual(controller.currentURL?.lastPathComponent, "A_small.mov")
        XCTAssertEqual(controller.currentSiblingIndex, 2)

        // Quick Look non-wrapping navigation stops cleanly at the last video
        XCTAssertFalse(controller.openNextVideo(wrap: false))
        XCTAssertEqual(controller.currentURL?.lastPathComponent, "A_small.mov")
        XCTAssertEqual(controller.currentSiblingIndex, 2)

        XCTAssertTrue(controller.openPreviousVideo(wrap: false))
        XCTAssertEqual(controller.currentURL?.lastPathComponent, "C_medium.mov")
        XCTAssertEqual(controller.currentSiblingIndex, 1)

        XCTAssertTrue(controller.openPreviousVideo(wrap: false))
        XCTAssertEqual(controller.currentURL?.lastPathComponent, "B_large.mov")
        XCTAssertEqual(controller.currentSiblingIndex, 0)

        // Stops cleanly at the first video without wrapping
        XCTAssertFalse(controller.openPreviousVideo(wrap: false))
        XCTAssertEqual(controller.currentURL?.lastPathComponent, "B_large.mov")

        controller.stop()
        XCTAssertFalse(controller.isPlaying)
        XCTAssertFalse(controller.isLoaded)
        controller.cleanup()
    }

    // MARK: - Binary Test Fixture Builders

    private func makeAtom(_ fourCC: String, payload: Data) -> Data {
        var out = Data()
        var size = UInt32(payload.count + 8).bigEndian
        withUnsafeBytes(of: &size) { out.append(contentsOf: $0) }
        out.append(fourCC.data(using: .isoLatin1)!)
        out.append(payload)
        return out
    }

    private func makeQTKeys(_ keys: [String]) -> Data {
        var out = Data(repeating: 0, count: 4) // version/flags
        var count = UInt32(keys.count).bigEndian
        withUnsafeBytes(of: &count) { out.append(contentsOf: $0) }
        for k in keys {
            let bytes = k.data(using: .utf8)!
            var sz = UInt32(bytes.count + 8).bigEndian
            withUnsafeBytes(of: &sz) { out.append(contentsOf: $0) }
            out.append("mdta".data(using: .isoLatin1)!)
            out.append(bytes)
        }
        return out
    }

    private func makeQTIlst(_ entries: [(Int, String)]) -> Data {
        var out = Data()
        for (idx, val) in entries {
            let valBytes = val.data(using: .utf8)!
            var dataPayload = Data()
            var dataType = UInt32(1).bigEndian // UTF-8
            var locale = UInt32(0).bigEndian
            withUnsafeBytes(of: &dataType) { dataPayload.append(contentsOf: $0) }
            withUnsafeBytes(of: &locale) { dataPayload.append(contentsOf: $0) }
            dataPayload.append(valBytes)

            let dataAtom = makeAtom("data", payload: dataPayload)
            var itemSize = UInt32(dataAtom.count + 8).bigEndian
            var keyIdx = UInt32(idx).bigEndian
            withUnsafeBytes(of: &itemSize) { out.append(contentsOf: $0) }
            withUnsafeBytes(of: &keyIdx) { out.append(contentsOf: $0) }
            out.append(dataAtom)
        }
        return out
    }

    private func appendU16LE(_ data: inout Data, _ v: UInt16) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private func appendU32LE(_ data: inout Data, _ v: UInt32) {
        var le = v.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
