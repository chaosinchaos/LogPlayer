import Foundation
import Combine

public enum LUTAutoMode: String, CaseIterable, Identifiable {
    case smartAuto = "smartAuto"
    case alwaysOn = "alwaysOn"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .smartAuto: return "智能识别 Log 元数据自动套用对应 LUT（推荐）"
        case .alwaysOn: return "打开所有视频始终套用 LUT"
        }
    }
}

public enum FinderSpacebarScope: String, CaseIterable, Identifiable {
    case logOnly = "logOnly"
    case allVideos = "allVideos"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .logOnly: return "仅 Log 视频（普通文件放行给系统原生 Quick Look）"
        case .allVideos: return "所有 MOV / MP4 视频"
        }
    }
}

@MainActor
public final class AppSettings: ObservableObject {
    public static let shared = AppSettings()

    private let defaults = UserDefaults.standard

    @Published public var lutAutoMode: LUTAutoMode {
        didSet { defaults.set(lutAutoMode.rawValue, forKey: Keys.lutAutoMode) }
    }

    /// Fallback default LUT ID when a video's Log profile is unknown or manually forced.
    @Published public var selectedLUTID: String? {
        didSet { defaults.set(selectedLUTID, forKey: Keys.selectedLUTID) }
    }

    /// Per-LogProfile default LUT mapping: `[LogProfile.rawValue: LUTDescriptor.id]`.
    @Published public var profileLUTMapping: [String: String] {
        didSet { defaults.set(profileLUTMapping, forKey: Keys.profileLUTMapping) }
    }

    @Published public var finderSpacebarEnabled: Bool {
        didSet { defaults.set(finderSpacebarEnabled, forKey: Keys.finderSpacebarEnabled) }
    }

    @Published public var finderSpacebarScope: FinderSpacebarScope {
        didSet { defaults.set(finderSpacebarScope.rawValue, forKey: Keys.finderSpacebarScope) }
    }

    @Published public var optionSpaceHotkeyEnabled: Bool {
        didSet { defaults.set(optionSpaceHotkeyEnabled, forKey: Keys.optionSpaceHotkeyEnabled) }
    }

    @Published public var loopPlayback: Bool {
        didSet { defaults.set(loopPlayback, forKey: Keys.loopPlayback) }
    }

    @Published public var defaultLUTIntensity: Double {
        didSet { defaults.set(defaultLUTIntensity, forKey: Keys.defaultLUTIntensity) }
    }

    @Published public var keepMenuBarRunning: Bool {
        didSet { defaults.set(keepMenuBarRunning, forKey: Keys.keepMenuBarRunning) }
    }

    private enum Keys {
        static let lutAutoMode = "lutAutoMode"
        static let selectedLUTID = "selectedLUTID"
        static let profileLUTMapping = "profileLUTMapping"
        static let finderSpacebarEnabled = "finderSpacebarEnabled"
        static let finderSpacebarScope = "finderSpacebarScope"
        static let optionSpaceHotkeyEnabled = "optionSpaceHotkeyEnabled"
        static let loopPlayback = "loopPlayback"
        static let defaultLUTIntensity = "defaultLUTIntensity"
        static let keepMenuBarRunning = "keepMenuBarRunning"
    }

    private init() {
        if let raw = defaults.string(forKey: Keys.lutAutoMode), let mode = LUTAutoMode(rawValue: raw) {
            self.lutAutoMode = mode
        } else {
            self.lutAutoMode = .smartAuto
        }

        self.selectedLUTID = defaults.string(forKey: Keys.selectedLUTID)

        if let savedMap = defaults.dictionary(forKey: Keys.profileLUTMapping) as? [String: String] {
            self.profileLUTMapping = savedMap
        } else {
            self.profileLUTMapping = [:]
        }

        if defaults.object(forKey: Keys.finderSpacebarEnabled) != nil {
            self.finderSpacebarEnabled = defaults.bool(forKey: Keys.finderSpacebarEnabled)
        } else {
            self.finderSpacebarEnabled = true
        }

        if let raw = defaults.string(forKey: Keys.finderSpacebarScope) {
            if raw == "nlogOnly" {
                self.finderSpacebarScope = .logOnly
            } else {
                self.finderSpacebarScope = FinderSpacebarScope(rawValue: raw) ?? .logOnly
            }
        } else {
            self.finderSpacebarScope = .logOnly
        }

        if defaults.object(forKey: Keys.optionSpaceHotkeyEnabled) != nil {
            self.optionSpaceHotkeyEnabled = defaults.bool(forKey: Keys.optionSpaceHotkeyEnabled)
        } else {
            self.optionSpaceHotkeyEnabled = true
        }

        if defaults.object(forKey: Keys.loopPlayback) != nil {
            self.loopPlayback = defaults.bool(forKey: Keys.loopPlayback)
        } else {
            self.loopPlayback = true
        }

        if defaults.object(forKey: Keys.defaultLUTIntensity) != nil {
            self.defaultLUTIntensity = defaults.double(forKey: Keys.defaultLUTIntensity)
        } else {
            self.defaultLUTIntensity = 1.0
        }

        if defaults.object(forKey: Keys.keepMenuBarRunning) != nil {
            self.keepMenuBarRunning = defaults.bool(forKey: Keys.keepMenuBarRunning)
        } else {
            self.keepMenuBarRunning = true
        }
    }

    /// Resolves the effective LUT ID for a given Log profile:
    /// 1. User's explicit per-profile mapping (if valid)
    /// 2. Recommended built-in/bundled LUT for that exact Log profile
    public func resolvedLUTID(for profile: LogProfile, colorGamut: String? = nil) -> String {
        if let mapped = profileLUTMapping[profile.rawValue],
           LUTLibrary.shared.descriptor(forID: mapped) != nil {
            return mapped
        }
        return LUTLibrary.shared.recommendedDefaultLUTID(for: profile, colorGamut: colorGamut)
    }

    public func setDefaultLUT(_ lutID: String, for profile: LogProfile) {
        profileLUTMapping[profile.rawValue] = lutID
    }

    public func resetAllProfileMappings() {
        profileLUTMapping = [:]
    }
}
