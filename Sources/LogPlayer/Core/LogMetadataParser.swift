import Foundation

/// Supported camera Log & tone profiles recognized by LogPlayer.
public enum LogProfile: String, CaseIterable, Identifiable, Codable, Sendable {
    case nikonNLog   = "nikon_nlog"
    case sonySLog3   = "sony_slog3"
    case canonCLog   = "canon_clog"
    case canonCLog2  = "canon_clog2"
    case canonCLog3  = "canon_clog3"
    case appleLog    = "apple_log"
    case fujiFLog    = "fuji_flog"
    case fujiFLog2   = "fuji_flog2"
    case hlg         = "hlg"
    case sdr         = "sdr"
    case unknown     = "unknown"

    public var id: String { rawValue }

    /// All profiles that represent logarithmic camera footage and support per-profile LUT mapping.
    public static let logProfiles: [LogProfile] = [
        .nikonNLog,
        .sonySLog3,
        .canonCLog,
        .canonCLog2,
        .canonCLog3,
        .appleLog,
        .fujiFLog,
        .fujiFLog2
    ]

    public var isLog: Bool {
        switch self {
        case .nikonNLog, .sonySLog3, .canonCLog, .canonCLog2, .canonCLog3, .appleLog, .fujiFLog, .fujiFLog2:
            return true
        case .hlg, .sdr, .unknown:
            return false
        }
    }

    public var displayName: String {
        switch self {
        case .nikonNLog:  return "Nikon N-Log"
        case .sonySLog3:  return "Sony S-Log3"
        case .canonCLog:  return "Canon C-Log"
        case .canonCLog2: return "Canon C-Log2"
        case .canonCLog3: return "Canon C-Log3"
        case .appleLog:   return "Apple Log"
        case .fujiFLog:   return "Fujifilm F-Log"
        case .fujiFLog2:  return "Fujifilm F-Log2"
        case .hlg:        return "HLG"
        case .sdr:        return "SDR"
        case .unknown:    return "Standard"
        }
    }

    public var shortBadge: String {
        switch self {
        case .nikonNLog:  return "N-LOG"
        case .sonySLog3:  return "S-LOG3"
        case .canonCLog:  return "C-LOG"
        case .canonCLog2: return "C-LOG2"
        case .canonCLog3: return "C-LOG3"
        case .appleLog:   return "APPLE LOG"
        case .fujiFLog:   return "F-LOG"
        case .fujiFLog2:  return "F-LOG2"
        case .hlg:        return "HLG"
        case .sdr:        return "SDR"
        case .unknown:    return "STANDARD"
        }
    }

    public var brandName: String {
        switch self {
        case .nikonNLog:                       return "Nikon"
        case .sonySLog3:                       return "Sony"
        case .canonCLog, .canonCLog2, .canonCLog3: return "Canon"
        case .appleLog:                        return "Apple"
        case .fujiFLog, .fujiFLog2:            return "Fujifilm"
        case .hlg, .sdr, .unknown:             return ""
        }
    }

    public var defaultBuiltInLUTID: String {
        switch self {
        case .nikonNLog:  return BuiltInLUTID.nikonNLog
        case .sonySLog3:  return BuiltInLUTID.sonySLog3Cine
        case .canonCLog:  return BuiltInLUTID.canonCLog
        case .canonCLog2: return BuiltInLUTID.canonCLog2
        case .canonCLog3: return BuiltInLUTID.canonCLog3
        case .appleLog:   return BuiltInLUTID.appleLog
        case .fujiFLog:   return BuiltInLUTID.fujiFLog
        case .fujiFLog2:  return BuiltInLUTID.fujiFLog2
        case .hlg, .sdr, .unknown:
            return BuiltInLUTID.nikonNLog
        }
    }
}

public struct VideoLogMetadata: Sendable {
    public var logProfile: LogProfile = .unknown
    public var detectionReason: String = "未检测到 Log 元数据"
    public var colorGamut: String?

    public var make: String?
    public var model: String?
    public var firmware: String?
    public var lensModel: String?
    public var captureDate: String?
    public var pictureControlName: String?

    public var width: Int?
    public var height: Int?
    public var fps: Double?
    public var bitDepth: Int?
    public var iso: Int?
    public var aperture: Double?
    public var shutterSpeed: (Int, Int)?
    public var focalLength: Double?
    public var exposureBias: Double?

    public var isLog: Bool { logProfile.isLog }
    public var isNLog: Bool { logProfile == .nikonNLog }
    public var isNikonFile: Bool { (make?.localizedCaseInsensitiveContains("NIKON") ?? false) || logProfile == .nikonNLog }

    public var formattedShutter: String? {
        guard let (num, den) = shutterSpeed, num > 0, den > 0 else { return nil }
        let seconds = Double(num) / Double(den)
        if seconds >= 1.0 {
            return String(format: "%.1fs", seconds)
        } else {
            let recip = Int(round(1.0 / seconds))
            return "1/\(recip)s"
        }
    }

    public var formattedFPS: String? {
        guard let fps, fps > 0 else { return nil }
        if abs(fps - round(fps)) < 0.05 {
            return String(format: "%.0ffps", round(fps))
        }
        return String(format: "%.2ffps", fps)
    }

    public var compactSummary: String {
        var parts: [String] = []
        if let model {
            let clean = model
                .replacingOccurrences(of: "NIKON ", with: "")
                .replacingOccurrences(of: "Canon ", with: "")
                .replacingOccurrences(of: "FUJIFILM ", with: "")
                .replacingOccurrences(of: "SONY ", with: "")
            parts.append(clean)
        }
        if let w = width, let h = height {
            if w >= 7600 { parts.append("8K") }
            else if w >= 3800 { parts.append("4K") }
            else if w >= 1900 { parts.append("1080p") }
            else { parts.append("\(w)×\(h)") }
        }
        if let fpsStr = formattedFPS {
            parts.append(fpsStr)
        }
        if let bitDepth {
            parts.append("\(bitDepth)-bit")
        }
        if let iso {
            parts.append("ISO \(iso)")
        }
        if let gamut = colorGamut, !gamut.isEmpty {
            parts.append(gamut)
        }
        return parts.joined(separator: " · ")
    }
}

/// High-speed multi-brand QuickTime / MP4 metadata parser supporting:
/// - Nikon N-Log (`moov/udta/NCDT/NCTG`: `MovieToneMap`, `PictureControlData`)
/// - Sony S-Log3 (embedded `uuid`/`meta` `NonRealTimeMeta` XML & sidecar `M01.XML` / `.XML`)
/// - Apple Log (QuickTime `meta` `keys`/`ilst`: `com.apple.proapps.customgamma` = `com.apple.rec2020.apple-log`)
/// - Canon C-Log / C-Log2 / C-Log3 (Canon `uuid` / `CMT3` / `CNOP` / `CNTH` / QuickTime `meta`)
/// - Fujifilm F-Log / F-Log2 (`MVTG` TIFF/Exif MakerNote tag `0x3803` `VideoRecordingMode` & QuickTime `meta`)
///
/// Seeks directly over `mdat` so even 50 GB video files are inspected in ~1–2 ms.
public enum LogMetadataParser {

    public static func inspect(url: URL) -> VideoLogMetadata {
        var meta = VideoLogMetadata()

        if let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            let fileSize = (try? handle.seekToEnd()) ?? 0
            if fileSize >= 16 {
                parseContainer(handle: handle, start: 0, end: fileSize, depth: 0, meta: &meta)
            }
        }

        // Sony XAVC sidecar XML fallback (e.g. C0001M01.XML or C0001.XML next to C0001.MP4)
        if !meta.isLog {
            inspectSonySidecarXML(for: url, meta: &meta)
        }

        // Filename fallback for transcoded / proxy clips where camera atoms were stripped
        if !meta.isLog {
            detectFromFilename(url: url, meta: &meta)
        }

        return meta
    }

    /// Ultra-fast boolean check suitable for Finder Spacebar Quick Look interception.
    public static func isLogVideo(url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        guard ["mov", "mp4", "m4v"].contains(ext) else { return false }
        return inspect(url: url).isLog
    }

    /// Inspects raw in-memory QuickTime / MP4 bytes (handy for unit tests across all brands).
    public static func inspect(data: Data, filename: String = "clip.mov") -> VideoLogMetadata {
        var meta = VideoLogMetadata()
        parseContainerData(data: data, start: 0, end: data.count, depth: 0, meta: &meta)
        if !meta.isLog {
            detectFromFilename(url: URL(fileURLWithPath: filename), meta: &meta)
        }
        return meta
    }

    // MARK: - Atom Traversal (FileHandle)

    private static let containerAtoms: Set<String> = [
        "moov", "trak", "mdia", "udta", "NCDT", "CNTH"
    ]

    private static func parseContainer(
        handle: FileHandle,
        start: UInt64,
        end: UInt64,
        depth: Int,
        meta: inout VideoLogMetadata
    ) {
        guard depth < 6 else { return }
        var pos = start

        while pos + 8 <= end {
            do {
                try handle.seek(toOffset: pos)
            } catch {
                break
            }

            guard let header = try? handle.read(upToCount: 8), header.count == 8 else {
                break
            }

            let rawSize = UInt64(readUInt32BE(header, at: 0))
            let atomType = String(bytes: header[4..<8], encoding: .isoLatin1) ?? ""

            var headerLen: UInt64 = 8
            var atomSize: UInt64 = rawSize

            if rawSize == 1 {
                guard let extHeader = try? handle.read(upToCount: 8), extHeader.count == 8 else {
                    break
                }
                atomSize = readUInt64BE(extHeader, at: 0)
                headerLen = 16
            } else if rawSize == 0 {
                atomSize = end - pos
            }

            if atomSize < headerLen || pos + atomSize > end {
                break
            }

            let payloadStart = pos + headerLen
            let payloadLen = atomSize - headerLen

            handleAtom(
                atomType: atomType,
                payloadLen: payloadLen,
                depth: depth,
                meta: &meta,
                readPayload: { limit in
                    let count = Int(min(payloadLen, UInt64(limit)))
                    guard count > 0 else { return nil }
                    try? handle.seek(toOffset: payloadStart)
                    return try? handle.read(upToCount: count)
                },
                descend: { subStartOffset, subMeta in
                    parseContainer(
                        handle: handle,
                        start: payloadStart + subStartOffset,
                        end: pos + atomSize,
                        depth: depth + 1,
                        meta: &subMeta
                    )
                }
            )

            pos += atomSize
        }
    }

    private static func parseContainerData(
        data: Data,
        start: Int,
        end: Int,
        depth: Int,
        meta: inout VideoLogMetadata
    ) {
        guard depth < 6 else { return }
        var pos = start

        while pos + 8 <= end {
            let rawSize = Int(readUInt32BE(data, at: pos))
            let atomType = String(bytes: data[(pos + 4)..<(pos + 8)], encoding: .isoLatin1) ?? ""

            var headerLen = 8
            var atomSize = rawSize
            if rawSize == 1, pos + 16 <= end {
                atomSize = Int(readUInt64BE(data, at: pos + 8))
                headerLen = 16
            } else if rawSize == 0 {
                atomSize = end - pos
            }

            if atomSize < headerLen || pos + atomSize > end {
                break
            }

            let payloadStart = pos + headerLen
            let payloadLen = UInt64(atomSize - headerLen)

            handleAtom(
                atomType: atomType,
                payloadLen: payloadLen,
                depth: depth,
                meta: &meta,
                readPayload: { limit in
                    let count = min(Int(payloadLen), limit)
                    guard count > 0 else { return nil }
                    return Data(data[payloadStart..<(payloadStart + count)])
                },
                descend: { subStartOffset, subMeta in
                    parseContainerData(
                        data: data,
                        start: payloadStart + Int(subStartOffset),
                        end: pos + atomSize,
                        depth: depth + 1,
                        meta: &subMeta
                    )
                }
            )

            pos += atomSize
        }
    }

    private static func handleAtom(
        atomType: String,
        payloadLen: UInt64,
        depth: Int,
        meta: inout VideoLogMetadata,
        readPayload: (Int) -> Data?,
        descend: (UInt64, inout VideoLogMetadata) -> Void
    ) {
        switch atomType {
        case "ftyp":
            if let data = readPayload(512), let str = String(bytes: data, encoding: .isoLatin1) {
                if str.contains("niko") && meta.make == nil {
                    meta.make = "NIKON CORPORATION"
                } else if str.contains("XAVC") && meta.make == nil {
                    meta.make = "Sony"
                } else if str.contains("CAEP") && meta.make == nil {
                    meta.make = "Canon"
                }
            }

        case "NCHD":
            if let data = readPayload(128), let str = String(bytes: data, encoding: .isoLatin1), str.contains("Nikon") {
                meta.make = meta.make ?? "NIKON CORPORATION"
            }

        case "NCTG":
            if payloadLen <= 2 * 1024 * 1024, let data = readPayload(Int(payloadLen)) {
                parseNikonNCTG(data: data, meta: &meta)
            }

        case "meta":
            // QuickTime `meta` can be either fullbox (4-byte version/flags before children) or raw container.
            // Parse the entire `meta` payload up to 512 KB for QuickTime `keys` + `ilst` (Apple Log, Canon, Fujifilm, Sony XML).
            if payloadLen <= 512 * 1024, let data = readPayload(Int(payloadLen)) {
                parseQuickTimeMeta(data: data, meta: &meta)
            }

        case "uuid":
            // Sony XAVC NonRealTimeMeta XML OR Canon UUID (`85c0b687-820f-11e0-8111-f4ce462b6a48`)
            if payloadLen >= 16 && payloadLen <= 2 * 1024 * 1024, let data = readPayload(Int(payloadLen)) {
                parseUUIDAtom(data: data, meta: &meta)
            }

        case "xml ":
            if payloadLen <= 512 * 1024, let data = readPayload(Int(payloadLen)) {
                parseSonyNonRealTimeXML(data: data, source: "嵌入式 XML 元数据", meta: &meta)
            }

        case "MVTG":
            // Fujifilm MOV MakerNote atom (TIFF/Exif structure with tag 0x3803 VideoRecordingMode)
            if payloadLen <= 1024 * 1024, let data = readPayload(Int(payloadLen)) {
                parseFujifilmMVTG(data: data, meta: &meta)
            }

        case "CNCV":
            if let data = readPayload(256), let str = String(bytes: data, encoding: .isoLatin1) {
                if str.localizedCaseInsensitiveContains("Canon") {
                    meta.make = meta.make ?? "Canon"
                }
                scanCanonTextSignatures(str, source: "Canon CNCV 元数据", meta: &meta)
            }

        case "CNOP", "CNDA", "CMT3":
            if payloadLen <= 1024 * 1024, let data = readPayload(Int(payloadLen)) {
                parseCanonAtom(atomType: atomType, data: data, meta: &meta)
            }

        case "free", "skip", "wide", "mdat":
            // Never read massive media payloads (`mdat`)!
            break

        default:
            if containerAtoms.contains(atomType) {
                descend(0, &meta)
            } else if atomType.hasPrefix("\u{00A9}") {
                // QuickTime copyright/metadata string atoms like ©mak, ©mod, ©swr
                if payloadLen <= 512, let data = readPayload(Int(payloadLen)) {
                    parseClassicQTStringAtom(atomType: atomType, data: data, meta: &meta)
                }
            }
        }
    }

    // MARK: - 1. Nikon NCDT / NCTG Parser

    private static func parseNikonNCTG(data: Data, meta: inout VideoLogMetadata) {
        let typeSizes: [UInt16: Int] = [
            1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8
        ]

        var pos = 0
        let total = data.count

        while pos + 8 <= total {
            let tag = readUInt32BE(data, at: pos)
            let type = readUInt16BE(data, at: pos + 4)
            let count = Int(readUInt16BE(data, at: pos + 6))
            let elemSize = typeSizes[type] ?? 1
            let byteCount = count * elemSize

            let valStart = pos + 8
            let valEnd = valStart + byteCount
            if valEnd > total || byteCount < 0 { break }

            let slice = data[valStart..<valEnd]

            switch tag {
            case 0x00000001:
                let s = decodeNullTerminatedString(slice)
                if !s.isEmpty { meta.make = s }
            case 0x00000002:
                let s = decodeNullTerminatedString(slice)
                if !s.isEmpty { meta.model = s }
            case 0x00000003:
                let s = decodeNullTerminatedString(slice)
                if !s.isEmpty { meta.firmware = s }
            case 0x00000011:
                let s = decodeNullTerminatedString(slice)
                if !s.isEmpty { meta.captureDate = s }
            case 0x00000016:
                if type == 5 && byteCount >= 8 {
                    let num = readUInt32BE(data, at: valStart)
                    let den = readUInt32BE(data, at: valStart + 4)
                    if den > 0 { meta.fps = Double(num) / Double(den) }
                }
            case 0x00000022:
                if type == 3 && byteCount >= 2 { meta.width = Int(readUInt16BE(data, at: valStart)) }
            case 0x00000023:
                if type == 3 && byteCount >= 2 { meta.height = Int(readUInt16BE(data, at: valStart)) }
            case 0x00000025:
                if type == 3 && byteCount >= 2 { meta.bitDepth = Int(readUInt16BE(data, at: valStart)) }
            case 0x00000026: // MovieToneMap: 0=SDR, 1=HLG, 2=N-Log
                if type == 3 && byteCount >= 2 {
                    switch readUInt16BE(data, at: valStart) {
                    case 0:
                        if !meta.isLog {
                            meta.logProfile = .sdr
                            meta.detectionReason = "尼康机内元数据：SDR"
                        }
                    case 1:
                        if !meta.isLog {
                            meta.logProfile = .hlg
                            meta.detectionReason = "尼康机内元数据：HLG"
                        }
                    case 2:
                        meta.logProfile = .nikonNLog
                        meta.colorGamut = "BT.2020"
                        meta.detectionReason = "尼康机内元数据：N-Log (MovieToneMap=2)"
                    default:
                        break
                    }
                }
            case 0x0110829a:
                if type == 5 && byteCount >= 8 {
                    meta.shutterSpeed = (Int(readUInt32BE(data, at: valStart)), Int(readUInt32BE(data, at: valStart + 4)))
                }
            case 0x0110829d:
                if type == 5 && byteCount >= 8 {
                    let num = readUInt32BE(data, at: valStart)
                    let den = readUInt32BE(data, at: valStart + 4)
                    if den > 0 { meta.aperture = Double(num) / Double(den) }
                }
            case 0x01108832:
                if type == 4 && byteCount >= 4 { meta.iso = Int(readUInt32BE(data, at: valStart)) }
                else if type == 3 && byteCount >= 2 { meta.iso = Int(readUInt16BE(data, at: valStart)) }
            case 0x01109204:
                if type == 10 && byteCount >= 8 {
                    let num = Int32(bitPattern: readUInt32BE(data, at: valStart))
                    let den = Int32(bitPattern: readUInt32BE(data, at: valStart + 4))
                    if den != 0 { meta.exposureBias = Double(num) / Double(den) }
                }
            case 0x0110920a:
                if type == 5 && byteCount >= 8 {
                    let num = readUInt32BE(data, at: valStart)
                    let den = readUInt32BE(data, at: valStart + 4)
                    if den > 0 { meta.focalLength = Double(num) / Double(den) }
                }
            case 0x0110a434:
                let s = decodeNullTerminatedString(slice)
                if !s.isEmpty { meta.lensModel = s }
            case 0x02000023:
                if let rawStr = String(bytes: slice, encoding: .isoLatin1) {
                    if rawStr.localizedCaseInsensitiveContains("N-LOG") {
                        meta.logProfile = .nikonNLog
                        meta.colorGamut = "BT.2020"
                        meta.pictureControlName = "N-LOG"
                        meta.detectionReason = "尼康机内元数据：N-Log (PictureControl)"
                    } else if slice.count > 8 {
                        let pc = decodeNullTerminatedString(slice.dropFirst(8))
                        if !pc.isEmpty { meta.pictureControlName = pc }
                    }
                }
            default:
                break
            }

            pos = valEnd
        }
    }

    // MARK: - 2. QuickTime `meta` (`keys` + `ilst`) Parser (Apple Log, Canon, Fujifilm, Sony)

    private static func parseQuickTimeMeta(data: Data, meta: inout VideoLogMetadata) {
        // Also check if `meta` directly wraps Sony XML (`xml ` box or inline `<NonRealTimeMeta`)
        if let str = String(bytes: data, encoding: .utf8) ?? String(bytes: data, encoding: .isoLatin1) {
            if str.contains("NonRealTimeMeta") || str.contains("CaptureGammaEquation") {
                parseSonyNonRealTimeXML(data: data, source: "Sony 嵌入式 meta XML", meta: &meta)
            }
        }

        // Determine if `meta` begins with a 4-byte fullbox version/flags header
        let startOffset: Int
        if data.count >= 12 {
            let tagAt0 = String(bytes: data[4..<8], encoding: .isoLatin1) ?? ""
            let tagAt4 = String(bytes: data[8..<12], encoding: .isoLatin1) ?? ""
            let knownMetaChildren: Set<String> = ["hdlr", "keys", "ilst", "xml ", "uuid"]
            if knownMetaChildren.contains(tagAt0) {
                startOffset = 0
            } else if knownMetaChildren.contains(tagAt4) {
                startOffset = 4
            } else {
                startOffset = 4
            }
        } else {
            return
        }

        var keys: [String] = []
        var ilstData: Data?

        var pos = startOffset
        while pos + 8 <= data.count {
            let size = Int(readUInt32BE(data, at: pos))
            let type = String(bytes: data[(pos + 4)..<(pos + 8)], encoding: .isoLatin1) ?? ""
            if size < 8 || pos + size > data.count { break }
            let payload = Data(data[(pos + 8)..<(pos + size)])

            if type == "keys" {
                keys = parseQTKeys(data: payload)
            } else if type == "ilst" {
                ilstData = payload
            } else if type == "xml " {
                parseSonyNonRealTimeXML(data: payload, source: "Sony 嵌入式 XML", meta: &meta)
            } else if type == "uuid" {
                parseUUIDAtom(data: payload, meta: &meta)
            }

            pos += size
        }

        if let ilstData, !keys.isEmpty {
            let kvPairs = parseQTIlst(data: ilstData, keys: keys)
            applyQuickTimeMetadataPairs(kvPairs, meta: &meta)
        }
    }

    private static func parseQTKeys(data: Data) -> [String] {
        // 4 bytes version/flags + 4 bytes entryCount
        guard data.count >= 8 else { return [] }
        let entryCount = Int(readUInt32BE(data, at: 4))
        var result: [String] = []
        var pos = 8
        for _ in 0..<min(entryCount, 512) {
            guard pos + 8 <= data.count else { break }
            let keySize = Int(readUInt32BE(data, at: pos))
            // bytes [pos+4..<pos+8] is namespace (e.g. "mdta")
            if keySize < 8 || pos + keySize > data.count { break }
            let nameSlice = data[(pos + 8)..<(pos + keySize)]
            let keyName = String(bytes: nameSlice, encoding: .utf8)
                ?? String(bytes: nameSlice, encoding: .isoLatin1)
                ?? ""
            result.append(keyName)
            pos += keySize
        }
        return result
    }

    private static func parseQTIlst(data: Data, keys: [String]) -> [(String, String)] {
        var pairs: [(String, String)] = []
        var pos = 0
        while pos + 8 <= data.count {
            let itemSize = Int(readUInt32BE(data, at: pos))
            let keyIndex1Based = Int(readUInt32BE(data, at: pos + 4))
            if itemSize < 8 || pos + itemSize > data.count { break }

            let itemEnd = pos + itemSize
            if keyIndex1Based >= 1 && keyIndex1Based <= keys.count {
                let key = keys[keyIndex1Based - 1]
                // Find child `data` atom inside ilst item
                var cPos = pos + 8
                while cPos + 8 <= itemEnd {
                    let cSize = Int(readUInt32BE(data, at: cPos))
                    let cType = String(bytes: data[(cPos + 4)..<(cPos + 8)], encoding: .isoLatin1) ?? ""
                    if cSize < 8 || cPos + cSize > itemEnd { break }
                    if cType == "data" && cSize >= 16 {
                        // 8 bytes header + 4 bytes type indicator + 4 bytes locale + value bytes
                        let dataType = readUInt32BE(data, at: cPos + 8)
                        let valSlice = data[(cPos + 16)..<(cPos + cSize)]
                        if dataType == 1 || dataType == 0 { // UTF-8 string
                            let str = decodeNullTerminatedString(valSlice)
                            if !str.isEmpty { pairs.append((key, str)) }
                        } else if dataType == 21 || dataType == 22 { // signed/unsigned int
                            if valSlice.count == 1 {
                                pairs.append((key, "\(valSlice[valSlice.startIndex])"))
                            } else if valSlice.count == 2 {
                                pairs.append((key, "\(readUInt16BE(data, at: cPos + 16))"))
                            } else if valSlice.count == 4 {
                                pairs.append((key, "\(readUInt32BE(data, at: cPos + 16))"))
                            }
                        }
                    }
                    cPos += cSize
                }
            }
            pos = itemEnd
        }
        return pairs
    }

    private static func applyQuickTimeMetadataPairs(_ pairs: [(String, String)], meta: inout VideoLogMetadata) {
        for (rawKey, val) in pairs {
            let key = rawKey.lowercased()
            let lowerVal = val.lowercased()

            // Camera info
            if key == "com.apple.quicktime.make" {
                meta.make = meta.make ?? val
            } else if key == "com.apple.quicktime.model" {
                meta.model = meta.model ?? val
            } else if key == "com.apple.quicktime.software" {
                meta.firmware = meta.firmware ?? val
            } else if key == "com.apple.quicktime.camera.lens_model" || key.contains("lens_model") || key.contains("lenstype") {
                meta.lensModel = meta.lensModel ?? val
            } else if key == "com.apple.quicktime.creationdate" {
                meta.captureDate = meta.captureDate ?? val
            }

            // Apple Log: `com.apple.proapps.customgamma` = `com.apple.rec2020.apple-log`
            if key.contains("customgamma") || key.contains("logprofile") || key.contains("colorprofile") || key.contains("transfer") || key.contains("gamma") {
                if lowerVal.contains("apple-log") || lowerVal.contains("apple_log") || lowerVal.contains("applelog") {
                    meta.logProfile = .appleLog
                    meta.make = meta.make ?? "Apple"
                    meta.colorGamut = "BT.2020"
                    meta.detectionReason = "Apple 元数据：\(rawKey) = \(val)"
                } else if lowerVal.contains("s-log3") || lowerVal.contains("slog3") {
                    meta.logProfile = .sonySLog3
                    meta.make = meta.make ?? "Sony"
                    meta.detectionReason = "QuickTime 元数据：\(rawKey) = \(val)"
                } else if lowerVal.contains("c-log3") || lowerVal.contains("clog3") || lowerVal.contains("canon log 3") || lowerVal.contains("canonlog3") {
                    meta.logProfile = .canonCLog3
                    meta.make = meta.make ?? "Canon"
                    meta.detectionReason = "QuickTime 元数据：\(rawKey) = \(val)"
                } else if lowerVal.contains("c-log2") || lowerVal.contains("clog2") || lowerVal.contains("canon log 2") || lowerVal.contains("canonlog2") {
                    meta.logProfile = .canonCLog2
                    meta.make = meta.make ?? "Canon"
                    meta.detectionReason = "QuickTime 元数据：\(rawKey) = \(val)"
                } else if lowerVal.contains("c-log") || lowerVal.contains("clog") || lowerVal.contains("canon log") || lowerVal.contains("canonlog") {
                    meta.logProfile = .canonCLog
                    meta.make = meta.make ?? "Canon"
                    meta.detectionReason = "QuickTime 元数据：\(rawKey) = \(val)"
                } else if lowerVal.contains("f-log2") || lowerVal.contains("flog2") {
                    meta.logProfile = .fujiFLog2
                    meta.make = meta.make ?? "FUJIFILM"
                    meta.colorGamut = "BT.2020"
                    meta.detectionReason = "QuickTime 元数据：\(rawKey) = \(val)"
                } else if lowerVal.contains("f-log") || lowerVal.contains("flog") {
                    meta.logProfile = .fujiFLog
                    meta.make = meta.make ?? "FUJIFILM"
                    meta.colorGamut = "BT.2020"
                    meta.detectionReason = "QuickTime 元数据：\(rawKey) = \(val)"
                } else if lowerVal.contains("n-log") || lowerVal.contains("nlog") {
                    meta.logProfile = .nikonNLog
                    meta.make = meta.make ?? "NIKON CORPORATION"
                    meta.colorGamut = "BT.2020"
                    meta.detectionReason = "QuickTime 元数据：\(rawKey) = \(val)"
                }
            }

            // General catch for Apple Log string anywhere in value
            if !meta.isLog && (lowerVal.contains("com.apple.rec2020.apple-log") || lowerVal == "apple log") {
                meta.logProfile = .appleLog
                meta.make = meta.make ?? "Apple"
                meta.colorGamut = "BT.2020"
                meta.detectionReason = "Apple 元数据：\(val)"
            }
        }
    }

    // MARK: - 3. UUID Atom Parser (Sony NonRealTimeMeta XML & Canon PRV/CMT3/CNOP)

    private static let canonUUIDBytes: [UInt8] = [
        0x85, 0xc0, 0xb6, 0x87, 0x82, 0x0f, 0x11, 0xe0,
        0x81, 0x11, 0xf4, 0xce, 0x46, 0x2b, 0x6a, 0x48
    ]

    private static func parseUUIDAtom(data: Data, meta: inout VideoLogMetadata) {
        guard data.count > 16 else { return }
        let uuidBytes = Array(data.prefix(16))
        let payload = Data(data.dropFirst(16))

        // Check Canon UUID container (`85c0b687-820f-11e0-8111-f4ce462b6a48`)
        if uuidBytes == canonUUIDBytes {
            meta.make = meta.make ?? "Canon"
            parseContainerData(data: payload, start: 0, end: payload.count, depth: 3, meta: &meta)
            // Also scan text/TIFF markers inside Canon UUID
            parseCanonAtom(atomType: "uuid", data: payload, meta: &meta)
            return
        }

        // Check Sony NonRealTimeMeta XML inside UUID box
        if let str = String(bytes: payload, encoding: .utf8) ?? String(bytes: payload, encoding: .isoLatin1) {
            if str.contains("NonRealTimeMeta") || str.contains("CaptureGammaEquation") {
                parseSonyNonRealTimeXML(data: payload, source: "Sony 嵌入式 NonRealTimeMeta XML", meta: &meta)
                return
            }
            if str.localizedCaseInsensitiveContains("Canon") {
                meta.make = meta.make ?? "Canon"
                scanCanonTextSignatures(str, source: "Canon UUID 元数据", meta: &meta)
            }
        }
    }

    // MARK: - 4. Sony NonRealTimeMeta XML Parser (Embedded + Sidecar)

    private static func inspectSonySidecarXML(for videoURL: URL, meta: inout VideoLogMetadata) {
        let dir = videoURL.deletingLastPathComponent()
        let stem = videoURL.deletingPathExtension().lastPathComponent
        let candidates = [
            dir.appendingPathComponent("\(stem)M01.XML"),
            dir.appendingPathComponent("\(stem)M01.xml"),
            dir.appendingPathComponent("\(stem).XML"),
            dir.appendingPathComponent("\(stem).xml")
        ]

        for candidate in candidates {
            if FileManager.default.fileExists(atPath: candidate.path),
               let xmlData = try? Data(contentsOf: candidate),
               xmlData.count <= 2 * 1024 * 1024 {
                parseSonyNonRealTimeXML(data: xmlData, source: "Sony 旁挂 XML (\(candidate.lastPathComponent))", meta: &meta)
                if meta.isLog { return }
            }
        }
    }

    public static func parseSonyNonRealTimeXML(data: Data, source: String, meta: inout VideoLogMetadata) {
        guard let xml = String(bytes: data, encoding: .utf8) ?? String(bytes: data, encoding: .isoLatin1) else {
            return
        }

        // Extract Device manufacturer & modelName
        if let mfr = firstRegexCapture(in: xml, pattern: #"<Device[^>]*manufacturer="([^"]+)""#) {
            meta.make = meta.make ?? mfr
        }
        if let model = firstRegexCapture(in: xml, pattern: #"<Device[^>]*modelName="([^"]+)""#) {
            meta.model = meta.model ?? model
        }
        if let lens = firstRegexCapture(in: xml, pattern: #"<Lens[^>]*modelName="([^"]+)""#) {
            meta.lensModel = meta.lensModel ?? lens
        }
        if let created = firstRegexCapture(in: xml, pattern: #"<CreationDate[^>]*value="([^"]+)""#) {
            meta.captureDate = meta.captureDate ?? created
        }

        // CaptureColorPrimaries (e.g., s-gamut3-cine, s-gamut3, rec2020)
        if let primaries = firstRegexCapture(in: xml, pattern: #"name="CaptureColorPrimaries"\s+value="([^"]+)""#) {
            let pLower = primaries.lowercased()
            if pLower.contains("s-gamut3-cine") || pLower.contains("sgamut3cine") || pLower.contains("s-gamut3.cine") {
                meta.colorGamut = "S-Gamut3.Cine"
            } else if pLower.contains("s-gamut3") || pLower.contains("sgamut3") {
                meta.colorGamut = "S-Gamut3"
            } else if pLower.contains("2020") {
                meta.colorGamut = "BT.2020"
            } else {
                meta.colorGamut = primaries
            }
        }

        // CaptureGammaEquation (e.g., s-log3-cine, s-log3, rec2100-hlg)
        if let gamma = firstRegexCapture(in: xml, pattern: #"name="CaptureGammaEquation"\s+value="([^"]+)""#) {
            let gLower = gamma.lowercased()
            if gLower.contains("s-log3") || gLower.contains("slog3") {
                meta.logProfile = .sonySLog3
                meta.make = meta.make ?? "Sony"
                if meta.colorGamut == nil {
                    meta.colorGamut = gLower.contains("cine") ? "S-Gamut3.Cine" : "S-Gamut3"
                }
                meta.detectionReason = "\(source)：CaptureGammaEquation=\(gamma)"
            } else if gLower.contains("hlg") && !meta.isLog {
                meta.logProfile = .hlg
                meta.make = meta.make ?? "Sony"
                meta.detectionReason = "\(source)：HLG (\(gamma))"
            }
        }
    }

    // MARK: - 5. Canon Atom / MakerNote Parser (C-Log / C-Log2 / C-Log3)

    private static func parseCanonAtom(atomType: String, data: Data, meta: inout VideoLogMetadata) {
        meta.make = meta.make ?? "Canon"

        // 1. Check ASCII text markers (Canon XF/EOS R/Cinema EOS metadata strings)
        if let str = String(bytes: data, encoding: .isoLatin1) {
            scanCanonTextSignatures(str, source: "Canon \(atomType) 元数据", meta: &meta)
        }

        // 2. Parse TIFF/EXIF IFD inside `CMT3` or Canon MakerNote for `CanonLogVersion`
        if atomType == "CMT3" || data.count >= 16 {
            parseCanonTIFFMakerNote(data: data, meta: &meta)
        }
    }

    private static func scanCanonTextSignatures(_ text: String, source: String, meta: inout VideoLogMetadata) {
        if let model = firstRegexCapture(in: text, pattern: #"(Canon EOS [A-Z0-9]+(?:\s+(?:Mark\s+[IVX]+|C|II|III))?)"#) {
            let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { meta.model = meta.model ?? trimmed }
        }

        let lower = text.lowercased()
        if lower.contains("canon log 3") || lower.contains("c-log3") || lower.contains("clogv3") || lower.contains("clog3") {
            meta.logProfile = .canonCLog3
            meta.colorGamut = meta.colorGamut ?? "Cinema Gamut"
            meta.detectionReason = "\(source)：Canon Log 3"
        } else if lower.contains("canon log 2") || lower.contains("c-log2") || lower.contains("clogv2") || lower.contains("clog2") {
            meta.logProfile = .canonCLog2
            meta.colorGamut = meta.colorGamut ?? "Cinema Gamut"
            meta.detectionReason = "\(source)：Canon Log 2"
        } else if lower.contains("canon log") || lower.contains("c-log1") || lower.contains("clogv1") || lower.contains("c-log") {
            if !meta.isLog {
                meta.logProfile = .canonCLog
                meta.colorGamut = meta.colorGamut ?? "BT.709"
                meta.detectionReason = "\(source)：Canon Log"
            }
        }
    }

    private static func parseCanonTIFFMakerNote(data: Data, meta: inout VideoLogMetadata) {
        // Canon CMT3 stores a raw TIFF IFD (little-endian entry count + 12-byte entries) OR TIFF header `II\x2a\x00`
        let entries = parseTIFFEntries(data: data, preferRawIFD: true)
        for entry in entries {
            // Canon MakerNote tag 0x0006 = ImageType / Model string, 0x0095 = LensModel
            if entry.tag == 0x0006, let s = entry.asciiValue, !s.isEmpty, meta.model == nil {
                meta.model = s
            } else if entry.tag == 0x0095, let s = entry.asciiValue, !s.isEmpty, meta.lensModel == nil {
                meta.lensModel = s
            } else if entry.tag == 0x4020 || entry.tag == 0x4024 {
                // CanonLogInfo / ColorInfo block: first uint32/uint16 often encodes CanonLogVersion (1=CLog, 2=CLog2, 3=CLog3)
                if let version = entry.firstIntValue {
                    switch version {
                    case 1:
                        meta.logProfile = .canonCLog
                        meta.detectionReason = "Canon 机内元数据：CanonLogVersion=1 (C-Log)"
                    case 2:
                        meta.logProfile = .canonCLog2
                        meta.colorGamut = "Cinema Gamut"
                        meta.detectionReason = "Canon 机内元数据：CanonLogVersion=2 (C-Log2)"
                    case 3:
                        meta.logProfile = .canonCLog3
                        meta.colorGamut = "Cinema Gamut"
                        meta.detectionReason = "Canon 机内元数据：CanonLogVersion=3 (C-Log3)"
                    default:
                        break
                    }
                }
            }
        }
    }

    // MARK: - 6. Fujifilm `MVTG` MakerNote Parser (F-Log / F-Log2)

    private static func parseFujifilmMVTG(data: Data, meta: inout VideoLogMetadata) {
        meta.make = meta.make ?? "FUJIFILM"

        // Check ASCII signatures inside MVTG as a fast check
        if let str = String(bytes: data, encoding: .isoLatin1) {
            let lower = str.lowercased()
            if lower.contains("f-log2") || lower.contains("flog2") {
                meta.logProfile = .fujiFLog2
                meta.colorGamut = "BT.2020"
                meta.detectionReason = "富士 MVTG 元数据：F-Log2"
            } else if lower.contains("f-log") || lower.contains("flog") {
                meta.logProfile = .fujiFLog
                meta.colorGamut = "BT.2020"
                meta.detectionReason = "富士 MVTG 元数据：F-Log"
            }
        }

        // Parse TIFF / Exif / Fujifilm MakerNote IFD inside MVTG
        // MVTG typically starts with a 16-byte header followed by a TIFF header (`II\x2a\x00` or `MM\x00\x2a`)
        let entries = parseTIFFEntries(data: data, preferRawIFD: false)
        for entry in entries {
            switch entry.tag {
            case 0x010F: // Make
                if let s = entry.asciiValue, !s.isEmpty { meta.make = s }
            case 0x0110: // Model
                if let s = entry.asciiValue, !s.isEmpty { meta.model = s }
            case 0xA434: // LensModel
                if let s = entry.asciiValue, !s.isEmpty { meta.lensModel = s }
            case 0x8827: // ISO
                if let v = entry.firstIntValue { meta.iso = v }
            case 0x3803: // Fujifilm VideoRecordingMode: 0x00=Normal, 0x10=F-Log, 0x20=HLG, 0x30=F-Log2
                if let mode = entry.firstIntValue {
                    switch mode {
                    case 0x10:
                        meta.logProfile = .fujiFLog
                        meta.colorGamut = "BT.2020"
                        meta.detectionReason = "富士机内元数据：F-Log (VideoRecordingMode=0x10)"
                    case 0x30:
                        meta.logProfile = .fujiFLog2
                        meta.colorGamut = "BT.2020"
                        meta.detectionReason = "富士机内元数据：F-Log2 (VideoRecordingMode=0x30)"
                    case 0x20:
                        if !meta.isLog {
                            meta.logProfile = .hlg
                            meta.detectionReason = "富士机内元数据：HLG (VideoRecordingMode=0x20)"
                        }
                    case 0x00:
                        if !meta.isLog {
                            meta.logProfile = .sdr
                            meta.detectionReason = "富士机内元数据：Normal (SDR)"
                        }
                    default:
                        break
                    }
                }
            default:
                break
            }
        }
    }

    private static func parseClassicQTStringAtom(atomType: String, data: Data, meta: inout VideoLogMetadata) {
        // Classic QT udta text atoms: 2-byte length + 2-byte language + text
        guard data.count > 4 else { return }
        let text = decodeNullTerminatedString(data.dropFirst(4))
        guard !text.isEmpty else { return }
        switch atomType {
        case "\u{00A9}mak": meta.make = meta.make ?? text
        case "\u{00A9}mod": meta.model = meta.model ?? text
        case "\u{00A9}swr": meta.firmware = meta.firmware ?? text
        default: break
        }
    }

    // MARK: - 7. Filename Fallback

    private static func detectFromFilename(url: URL, meta: inout VideoLogMetadata) {
        let name = url.deletingPathExtension().lastPathComponent.lowercased()

        if name.contains("n-log") || name.contains("nlog") {
            meta.logProfile = .nikonNLog
            meta.colorGamut = meta.colorGamut ?? "BT.2020"
            meta.detectionReason = "文件名识别：Nikon N-Log"
        } else if name.contains("s-log3") || name.contains("slog3") {
            meta.logProfile = .sonySLog3
            meta.colorGamut = meta.colorGamut ?? "S-Gamut3.Cine"
            meta.detectionReason = "文件名识别：Sony S-Log3"
        } else if name.contains("c-log3") || name.contains("clog3") {
            meta.logProfile = .canonCLog3
            meta.colorGamut = meta.colorGamut ?? "Cinema Gamut"
            meta.detectionReason = "文件名识别：Canon C-Log3"
        } else if name.contains("c-log2") || name.contains("clog2") {
            meta.logProfile = .canonCLog2
            meta.colorGamut = meta.colorGamut ?? "Cinema Gamut"
            meta.detectionReason = "文件名识别：Canon C-Log2"
        } else if name.contains("c-log") || name.contains("clog") {
            meta.logProfile = .canonCLog
            meta.colorGamut = meta.colorGamut ?? "BT.709"
            meta.detectionReason = "文件名识别：Canon C-Log"
        } else if name.contains("apple-log") || name.contains("apple_log") || name.contains("applelog") {
            meta.logProfile = .appleLog
            meta.colorGamut = meta.colorGamut ?? "BT.2020"
            meta.detectionReason = "文件名识别：Apple Log"
        } else if name.contains("f-log2") || name.contains("flog2") {
            meta.logProfile = .fujiFLog2
            meta.colorGamut = meta.colorGamut ?? "BT.2020"
            meta.detectionReason = "文件名识别：Fujifilm F-Log2"
        } else if name.contains("f-log") || name.contains("flog") {
            meta.logProfile = .fujiFLog
            meta.colorGamut = meta.colorGamut ?? "BT.2020"
            meta.detectionReason = "文件名识别：Fujifilm F-Log"
        }
    }

    // MARK: - Lightweight TIFF / EXIF / MakerNote Reader (used by Fujifilm MVTG & Canon CMT3)

    private struct TIFFEntry {
        let tag: UInt16
        let asciiValue: String?
        let firstIntValue: Int?
    }

    private static func parseTIFFEntries(data: Data, preferRawIFD: Bool) -> [TIFFEntry] {
        var results: [TIFFEntry] = []

        // Search for TIFF headers (`II\x2A\x00` or `MM\x00\x2A`) and Fujifilm `FUJIFILM` MakerNote headers
        let bytes = Array(data)
        let count = bytes.count

        func readU16(_ off: Int, littleEndian: Bool) -> UInt16 {
            guard off + 2 <= count else { return 0 }
            return littleEndian
                ? UInt16(bytes[off]) | (UInt16(bytes[off + 1]) << 8)
                : (UInt16(bytes[off]) << 8) | UInt16(bytes[off + 1])
        }

        func readU32(_ off: Int, littleEndian: Bool) -> UInt32 {
            guard off + 4 <= count else { return 0 }
            return littleEndian
                ? UInt32(bytes[off]) | (UInt32(bytes[off + 1]) << 8) | (UInt32(bytes[off + 2]) << 16) | (UInt32(bytes[off + 3]) << 24)
                : (UInt32(bytes[off]) << 24) | (UInt32(bytes[off + 1]) << 16) | (UInt32(bytes[off + 2]) << 8) | UInt32(bytes[off + 3])
        }

        func parseIFD(base: Int, ifdOffset: Int, littleEndian: Bool, depth: Int) {
            guard depth < 4, ifdOffset >= 0, base + ifdOffset + 2 <= count else { return }
            let entryCount = Int(readU16(base + ifdOffset, littleEndian: littleEndian))
            guard entryCount > 0 && entryCount <= 256 else { return }

            var pos = base + ifdOffset + 2
            for _ in 0..<entryCount {
                guard pos + 12 <= count else { break }
                let tag = readU16(pos, littleEndian: littleEndian)
                let type = readU16(pos + 2, littleEndian: littleEndian)
                let valCount = Int(readU32(pos + 4, littleEndian: littleEndian))
                let valFieldOffset = pos + 8

                let typeSize: Int
                switch type {
                case 1, 2, 6, 7: typeSize = 1
                case 3, 8: typeSize = 2
                case 4, 9: typeSize = 4
                case 5, 10: typeSize = 8
                default: typeSize = 1
                }
                let totalBytes = valCount * typeSize
                let dataOffset: Int
                if totalBytes <= 4 {
                    dataOffset = valFieldOffset
                } else {
                    let rel = Int(readU32(valFieldOffset, littleEndian: littleEndian))
                    dataOffset = base + rel
                }

                if tag == 0x8769 { // ExifIFD pointer
                    let subOff = Int(readU32(valFieldOffset, littleEndian: littleEndian))
                    parseIFD(base: base, ifdOffset: subOff, littleEndian: littleEndian, depth: depth + 1)
                } else if tag == 0x927C { // MakerNote
                    if dataOffset >= 0 && dataOffset + totalBytes <= count && totalBytes >= 12 {
                        // Fujifilm MakerNote begins with "FUJIFILM" (8 bytes) + 4-byte LE offset to IFD
                        if totalBytes >= 14,
                           let prefix = String(bytes: bytes[dataOffset..<(dataOffset + 8)], encoding: .isoLatin1),
                           prefix == "FUJIFILM" {
                            let fujiIFDOff = Int(readU32(dataOffset + 8, littleEndian: true))
                            parseIFD(base: dataOffset, ifdOffset: fujiIFDOff, littleEndian: true, depth: depth + 1)
                        } else {
                            // Standard raw MakerNote IFD (e.g., Canon)
                            parseIFD(base: base, ifdOffset: dataOffset - base, littleEndian: littleEndian, depth: depth + 1)
                        }
                    }
                } else if dataOffset >= 0 && dataOffset + min(totalBytes, 4) <= count {
                    var ascii: String?
                    var intVal: Int?
                    if type == 2 && totalBytes > 0 && dataOffset + totalBytes <= count {
                        ascii = decodeNullTerminatedString(data[dataOffset..<(dataOffset + totalBytes)])
                    } else if type == 3 && dataOffset + 2 <= count {
                        intVal = Int(readU16(dataOffset, littleEndian: littleEndian))
                    } else if type == 4 && dataOffset + 4 <= count {
                        intVal = Int(readU32(dataOffset, littleEndian: littleEndian))
                    } else if type == 1 && dataOffset + 1 <= count {
                        intVal = Int(bytes[dataOffset])
                    }
                    results.append(TIFFEntry(tag: tag, asciiValue: ascii, firstIntValue: intVal))
                }

                pos += 12
            }
        }

        // Scan for embedded TIFF headers (`II*\0` or `MM\0*`)
        var foundTIFF = false
        for i in 0..<max(0, count - 8) {
            let isLE = bytes[i] == 0x49 && bytes[i + 1] == 0x49 && bytes[i + 2] == 0x2A && bytes[i + 3] == 0x00
            let isBE = bytes[i] == 0x4D && bytes[i + 1] == 0x4D && bytes[i + 2] == 0x00 && bytes[i + 3] == 0x2A
            if isLE || isBE {
                let firstIFD = Int(readU32(i + 4, littleEndian: isLE))
                if firstIFD >= 8 && i + firstIFD < count {
                    foundTIFF = true
                    parseIFD(base: i, ifdOffset: firstIFD, littleEndian: isLE, depth: 0)
                    break
                }
            }
        }

        // Fallback: raw IFD at offset 0 (e.g. Canon CMT3 direct MakerNote IFD)
        if !foundTIFF && preferRawIFD {
            parseIFD(base: 0, ifdOffset: 0, littleEndian: true, depth: 0)
        }

        return results
    }

    // MARK: - Helpers

    private static func firstRegexCapture(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges >= 2,
              let r = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[r])
    }

    private static func decodeNullTerminatedString(_ slice: Data.SubSequence) -> String {
        let trimmedBytes: Data.SubSequence
        if let nullIdx = slice.firstIndex(of: 0) {
            trimmedBytes = slice[slice.startIndex..<nullIdx]
        } else {
            trimmedBytes = slice
        }
        return (String(bytes: trimmedBytes, encoding: .utf8)
            ?? String(bytes: trimmedBytes, encoding: .isoLatin1)
            ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func readUInt16BE(_ data: Data, at offset: Int) -> UInt16 {
        let i = data.startIndex + offset
        return (UInt16(data[i]) << 8) | UInt16(data[i + 1])
    }

    private static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let i = data.startIndex + offset
        return (UInt32(data[i]) << 24)
            | (UInt32(data[i + 1]) << 16)
            | (UInt32(data[i + 2]) << 8)
            | UInt32(data[i + 3])
    }

    private static func readUInt64BE(_ data: Data, at offset: Int) -> UInt64 {
        let hi = UInt64(readUInt32BE(data, at: offset))
        let lo = UInt64(readUInt32BE(data, at: offset + 4))
        return (hi << 32) | lo
    }
}

/// Backward-compatible typealias for existing references.
public typealias NikonMetadataParser = LogMetadataParser
public typealias NikonVideoMetadata = VideoLogMetadata
