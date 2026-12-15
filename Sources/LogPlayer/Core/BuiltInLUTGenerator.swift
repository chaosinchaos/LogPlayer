import Foundation
import simd

public enum BuiltInLUTID {
    public static let nikonNLog     = "builtin://nikon-nlog-bt2020-to-rec709"
    public static let sonySLog3Cine = "builtin://sony-slog3-sgamut3cine-to-rec709"
    public static let sonySLog3     = "builtin://sony-slog3-sgamut3-to-rec709"
    public static let canonCLog     = "builtin://canon-clog-to-rec709"
    public static let canonCLog2    = "builtin://canon-clog2-cinemagamut-to-rec709"
    public static let canonCLog3    = "builtin://canon-clog3-cinemagamut-to-rec709"
    public static let appleLog      = "builtin://apple-log-bt2020-to-rec709"
    public static let fujiFLog      = "builtin://fuji-flog-bt2020-to-rec709"
    public static let fujiFLog2     = "builtin://fuji-flog2-bt2020-to-rec709"
}

public struct BuiltInLUTSpec: Sendable {
    public let id: String
    public let name: String
    public let profile: LogProfile
    public let subtitle: String
}

/// Procedurally generates mathematically accurate 33x33x33 Log-to-Rec.709 (BT.1886) 3D LUTs
/// using each manufacturer's published transfer function whitepaper + D65 gamut matrix + filmic highlight roll-off.
/// This enables zero-configuration playback across Nikon, Sony, Canon, Apple, and Fujifilm Log footage
/// while allowing users to override any profile with their own `.cube` LUT files.
public enum BuiltInLUTGenerator {

    public static let allSpecs: [BuiltInLUTSpec] = [
        BuiltInLUTSpec(
            id: BuiltInLUTID.nikonNLog,
            name: "Built-in: Nikon N-Log (BT.2020) → Rec.709",
            profile: .nikonNLog,
            subtitle: "内置数学还原 · Nikon N-Log"
        ),
        BuiltInLUTSpec(
            id: BuiltInLUTID.sonySLog3Cine,
            name: "Built-in: Sony S-Log3 (S-Gamut3.Cine) → Rec.709",
            profile: .sonySLog3,
            subtitle: "内置数学还原 · Sony S-Log3 / S-Gamut3.Cine"
        ),
        BuiltInLUTSpec(
            id: BuiltInLUTID.sonySLog3,
            name: "Built-in: Sony S-Log3 (S-Gamut3) → Rec.709",
            profile: .sonySLog3,
            subtitle: "内置数学还原 · Sony S-Log3 / S-Gamut3"
        ),
        BuiltInLUTSpec(
            id: BuiltInLUTID.canonCLog,
            name: "Built-in: Canon C-Log (BT.709) → Rec.709",
            profile: .canonCLog,
            subtitle: "内置数学还原 · Canon Log"
        ),
        BuiltInLUTSpec(
            id: BuiltInLUTID.canonCLog2,
            name: "Built-in: Canon C-Log2 (Cinema Gamut) → Rec.709",
            profile: .canonCLog2,
            subtitle: "内置数学还原 · Canon Log 2"
        ),
        BuiltInLUTSpec(
            id: BuiltInLUTID.canonCLog3,
            name: "Built-in: Canon C-Log3 (Cinema Gamut) → Rec.709",
            profile: .canonCLog3,
            subtitle: "内置数学还原 · Canon Log 3"
        ),
        BuiltInLUTSpec(
            id: BuiltInLUTID.appleLog,
            name: "Built-in: Apple Log (BT.2020) → Rec.709",
            profile: .appleLog,
            subtitle: "内置数学还原 · Apple Log"
        ),
        BuiltInLUTSpec(
            id: BuiltInLUTID.fujiFLog,
            name: "Built-in: Fujifilm F-Log (BT.2020) → Rec.709",
            profile: .fujiFLog,
            subtitle: "内置数学还原 · Fujifilm F-Log"
        ),
        BuiltInLUTSpec(
            id: BuiltInLUTID.fujiFLog2,
            name: "Built-in: Fujifilm F-Log2 (BT.2020) → Rec.709",
            profile: .fujiFLog2,
            subtitle: "内置数学还原 · Fujifilm F-Log2"
        )
    ]

    public static func generate(id: String, size: Int = 33) -> CubeLUT? {
        guard let spec = allSpecs.first(where: { $0.id == id }) else {
            return nil
        }

        let decodeChannel: (Double) -> Double
        let gamutMatrix: simd_double3x3

        switch id {
        case BuiltInLUTID.nikonNLog:
            decodeChannel = decodeNikonNLog
            gamutMatrix = bt2020ToRec709
        case BuiltInLUTID.sonySLog3Cine:
            decodeChannel = decodeSonySLog3
            gamutMatrix = sGamut3CineToRec709
        case BuiltInLUTID.sonySLog3:
            decodeChannel = decodeSonySLog3
            gamutMatrix = sGamut3ToRec709
        case BuiltInLUTID.canonCLog:
            decodeChannel = decodeCanonCLog
            gamutMatrix = identityMatrix
        case BuiltInLUTID.canonCLog2:
            decodeChannel = decodeCanonCLog2
            gamutMatrix = canonCinemaGamutToRec709
        case BuiltInLUTID.canonCLog3:
            decodeChannel = decodeCanonCLog3
            gamutMatrix = canonCinemaGamutToRec709
        case BuiltInLUTID.appleLog:
            decodeChannel = decodeAppleLog
            gamutMatrix = bt2020ToRec709
        case BuiltInLUTID.fujiFLog:
            decodeChannel = decodeFujiFLog
            gamutMatrix = bt2020ToRec709
        case BuiltInLUTID.fujiFLog2:
            decodeChannel = decodeFujiFLog2
            gamutMatrix = bt2020ToRec709
        default:
            return nil
        }

        var rgba: [Float] = []
        rgba.reserveCapacity(size * size * size * 4)

        let denom = Double(size - 1)
        for bIdx in 0..<size {
            let bIn = Double(bIdx) / denom
            let bLin = decodeChannel(bIn)
            for gIdx in 0..<size {
                let gIn = Double(gIdx) / denom
                let gLin = decodeChannel(gIn)
                for rIdx in 0..<size {
                    let rIn = Double(rIdx) / denom
                    let rLin = decodeChannel(rIn)

                    // 1. Wide gamut linear -> Rec.709 linear
                    let srcLin = simd_double3(rLin, gLin, bLin)
                    let rec709Lin = softGamutCompress(gamutMatrix * srcLin)

                    // 2. Filmic highlight roll-off + BT.1886 display encoding
                    let mapped = filmicToneMapAndEncodeBT1886(rec709Lin)

                    rgba.append(Float(mapped.x))
                    rgba.append(Float(mapped.y))
                    rgba.append(Float(mapped.z))
                    rgba.append(1.0)
                }
            }
        }

        return CubeLUT(
            title: spec.name,
            size: size,
            domainMin: SIMD3<Float>(0, 0, 0),
            domainMax: SIMD3<Float>(1, 1, 1),
            rgbaData: rgba,
            sourceURL: nil
        )
    }

    // MARK: - Official Manufacturer Log Decoding Curves (Normalized Signal 0..1 -> Scene Linear)

    /// Nikon N-Log Whitepaper (10-bit code value 0..1023 -> linear reflectance)
    private static func decodeNikonNLog(_ v: Double) -> Double {
        let x = v * 1023.0
        if x < 452.0 {
            return pow(max(x, 0.0) / 650.0, 3.0) - 0.0075
        } else {
            return exp((x - 619.0) / 150.0)
        }
    }

    /// Sony S-Log3 Technical Summary (10-bit code value 0..1023 -> linear reflectance)
    private static func decodeSonySLog3(_ v: Double) -> Double {
        let x = v * 1023.0
        if x >= 171.2102946929 {
            return pow(10.0, (x - 420.0) / 261.5) * (0.18 + 0.01) - 0.01
        } else {
            return (x - 95.0) * 0.01125 / (171.2102946929 - 95.0)
        }
    }

    /// Apple Log Profile White Paper (Sept 2023)
    private static func decodeAppleLog(_ v: Double) -> Double {
        let r0 = -0.05641088
        let rt = 0.01
        let c = 47.28711236
        let beta = 0.00964052
        let gamma = 0.08550479
        let delta = 0.69336945
        let pt = c * (rt - r0) * (rt - r0) // ~0.20884359

        if v >= pt {
            return pow(2.0, (v - delta) / gamma) - beta
        } else if v > 0.0 {
            return sqrt(v / c) + r0
        } else {
            return r0
        }
    }

    /// Fujifilm F-Log Data Sheet Ver. 1.1
    private static func decodeFujiFLog(_ v: Double) -> Double {
        let a = 0.555556
        let b = 0.009468
        let c = 0.344676
        let d = 0.790453
        let e = 8.735631
        let f = 0.092864
        let cut2 = 0.100537775223865

        if v >= cut2 {
            return (pow(10.0, (v - d) / c) - b) / a
        } else {
            return (v - f) / e
        }
    }

    /// Fujifilm F-Log2 Data Sheet Ver. 1.1
    private static func decodeFujiFLog2(_ v: Double) -> Double {
        let a = 5.555556
        let b = 0.064829
        let c = 0.245281
        let d = 0.384316
        let e = 8.799461
        let f = 0.092864
        let cut2 = 0.100686685370811

        if v >= cut2 {
            return (pow(10.0, (v - d) / c) - b) / a
        } else {
            return (v - f) / e
        }
    }

    /// Canon Log (Original) Whitepaper
    private static func decodeCanonCLog(_ v: Double) -> Double {
        let offset = 0.0730597
        if v >= offset {
            return ((pow(10.0, (v - offset) / 0.529136) - 1.0) / 10.1596) * 0.9
        } else {
            return -((pow(10.0, (offset - v) / 0.529136) - 1.0) / 10.1596) * 0.9
        }
    }

    /// Canon Log 2 Whitepaper
    private static func decodeCanonCLog2(_ v: Double) -> Double {
        let offset = 0.092864125
        if v >= offset {
            return ((pow(10.0, (v - offset) / 0.24136077) - 1.0) / 87.099375) * 0.9
        } else {
            return -((pow(10.0, (offset - v) / 0.24136077) - 1.0) / 87.099375) * 0.9
        }
    }

    /// Canon Log 3 Whitepaper
    private static func decodeCanonCLog3(_ v: Double) -> Double {
        let cutHigh = 0.13356097
        let cutLow = 0.12214668
        let offset = 0.073059361
        if v >= cutHigh {
            return ((pow(10.0, (v - offset) / 0.42889912) - 1.0) / 14.98325) * 0.9
        } else if v <= cutLow {
            return -((pow(10.0, (offset - v) / 0.42889912) - 1.0) / 14.98325) * 0.9
        } else {
            return ((v - 0.12783901) / 1.9754798) * 0.9
        }
    }

    // MARK: - D65 Linear Gamut Conversion Matrices (column-major in simd_double3x3)

    private static func makeRowMajorMatrix(
        _ r0: (Double, Double, Double),
        _ r1: (Double, Double, Double),
        _ r2: (Double, Double, Double)
    ) -> simd_double3x3 {
        simd_double3x3(columns: (
            simd_double3(r0.0, r1.0, r2.0),
            simd_double3(r0.1, r1.1, r2.1),
            simd_double3(r0.2, r1.2, r2.2)
        ))
    }

    private static let identityMatrix = makeRowMajorMatrix(
        (1.0, 0.0, 0.0),
        (0.0, 1.0, 0.0),
        (0.0, 0.0, 1.0)
    )

    /// ITU-R BT.2020 -> ITU-R BT.709 (D65)
    private static let bt2020ToRec709 = makeRowMajorMatrix(
        ( 1.6604910, -0.5876411, -0.0728499),
        (-0.1245505,  1.1328999, -0.0083494),
        (-0.0181508, -0.1005789,  1.1187297)
    )

    /// Sony S-Gamut3.Cine -> ITU-R BT.709 (D65)
    private static let sGamut3CineToRec709 = makeRowMajorMatrix(
        ( 1.8467789, -0.5259861, -0.3207928),
        (-0.1446188,  1.2502001, -0.1055813),
        ( 0.0217121, -0.2089821,  1.1872700)
    )

    /// Sony S-Gamut3 -> ITU-R BT.709 (D65)
    private static let sGamut3ToRec709 = makeRowMajorMatrix(
        ( 1.8940120, -0.7794408, -0.1145712),
        (-0.1066509,  1.2571186, -0.1504677),
        ( 0.0080054, -0.1120006,  1.1039952)
    )

    /// Canon Cinema Gamut -> ITU-R BT.709 (D65)
    private static let canonCinemaGamutToRec709 = makeRowMajorMatrix(
        ( 1.8399900, -0.6305000, -0.2094900),
        (-0.1055100,  1.3005900, -0.1950800),
        ( 0.0080600, -0.1605900,  1.1525300)
    )

    // MARK: - Soft Gamut Compression & Filmic Tone Mapping -> BT.1886 Rec.709

    /// Gently desaturates extreme out-of-gamut negative RGB components toward luminance instead of hard-clipping.
    private static func softGamutCompress(_ rgb: simd_double3) -> simd_double3 {
        let luma = max(0.0, 0.2126 * rgb.x + 0.7152 * rgb.y + 0.0722 * rgb.z)
        let minC = min(rgb.x, min(rgb.y, rgb.z))
        if minC < 0.0 && luma > 1e-6 {
            let t = luma / (luma - minC)
            let blended = simd_double3(repeating: luma) + (rgb - simd_double3(repeating: luma)) * t
            return simd_max(blended, simd_double3(repeating: 0.0))
        }
        return simd_max(rgb, simd_double3(repeating: 0.0))
    }

    /// Filmic highlight roll-off (Narkowicz ACES curve calibrated so 18% scene gray maps cleanly
    /// to ~43% Rec.709 — matching official camera Rec.709 monitoring LUTs) + BT.709/BT.1886 OETF.
    private static func filmicToneMapAndEncodeBT1886(_ lin: simd_double3) -> simd_double3 {
        func toneChannel(_ x: Double) -> Double {
            let v = max(0.0, x * 0.78)
            let num = v * (2.51 * v + 0.03)
            let den = v * (2.43 * v + 0.59) + 0.14
            return min(max(num / den, 0.0), 1.0)
        }

        // Per-channel roll-off naturally desaturates clipped highlights like film stock
        let tmR = toneChannel(lin.x)
        let tmG = toneChannel(lin.y)
        let tmB = toneChannel(lin.z)

        // Encode to BT.1886 / Rec.709 display signal (gamma ~2.4 with clean black toe)
        func encodeBT1886(_ c: Double) -> Double {
            let clamped = min(max(c, 0.0), 1.0)
            if clamped < 0.018 {
                return 4.5 * clamped
            } else {
                return 1.099 * pow(clamped, 0.45) - 0.099
            }
        }

        return simd_double3(
            min(max(encodeBT1886(tmR), 0.0), 1.0),
            min(max(encodeBT1886(tmG), 0.0), 1.0),
            min(max(encodeBT1886(tmB), 0.0), 1.0)
        )
    }
}
