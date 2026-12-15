import Foundation
import Metal
import simd

public struct CubeLUT: Sendable {
    public let title: String
    public let size: Int
    public let domainMin: SIMD3<Float>
    public let domainMax: SIMD3<Float>
    /// RGBA float32 data ordered with R fastest, then G, then B slowest.
    /// Length = size * size * size * 4.
    public let rgbaData: [Float]
    public let sourceURL: URL?

    public enum ParseError: LocalizedError {
        case invalidFile
        case missingSize
        case unsupportedSize(Int)
        case entryCountMismatch(expected: Int, actual: Int)

        public var errorDescription: String? {
            switch self {
            case .invalidFile:
                return "无法读取 .cube LUT 文件"
            case .missingSize:
                return "未在 .cube 文件中找到 LUT_3D_SIZE 定义"
            case .unsupportedSize(let s):
                return "不支持的 3D LUT 尺寸：\(s)（仅支持 2–129）"
            case .entryCountMismatch(let expected, let actual):
                return "LUT 数据条目数量不匹配：预期 \(expected)，实际 \(actual)"
            }
        }
    }

    public static func parse(contentsOf url: URL) throws -> CubeLUT {
        let rawData = try Data(contentsOf: url)
        return try parse(data: rawData, fallbackTitle: url.deletingPathExtension().lastPathComponent, sourceURL: url)
    }

    public static func parse(data: Data, fallbackTitle: String = "Untitled LUT", sourceURL: URL? = nil) throws -> CubeLUT {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .ascii) else {
            throw ParseError.invalidFile
        }

        var title = fallbackTitle
        var size = 0
        var domainMin = SIMD3<Float>(0, 0, 0)
        var domainMax = SIMD3<Float>(1, 1, 1)
        var rgba: [Float] = []

        text.enumerateLines { rawLine, _ in
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") {
                return
            }

            if trimmed.hasPrefix("TITLE") {
                let value = trimmed.dropFirst("TITLE".count)
                    .trimmingCharacters(in: .whitespaces)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                if !value.isEmpty {
                    title = value
                }
                return
            }

            if trimmed.hasPrefix("LUT_3D_SIZE") {
                let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
                if parts.count >= 2, let parsed = Int(parts[1]) {
                    size = parsed
                    rgba.reserveCapacity(parsed * parsed * parsed * 4)
                }
                return
            }

            if trimmed.hasPrefix("DOMAIN_MIN") {
                let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
                if parts.count >= 4,
                   let r = Float(parts[1]), let g = Float(parts[2]), let b = Float(parts[3]) {
                    domainMin = SIMD3<Float>(r, g, b)
                }
                return
            }

            if trimmed.hasPrefix("DOMAIN_MAX") {
                let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
                if parts.count >= 4,
                   let r = Float(parts[1]), let g = Float(parts[2]), let b = Float(parts[3]) {
                    domainMax = SIMD3<Float>(r, g, b)
                }
                return
            }

            // Ignore unsupported keywords like LUT_1D_SIZE / LUT_3D_INPUT_RANGE
            if let first = trimmed.first, first.isLetter {
                return
            }

            let parts = trimmed.split(whereSeparator: { $0.isWhitespace })
            if parts.count >= 3,
               let r = Float(parts[0]),
               let g = Float(parts[1]),
               let b = Float(parts[2]) {
                rgba.append(r)
                rgba.append(g)
                rgba.append(b)
                rgba.append(1.0)
            }
        }

        guard size > 0 else {
            throw ParseError.missingSize
        }
        guard size >= 2 && size <= 129 else {
            throw ParseError.unsupportedSize(size)
        }
        let expectedEntries = size * size * size
        let actualEntries = rgba.count / 4
        guard actualEntries == expectedEntries else {
            throw ParseError.entryCountMismatch(expected: expectedEntries, actual: actualEntries)
        }

        return CubeLUT(
            title: title,
            size: size,
            domainMin: domainMin,
            domainMax: domainMax,
            rgbaData: rgba,
            sourceURL: sourceURL
        )
    }

    /// Creates a Metal 3D texture (RGBA16Float) guaranteed to support hardware trilinear
    /// filtering (`filter::linear`) on both Apple Silicon and Intel macOS GPUs.
    public func makeMetalTexture(device: MTLDevice) -> MTLTexture? {
        let desc = MTLTextureDescriptor()
        desc.textureType = .type3D
        desc.pixelFormat = .rgba16Float
        desc.width = size
        desc.height = size
        desc.depth = size
        desc.usage = [.shaderRead]
        desc.storageMode = device.hasUnifiedMemory ? .shared : .managed

        guard let texture = device.makeTexture(descriptor: desc) else {
            return nil
        }

        // Convert Float32 RGBA to IEEE-754 Float16 (UInt16 bit pattern)
        var halfData = [UInt16](repeating: 0, count: rgbaData.count)
        for i in 0..<rgbaData.count {
            halfData[i] = CubeLUT.floatToHalfBits(rgbaData[i])
        }

        let bytesPerRow = size * 4 * MemoryLayout<UInt16>.stride
        let bytesPerImage = size * bytesPerRow
        let region = MTLRegion(
            origin: MTLOrigin(x: 0, y: 0, z: 0),
            size: MTLSize(width: size, height: size, depth: size)
        )

        halfData.withUnsafeBytes { rawBuf in
            guard let baseAddress = rawBuf.baseAddress else { return }
            texture.replace(
                region: region,
                mipmapLevel: 0,
                slice: 0,
                withBytes: baseAddress,
                bytesPerRow: bytesPerRow,
                bytesPerImage: bytesPerImage
            )
        }
        return texture
    }

    /// Portable IEEE-754 Float32 -> Float16 bit conversion (works on arm64 & x86_64).
    public static func floatToHalfBits(_ value: Float) -> UInt16 {
        #if arch(arm64)
        return Float16(value).bitPattern
        #else
        let bits = value.bitPattern
        let sign = UInt16((bits >> 16) & 0x8000)
        var exp = Int((bits >> 23) & 0xFF) - 127 + 15
        let mant = bits & 0x007F_FFFF
        if exp <= 0 {
            if exp < -10 { return sign }
            let m = (mant | 0x0080_0000) >> (14 - exp)
            return sign | UInt16(m)
        } else if exp >= 31 {
            return sign | 0x7C00
        }
        return sign | UInt16(exp << 10) | UInt16(mant >> 13)
        #endif
    }

    /// CPU reference trilinear lookup (useful for unit tests and verification).
    public func lookup(rgb: SIMD3<Float>) -> SIMD3<Float> {
        let denom = max(domainMax - domainMin, SIMD3<Float>(repeating: 1e-6))
        let norm = simd_clamp((rgb - domainMin) / denom, SIMD3<Float>(repeating: 0), SIMD3<Float>(repeating: 1))
        let scaled = norm * Float(size - 1)

        let r0 = Int(floor(scaled.x))
        let g0 = Int(floor(scaled.y))
        let b0 = Int(floor(scaled.z))
        let r1 = min(r0 + 1, size - 1)
        let g1 = min(g0 + 1, size - 1)
        let b1 = min(b0 + 1, size - 1)

        let dr = scaled.x - Float(r0)
        let dg = scaled.y - Float(g0)
        let db = scaled.z - Float(b0)

        func sample(_ r: Int, _ g: Int, _ b: Int) -> SIMD3<Float> {
            let idx = (r + g * size + b * size * size) * 4
            return SIMD3<Float>(rgbaData[idx], rgbaData[idx + 1], rgbaData[idx + 2])
        }

        let c000 = sample(r0, g0, b0)
        let c100 = sample(r1, g0, b0)
        let c010 = sample(r0, g1, b0)
        let c110 = sample(r1, g1, b0)
        let c001 = sample(r0, g0, b1)
        let c101 = sample(r1, g0, b1)
        let c011 = sample(r0, g1, b1)
        let c111 = sample(r1, g1, b1)

        let c00 = simd_mix(c000, c100, SIMD3<Float>(repeating: dr))
        let c10 = simd_mix(c010, c110, SIMD3<Float>(repeating: dr))
        let c01 = simd_mix(c001, c101, SIMD3<Float>(repeating: dr))
        let c11 = simd_mix(c011, c111, SIMD3<Float>(repeating: dr))

        let c0 = simd_mix(c00, c10, SIMD3<Float>(repeating: dg))
        let c1 = simd_mix(c01, c11, SIMD3<Float>(repeating: dg))

        return simd_mix(c0, c1, SIMD3<Float>(repeating: db))
    }
}

public struct LUTDescriptor: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable {
        case builtInMath
        case bundledCube
        case userCube
    }

    public let id: String
    public let name: String
    public let url: URL?
    public let kind: Kind
    public let subtitle: String

    public var isBuiltIn: Bool { kind != .userCube }

    public init(id: String, name: String, url: URL?, kind: Kind, subtitle: String) {
        self.id = id
        self.name = name
        self.url = url
        self.kind = kind
        self.subtitle = subtitle
    }

    public init(name: String, url: URL, isBuiltIn: Bool) {
        self.id = url.standardizedFileURL.path
        self.name = name
        self.url = url
        self.kind = isBuiltIn ? .bundledCube : .userCube
        self.subtitle = isBuiltIn ? "内置 .cube LUT" : url.lastPathComponent
    }
}

@MainActor
public final class LUTLibrary: ObservableObject {
    public static let shared = LUTLibrary()

    @Published public private(set) var availableLUTs: [LUTDescriptor] = []
    private var cache: [String: CubeLUT] = [:]

    public var userLUTDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("LogPlayer/LUTs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public init() {
        reload()
    }

    public func reload() {
        var found: [LUTDescriptor] = []
        var seenIDs = Set<String>()

        func scanDirectory(_ dir: URL, isBuiltIn: Bool) {
            guard let items = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { return }

            for item in items.sorted(by: { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }) {
                guard item.pathExtension.lowercased() == "cube" else { continue }
                let id = item.standardizedFileURL.path
                guard !seenIDs.contains(id) else { continue }
                seenIDs.insert(id)
                found.append(LUTDescriptor(
                    name: item.deletingPathExtension().lastPathComponent,
                    url: item,
                    isBuiltIn: isBuiltIn
                ))
            }
        }

        // 1. Bundled `.cube` LUTs inside .app/Contents/Resources/LUTs
        if let resURL = Bundle.main.resourceURL {
            scanDirectory(resURL.appendingPathComponent("LUTs", isDirectory: true), isBuiltIn: true)
        }

        // 2. Development fallback relative to current working directory
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        scanDirectory(cwd.appendingPathComponent("Resources/LUTs", isDirectory: true), isBuiltIn: true)

        // 3. User-imported `.cube` LUTs in Application Support
        scanDirectory(userLUTDirectory, isBuiltIn: false)

        // 4. Built-in procedural whitepaper LUTs (always available out-of-the-box for all 5 brands!)
        for spec in BuiltInLUTGenerator.allSpecs {
            guard !seenIDs.contains(spec.id) else { continue }
            seenIDs.insert(spec.id)
            found.append(LUTDescriptor(
                id: spec.id,
                name: spec.name,
                url: nil,
                kind: .builtInMath,
                subtitle: spec.subtitle
            ))
        }

        self.availableLUTs = found
    }

    /// Recommends the best default LUT for a given detected LogProfile.
    /// Prefers an official bundled `.cube` matching the profile (e.g. Nikon's 33³ `.cube`),
    /// otherwise falls back to the built-in mathematical whitepaper LUT for that exact Log profile.
    public func recommendedDefaultLUTID(for profile: LogProfile, colorGamut: String? = nil) -> String {
        switch profile {
        case .nikonNLog:
            if let bundledNikon = availableLUTs.first(where: {
                $0.kind == .bundledCube && $0.name.localizedCaseInsensitiveContains("N-Log")
            }) {
                return bundledNikon.id
            }
            return BuiltInLUTID.nikonNLog

        case .sonySLog3:
            if let gamut = colorGamut?.lowercased(), gamut == "s-gamut3" {
                return BuiltInLUTID.sonySLog3
            }
            return BuiltInLUTID.sonySLog3Cine

        case .canonCLog:
            return BuiltInLUTID.canonCLog
        case .canonCLog2:
            return BuiltInLUTID.canonCLog2
        case .canonCLog3:
            return BuiltInLUTID.canonCLog3
        case .appleLog:
            return BuiltInLUTID.appleLog
        case .fujiFLog:
            return BuiltInLUTID.fujiFLog
        case .fujiFLog2:
            return BuiltInLUTID.fujiFLog2
        case .hlg, .sdr, .unknown:
            return defaultLUTDescriptor?.id ?? BuiltInLUTID.nikonNLog
        }
    }

    public var defaultLUTDescriptor: LUTDescriptor? {
        if let nlogCube = availableLUTs.first(where: {
            $0.kind == .bundledCube && $0.name.localizedCaseInsensitiveContains("N-Log")
        }) {
            return nlogCube
        }
        return availableLUTs.first
    }

    public func descriptor(forID id: String?) -> LUTDescriptor? {
        guard let id else { return nil }
        return availableLUTs.first(where: { $0.id == id })
    }

    public func loadLUT(for descriptor: LUTDescriptor) -> CubeLUT? {
        if let cached = cache[descriptor.id] {
            return cached
        }
        if descriptor.kind == .builtInMath {
            if let generated = BuiltInLUTGenerator.generate(id: descriptor.id) {
                cache[descriptor.id] = generated
                return generated
            }
            return nil
        }
        if let url = descriptor.url, let parsed = try? CubeLUT.parse(contentsOf: url) {
            cache[descriptor.id] = parsed
            return parsed
        }
        return nil
    }

    public func loadLUT(byID id: String?) -> CubeLUT? {
        if let id, let desc = availableLUTs.first(where: { $0.id == id }) {
            return loadLUT(for: desc)
        }
        if let id, id.hasPrefix("builtin://"), let generated = BuiltInLUTGenerator.generate(id: id) {
            cache[id] = generated
            return generated
        }
        if let fallback = defaultLUTDescriptor {
            return loadLUT(for: fallback)
        }
        return nil
    }

    @discardableResult
    public func importLUT(from sourceURL: URL) throws -> LUTDescriptor {
        let parsed = try CubeLUT.parse(contentsOf: sourceURL)
        let destURL = userLUTDirectory.appendingPathComponent(sourceURL.lastPathComponent)
        if FileManager.default.fileExists(atPath: destURL.path) {
            try FileManager.default.removeItem(at: destURL)
        }
        try FileManager.default.copyItem(at: sourceURL, to: destURL)
        reload()
        let desc = LUTDescriptor(
            name: destURL.deletingPathExtension().lastPathComponent,
            url: destURL,
            isBuiltIn: false
        )
        cache[desc.id] = parsed
        return desc
    }

    public func removeCustomLUT(_ descriptor: LUTDescriptor) {
        guard descriptor.kind == .userCube, let url = descriptor.url else { return }
        try? FileManager.default.removeItem(at: url)
        cache.removeValue(forKey: descriptor.id)
        reload()
    }
}
