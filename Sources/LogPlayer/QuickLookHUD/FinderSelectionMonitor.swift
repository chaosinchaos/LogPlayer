import Foundation
import AppKit
import ApplicationServices

public struct FinderSelectionSnapshot: Sendable {
    public let url: URL
    public let isVideo: Bool
    public let isLog: Bool
    public let logProfile: LogProfile
    public let source: String
    public let timestamp: Date
}

public enum FinderSortField: String, Sendable {
    case name
    case size
    case dateModified
    case dateCreated
    case dateAdded
    case kind
}

public struct FinderSortSpec: Equatable, Sendable {
    public let field: FinderSortField
    public let ascending: Bool

    public init(field: FinderSortField, ascending: Bool) {
        self.field = field
        self.ascending = ascending
    }

    public func sort(urls: [URL]) -> [URL] {
        let keys: Set<URLResourceKey> = [
            .fileSizeKey,
            .totalFileSizeKey,
            .contentModificationDateKey,
            .creationDateKey,
            .addedToDirectoryDateKey,
            .localizedTypeDescriptionKey
        ]

        struct Item {
            let url: URL
            let name: String
            let size: Int
            let modDate: Date
            let createDate: Date
            let addedDate: Date
            let kind: String
        }

        let items: [Item] = urls.map { url in
            let rv = try? url.resourceValues(forKeys: keys)
            return Item(
                url: url,
                name: url.lastPathComponent,
                size: rv?.fileSize ?? rv?.totalFileSize ?? 0,
                modDate: rv?.contentModificationDate ?? .distantPast,
                createDate: rv?.creationDate ?? .distantPast,
                addedDate: rv?.addedToDirectoryDate ?? rv?.contentModificationDate ?? .distantPast,
                kind: rv?.localizedTypeDescription ?? url.pathExtension.lowercased()
            )
        }

        let sorted = items.sorted { a, b in
            let cmp: ComparisonResult
            switch field {
            case .name:
                cmp = a.name.localizedStandardCompare(b.name)
            case .size:
                if a.size == b.size { cmp = .orderedSame }
                else { cmp = a.size < b.size ? .orderedAscending : .orderedDescending }
            case .dateModified:
                cmp = a.modDate.compare(b.modDate)
            case .dateCreated:
                cmp = a.createDate.compare(b.createDate)
            case .dateAdded:
                cmp = a.addedDate.compare(b.addedDate)
            case .kind:
                cmp = a.kind.localizedStandardCompare(b.kind)
            }

            if cmp == .orderedSame {
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
            return ascending ? (cmp == .orderedAscending) : (cmp == .orderedDescending)
        }

        return sorted.map(\.url)
    }
}

/// Reads the currently selected item and visual sort order in Finder (via Accessibility AXUIElement first,
/// with thread-safe AppleScript fallback) and detects whether Finder is currently editing text.
public final class FinderSelectionMonitor {
    public static let shared = FinderSelectionMonitor()

    private let lock = NSLock()
    private var cachedSnapshot: FinderSelectionSnapshot?
    private var lastFetchError: String?
    private let scriptQueue = DispatchQueue(label: "com.charlie.LogPlayer.finderAppleScript", qos: .userInteractive)
    private let bgQueue = DispatchQueue(label: "com.charlie.LogPlayer.finderSelection", qos: .userInteractive)

    private let scriptSource = """
    tell application "Finder"
        set sel to selection as alias list
        if (count of sel) > 0 then
            return POSIX path of (item 1 of sel)
        else
            return ""
        end if
    end tell
    """

    private let sortSpecScriptSource = """
    tell application "Finder"
        if (count of Finder windows) is 0 then return ""
        set w to front Finder window
        set v to current view of w
        if v is list view then
            set sc to name of sort column of list view options of w
            set sd to sort direction of list view options of w
            return "list|" & (sc as text) & "|" & (sd as text)
        else if v is icon view then
            set ar to arrangement of icon view options of w
            return "icon|" & (ar as text) & "|normal"
        end if
        return ""
    end tell
    """

    private init() {}

    public func lastErrorDescription() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return lastFetchError
    }

    /// Returns true if Finder is the active frontmost application.
    public func isFinderFrontmost() -> Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder"
    }

    /// Checks via Accessibility API whether focus is inside an active text input (renaming, search box, etc.).
    public func focusedTextInputRole() -> String? {
        let systemWide = AXUIElementCreateSystemWide()
        var focusedObj: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedObj)
        guard err == .success, let focused = focusedObj else {
            return nil
        }

        let axElement = focused as! AXUIElement
        var roleObj: CFTypeRef?
        let roleErr = AXUIElementCopyAttributeValue(axElement, kAXRoleAttribute as CFString, &roleObj)
        guard roleErr == .success, let role = roleObj as? String else {
            return nil
        }

        let textRoles: Set<String> = [
            kAXTextFieldRole as String,
            kAXTextAreaRole as String,
            kAXComboBoxRole as String,
            "AXSearchField"
        ]
        if textRoles.contains(role) {
            return role
        }

        var subroleObj: CFTypeRef?
        if AXUIElementCopyAttributeValue(axElement, kAXSubroleAttribute as CFString, &subroleObj) == .success,
           let subrole = subroleObj as? String,
           subrole == "AXSearchField" {
            return subrole
        }

        return nil
    }

    public func isFocusedOnTextInput() -> Bool {
        focusedTextInputRole() != nil
    }

    /// Clears any cached selection snapshot so the next query always reads Finder's live selection.
    public func invalidateCache() {
        lock.lock()
        cachedSnapshot = nil
        lock.unlock()
    }

    /// Warms the selection cache asynchronously (called after mouse clicks in Finder).
    public func refreshCacheAsync() {
        bgQueue.async { [weak self] in
            guard let self else { return }
            _ = self.querySelectionSync(useCacheIfFresh: false)
        }
    }

    /// Queries Finder's currently selected file URL and runs fast (<2ms) Log detection.
    public func querySelectionSync(useCacheIfFresh: Bool = true) -> FinderSelectionSnapshot? {
        if useCacheIfFresh {
            lock.lock()
            let cached = cachedSnapshot
            lock.unlock()
            if let cached, Date().timeIntervalSince(cached.timestamp) < 0.45 {
                return cached
            }
        }

        var source = "AX"
        var selectedURL = fetchFinderSelectedURLViaAX()

        if selectedURL == nil {
            source = "AppleScript"
            selectedURL = fetchFinderSelectedURLViaAppleScript()
        }

        guard let url = selectedURL else {
            lock.lock()
            cachedSnapshot = nil
            lock.unlock()
            return nil
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            lock.lock()
            cachedSnapshot = nil
            lastFetchError = "当前选中项为文件夹：\(url.lastPathComponent)"
            lock.unlock()
            return nil
        }

        let ext = url.pathExtension.lowercased()
        let isVideo = VideoPlayerController.supportedVideoExtensions.contains(ext)
        let meta = isVideo ? LogMetadataParser.inspect(url: url) : VideoLogMetadata()

        let snap = FinderSelectionSnapshot(
            url: url,
            isVideo: isVideo,
            isLog: meta.isLog,
            logProfile: meta.logProfile,
            source: source,
            timestamp: Date()
        )
        lock.lock()
        cachedSnapshot = snap
        lastFetchError = nil
        lock.unlock()
        return snap
    }

    // MARK: - Finder Visual Sort Order Resolution

    public struct OrderedVideosResult: Sendable {
        public let videos: [URL]
        public let methodDescription: String
    }

    /// Returns video URLs ordered to match Finder's current window sorting (Size, Date Modified,
    /// Date Created, Date Added, Kind, Name, ascending or descending).
    /// Call this BEFORE activating LogPlayer's window while Finder's focused element is still active.
    public func fetchOrderedVideos(around selectedURL: URL) -> [URL]? {
        fetchOrderedVideosWithInfo(around: selectedURL)?.videos
    }

    public func fetchOrderedVideosWithInfo(around selectedURL: URL) -> OrderedVideosResult? {
        let dir = selectedURL.deletingLastPathComponent()
        let dirVideos: [URL] = (try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ))?.filter {
            VideoPlayerController.supportedVideoExtensions.contains($0.pathExtension.lowercased())
        } ?? []

        let selectedPath = selectedURL.standardizedFileURL.path

        // 1. Try direct Finder AX visual order (exact row order shown on screen!)
        let axResult = fetchFinderContainerOrderAndSortViaAX(selectedPath: selectedPath)

        // If AX captured ALL videos in the folder (or a cross-folder search/recents list),
        // trust Finder's exact on-screen row order directly!
        if let axVideos = axResult.videos,
           axVideos.contains(where: { $0.standardizedFileURL.path == selectedPath }) {
            let isCrossFolder = axVideos.contains {
                $0.deletingLastPathComponent().standardizedFileURL.path != dir.standardizedFileURL.path
            }
            if isCrossFolder || axVideos.count >= dirVideos.count {
                return OrderedVideosResult(videos: axVideos, methodDescription: "Finder 视图实时顺序 (AX, \(axVideos.count)项)")
            }
        }

        // 2. For large virtualized folders where AXRows only exposes visible rows,
        //    use the active sort column + direction read from AX header (zero AppleEvents)
        //    or AppleScript sort-column fallback to sort the full directory cleanly.
        if !dirVideos.isEmpty {
            if let sortSpec = axResult.sortSpec {
                let dirLabel = sortSpec.ascending ? "升序" : "降序"
                return OrderedVideosResult(
                    videos: sortSpec.sort(urls: dirVideos),
                    methodDescription: "Finder 表头排序 (\(sortSpec.field.rawValue) \(dirLabel))"
                )
            }
            if let sortSpec = fetchFinderSortSpecViaAppleScript() {
                let dirLabel = sortSpec.ascending ? "升序" : "降序"
                return OrderedVideosResult(
                    videos: sortSpec.sort(urls: dirVideos),
                    methodDescription: "Finder 窗口排序 (\(sortSpec.field.rawValue) \(dirLabel))"
                )
            }
        }

        // 3. Partial AX list fallback if it has multiple videos including selectedURL
        if let axVideos = axResult.videos,
           axVideos.count > 1,
           axVideos.contains(where: { $0.standardizedFileURL.path == selectedPath }) {
            return OrderedVideosResult(videos: axVideos, methodDescription: "Finder 可见行顺序 (AX, \(axVideos.count)项)")
        }

        return nil
    }

    private struct AXContainerOrderResult {
        var videos: [URL]?
        var sortSpec: FinderSortSpec?
    }

    private func fetchFinderContainerOrderAndSortViaAX(selectedPath: String) -> AXContainerOrderResult {
        guard let finderPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier else {
            return AXContainerOrderResult()
        }
        let finderApp = AXUIElementCreateApplication(finderPID)

        // Locate the active file container (AXOutline / AXTable / AXList / AXGroup)
        var candidateContainers: [AXUIElement] = []

        var focusedObj: CFTypeRef?
        if AXUIElementCopyAttributeValue(finderApp, kAXFocusedUIElementAttribute as CFString, &focusedObj) == .success,
           let focused = focusedObj {
            var cur: AXUIElement? = (focused as! AXUIElement)
            for _ in 0..<8 {
                guard let el = cur else { break }
                candidateContainers.append(el)
                var parentObj: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parentObj) == .success,
                   let p = parentObj {
                    cur = (p as! AXUIElement)
                } else {
                    break
                }
            }
        }

        // Also search the front Finder window's AXOutline / AXList if focused element wasn't inside one
        var winObj: CFTypeRef?
        if AXUIElementCopyAttributeValue(finderApp, kAXFocusedWindowAttribute as CFString, &winObj) == .success,
           let win = winObj {
            collectFileListContainers(from: win as! AXUIElement, depth: 0, into: &candidateContainers)
        }

        var detectedSortSpec: FinderSortSpec?
        var bestVideos: [URL]?

        for container in candidateContainers {
            let role = copyAXString(container, attr: kAXRoleAttribute) ?? ""

            // Read sort column & direction from AXOutline / AXTable column header
            if detectedSortSpec == nil && (role == kAXOutlineRole as String || role == kAXTableRole as String) {
                detectedSortSpec = extractSortSpecFromOutlineHeader(container)
            }

            // List view / Column view: AXRows is strictly ordered in Finder's visual sort order
            if role == kAXOutlineRole as String || role == kAXTableRole as String {
                var rowsObj: CFTypeRef?
                if AXUIElementCopyAttributeValue(container, kAXRowsAttribute as CFString, &rowsObj) == .success,
                   let rows = rowsObj as? [AXUIElement], !rows.isEmpty {
                    let urls = extractOrderedVideoURLs(from: rows)
                    if urls.contains(where: { $0.standardizedFileURL.path == selectedPath }) {
                        if bestVideos == nil || urls.count > (bestVideos?.count ?? 0) {
                            bestVideos = urls
                        }
                    }
                }
            } else if role == kAXListRole as String || role == kAXGroupRole as String {
                // Icon view / Gallery view / Desktop: children with AXURL + AXPosition
                var childrenObj: CFTypeRef?
                if AXUIElementCopyAttributeValue(container, kAXChildrenAttribute as CFString, &childrenObj) == .success,
                   let children = childrenObj as? [AXUIElement], children.count >= 2 {
                    let urls = extractOrderedVideoURLsFromIconChildren(children)
                    if urls.contains(where: { $0.standardizedFileURL.path == selectedPath }) {
                        if bestVideos == nil || urls.count > (bestVideos?.count ?? 0) {
                            bestVideos = urls
                        }
                    }
                }
            }
        }

        return AXContainerOrderResult(videos: bestVideos, sortSpec: detectedSortSpec)
    }

    private func collectFileListContainers(from root: AXUIElement, depth: Int, into result: inout [AXUIElement]) {
        guard depth < 10, result.count < 32 else { return }
        let role = copyAXString(root, attr: kAXRoleAttribute) ?? ""
        if role == kAXOutlineRole as String || role == kAXTableRole as String || role == kAXListRole as String {
            result.append(root)
            return
        }
        var childrenObj: CFTypeRef?
        guard AXUIElementCopyAttributeValue(root, kAXChildrenAttribute as CFString, &childrenObj) == .success,
              let children = childrenObj as? [AXUIElement] else {
            return
        }
        for child in children.prefix(24) {
            collectFileListContainers(from: child, depth: depth + 1, into: &result)
        }
    }

    private func extractOrderedVideoURLs(from rows: [AXUIElement]) -> [URL] {
        var result: [URL] = []
        var seen = Set<String>()
        for row in rows {
            guard let url = extractSingleURL(from: row), url.isFileURL else { continue }
            let ext = url.pathExtension.lowercased()
            guard VideoPlayerController.supportedVideoExtensions.contains(ext) else { continue }
            let path = url.standardizedFileURL.path
            guard !seen.contains(path) else { continue }
            seen.insert(path)
            result.append(url)
        }
        return result
    }

    private func extractOrderedVideoURLsFromIconChildren(_ children: [AXUIElement]) -> [URL] {
        var positioned: [(url: URL, pos: CGPoint, index: Int)] = []
        var seen = Set<String>()
        for (idx, child) in children.enumerated() {
            guard let url = extractSingleURL(from: child), url.isFileURL else { continue }
            let ext = url.pathExtension.lowercased()
            guard VideoPlayerController.supportedVideoExtensions.contains(ext) else { continue }
            let path = url.standardizedFileURL.path
            guard !seen.contains(path) else { continue }
            seen.insert(path)
            let pos = copyAXPosition(child) ?? CGPoint(x: CGFloat(idx), y: 0)
            positioned.append((url, pos, idx))
        }
        // Visual reading order: top-to-bottom rows (24pt row bucket), left-to-right within each row
        let sorted = positioned.sorted { a, b in
            let rowA = Int(round(a.pos.y / 24.0))
            let rowB = Int(round(b.pos.y / 24.0))
            if rowA != rowB { return rowA < rowB }
            if abs(a.pos.x - b.pos.x) > 2 { return a.pos.x < b.pos.x }
            return a.index < b.index
        }
        return sorted.map(\.url)
    }

    private func extractSingleURL(from element: AXUIElement, depth: Int = 0) -> URL? {
        guard depth < 4 else { return nil }
        if let url = copyAXURL(from: element), url.isFileURL {
            return url
        }
        var childObj: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childObj) == .success,
           let children = childObj as? [AXUIElement] {
            for child in children.prefix(6) {
                if let url = extractSingleURL(from: child, depth: depth + 1) {
                    return url
                }
            }
        }
        return nil
    }

    private func extractSortSpecFromOutlineHeader(_ outline: AXUIElement) -> FinderSortSpec? {
        // Finder's AXOutline exposes AXHeader (AXGroup) containing AXButton column headers,
        // each with AXSortDirection ("AXAscendingSortDirection" / "AXDescendingSortDirection")
        var headerObj: CFTypeRef?
        var buttons: [AXUIElement] = []

        if AXUIElementCopyAttributeValue(outline, kAXHeaderAttribute as CFString, &headerObj) == .success,
           let header = headerObj {
            var kidsObj: CFTypeRef?
            if AXUIElementCopyAttributeValue(header as! AXUIElement, kAXChildrenAttribute as CFString, &kidsObj) == .success,
               let kids = kidsObj as? [AXUIElement] {
                buttons.append(contentsOf: kids)
            }
        }

        if buttons.isEmpty {
            // Also check AXColumns -> AXHeader on each column
            var colsObj: CFTypeRef?
            if AXUIElementCopyAttributeValue(outline, kAXColumnsAttribute as CFString, &colsObj) == .success,
               let cols = colsObj as? [AXUIElement] {
                for col in cols {
                    var hObj: CFTypeRef?
                    if AXUIElementCopyAttributeValue(col, kAXHeaderAttribute as CFString, &hObj) == .success,
                       let h = hObj {
                        buttons.append(h as! AXUIElement)
                    }
                }
            }
        }

        for btn in buttons {
            guard let dir = copyAXString(btn, attr: "AXSortDirection") else { continue }
            let lowerDir = dir.lowercased()
            let ascending: Bool
            if lowerDir.contains("ascending") {
                ascending = true
            } else if lowerDir.contains("descending") {
                ascending = false
            } else {
                continue
            }

            let idStr = (copyAXString(btn, attr: kAXIdentifierAttribute) ?? "").lowercased()
            let titleStr = (copyAXString(btn, attr: kAXTitleAttribute) ?? "").lowercased()
            let descStr = (copyAXString(btn, attr: kAXDescriptionAttribute) ?? "").lowercased()
            let combined = "\(idStr) \(titleStr) \(descStr)"

            if let field = Self.mapSortColumnName(combined) {
                return FinderSortSpec(field: field, ascending: ascending)
            }
        }
        return nil
    }

    private func fetchFinderSortSpecViaAppleScript() -> FinderSortSpec? {
        return scriptQueue.sync {
            guard let script = NSAppleScript(source: sortSpecScriptSource) else { return nil }
            var err: NSDictionary?
            let desc = script.executeAndReturnError(&err)
            guard err == nil, let raw = desc.stringValue, !raw.isEmpty else { return nil }
            let parts = raw.split(separator: "|", omittingEmptySubsequences: false).map { String($0).lowercased() }
            guard parts.count >= 3 else { return nil }
            let colName = parts[1]
            let dirStr = parts[2]
            guard let field = Self.mapSortColumnName(colName) else { return nil }
            let ascending = !dirStr.contains("revers") && !dirStr.contains("desc")
            return FinderSortSpec(field: field, ascending: ascending)
        }
    }

    public static func mapSortColumnName(_ raw: String) -> FinderSortField? {
        let s = raw.lowercased()
        if s.contains("size") || s.contains("大小") {
            return .size
        }
        if s.contains("modif") || s.contains("修改") {
            return .dateModified
        }
        if s.contains("creat") || s.contains("创建") || s.contains("製作") {
            return .dateCreated
        }
        if s.contains("added") || s.contains("添加") || s.contains("加入") {
            return .dateAdded
        }
        if s.contains("kind") || s.contains("种类") || s.contains("種類") || s.contains("类型") {
            return .kind
        }
        if s.contains("name") || s.contains("名称") || s.contains("名稱") {
            return .name
        }
        return nil
    }

    /// Syncs Finder's selection highlight to `targetURL` inside the current frontmost Finder window
    /// without opening a new window or stealing focus.
    /// Tries direct Accessibility (`AXUIElement`) first (<2ms), then falls back to Finder AppleScript
    /// (`set selection to ...`) for virtualized off-screen rows.
    @discardableResult
    public func selectFileInFinder(_ targetURL: URL) -> Bool {
        if selectFileInFinderViaAX(targetURL) {
            return true
        }
        return selectFileInFinderViaAppleScript(targetURL)
    }

    public func selectFileInFinderAsync(_ targetURL: URL) {
        bgQueue.async { [weak self] in
            _ = self?.selectFileInFinder(targetURL)
        }
    }

    private func selectFileInFinderViaAX(_ targetURL: URL) -> Bool {
        guard let finderPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier else {
            return false
        }
        let targetPath = targetURL.standardizedFileURL.path
        let finderApp = AXUIElementCreateApplication(finderPID)

        var candidateContainers: [AXUIElement] = []

        var focusedObj: CFTypeRef?
        if AXUIElementCopyAttributeValue(finderApp, kAXFocusedUIElementAttribute as CFString, &focusedObj) == .success,
           let focused = focusedObj {
            var cur: AXUIElement? = (focused as! AXUIElement)
            for _ in 0..<8 {
                guard let el = cur else { break }
                candidateContainers.append(el)
                var parentObj: CFTypeRef?
                if AXUIElementCopyAttributeValue(el, kAXParentAttribute as CFString, &parentObj) == .success,
                   let p = parentObj {
                    cur = (p as! AXUIElement)
                } else {
                    break
                }
            }
        }

        // Finder is not frontmost while Quick Look HUD is open, so check kAXMainWindowAttribute & kAXWindowsAttribute too
        for winAttr in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var winObj: CFTypeRef?
            if AXUIElementCopyAttributeValue(finderApp, winAttr as CFString, &winObj) == .success,
               let win = winObj {
                collectFileListContainers(from: win as! AXUIElement, depth: 0, into: &candidateContainers)
            }
        }
        if candidateContainers.isEmpty {
            var winsObj: CFTypeRef?
            if AXUIElementCopyAttributeValue(finderApp, kAXWindowsAttribute as CFString, &winsObj) == .success,
               let wins = winsObj as? [AXUIElement],
               let frontWin = wins.first {
                collectFileListContainers(from: frontWin, depth: 0, into: &candidateContainers)
            }
        }

        for container in candidateContainers {
            let role = copyAXString(container, attr: kAXRoleAttribute) ?? ""

            if role == kAXOutlineRole as String || role == kAXTableRole as String {
                var rowsObj: CFTypeRef?
                guard AXUIElementCopyAttributeValue(container, kAXRowsAttribute as CFString, &rowsObj) == .success,
                      let rows = rowsObj as? [AXUIElement] else {
                    continue
                }
                if let matchRow = rows.first(where: { extractSingleURL(from: $0)?.standardizedFileURL.path == targetPath }) {
                    let setRowsErr = AXUIElementSetAttributeValue(
                        container,
                        kAXSelectedRowsAttribute as CFString,
                        [matchRow] as CFArray
                    )
                    _ = AXUIElementPerformAction(matchRow, "AXScrollToVisible" as CFString)
                    if setRowsErr == .success {
                        return true
                    }
                    let setRowSelErr = AXUIElementSetAttributeValue(matchRow, kAXSelectedAttribute as CFString, kCFBooleanTrue)
                    if setRowSelErr == .success {
                        return true
                    }
                }
            } else if role == kAXListRole as String || role == kAXGroupRole as String {
                var childrenObj: CFTypeRef?
                guard AXUIElementCopyAttributeValue(container, kAXChildrenAttribute as CFString, &childrenObj) == .success,
                      let children = childrenObj as? [AXUIElement] else {
                    continue
                }
                if let matchItem = children.first(where: { extractSingleURL(from: $0)?.standardizedFileURL.path == targetPath }) {
                    let setSelErr = AXUIElementSetAttributeValue(
                        container,
                        kAXSelectedChildrenAttribute as CFString,
                        [matchItem] as CFArray
                    )
                    _ = AXUIElementPerformAction(matchItem, "AXScrollToVisible" as CFString)
                    if setSelErr == .success {
                        return true
                    }
                }
            }
        }

        return false
    }

    private func selectFileInFinderViaAppleScript(_ targetURL: URL) -> Bool {
        let escapedPath = targetURL.standardizedFileURL.path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let source = """
        tell application "Finder"
            set selection to (POSIX file "\(escapedPath)" as alias)
        end tell
        """
        return scriptQueue.sync {
            guard let script = NSAppleScript(source: source) else { return false }
            var errorInfo: NSDictionary?
            script.executeAndReturnError(&errorInfo)
            return errorInfo == nil
        }
    }

    // MARK: - Method 1: Direct Accessibility AXUIElement Selection Reader

    private func fetchFinderSelectedURLViaAX() -> URL? {
        guard let finderPID = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.processIdentifier else {
            return nil
        }
        let finderApp = AXUIElementCreateApplication(finderPID)

        var focusedObj: CFTypeRef?
        if AXUIElementCopyAttributeValue(finderApp, kAXFocusedUIElementAttribute as CFString, &focusedObj) == .success,
           let focused = focusedObj {
            if let url = extractSelectedFileURL(from: focused as! AXUIElement, depth: 0) {
                return url
            }
        }

        var winObj: CFTypeRef?
        if AXUIElementCopyAttributeValue(finderApp, kAXFocusedWindowAttribute as CFString, &winObj) == .success,
           let win = winObj {
            if let url = extractSelectedFileURL(from: win as! AXUIElement, depth: 0) {
                return url
            }
        }

        return nil
    }

    private func extractSelectedFileURL(from element: AXUIElement, depth: Int) -> URL? {
        guard depth < 5 else { return nil }

        if let url = copyAXURL(from: element), url.isFileURL {
            return url
        }

        for attr in [kAXSelectedChildrenAttribute, kAXSelectedRowsAttribute, kAXSelectedCellsAttribute] {
            var arrObj: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, attr as CFString, &arrObj) == .success,
               let items = arrObj as? [AXUIElement],
               let first = items.first {
                if let url = extractSingleURL(from: first) {
                    return url
                }
            }
        }

        return nil
    }

    private func copyAXURL(from element: AXUIElement) -> URL? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXURLAttribute as CFString, &val) == .success,
              let raw = val else {
            return nil
        }
        if let url = raw as? URL { return url }
        if let str = raw as? String { return URL(string: str) }
        return nil
    }

    private func copyAXString(_ element: AXUIElement, attr: String) -> String? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attr as CFString, &val) == .success else {
            return nil
        }
        return val as? String
    }

    private func copyAXPosition(_ element: AXUIElement) -> CGPoint? {
        var val: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &val) == .success,
              let raw = val,
              CFGetTypeID(raw) == AXValueGetTypeID() else {
            return nil
        }
        var pt = CGPoint.zero
        if AXValueGetValue(raw as! AXValue, .cgPoint, &pt) {
            return pt
        }
        return nil
    }

    // MARK: - Method 2: Thread-Safe AppleScript Fallback

    private func fetchFinderSelectedURLViaAppleScript() -> URL? {
        return scriptQueue.sync {
            guard let script = NSAppleScript(source: scriptSource) else {
                setLastError("无法初始化 Finder AppleScript")
                return nil
            }
            var errorInfo: NSDictionary?
            let descriptor = script.executeAndReturnError(&errorInfo)
            if let errorInfo {
                let code = errorInfo[NSAppleScript.errorNumber] as? Int ?? 0
                let msg = errorInfo[NSAppleScript.errorBriefMessage] as? String ?? errorInfo.description
                if code == -1743 {
                    setLastError("缺少「自动化 → 访达」权限 (-1743)，请在系统设置→隐私与安全性→自动化中勾选访达")
                } else {
                    setLastError("AppleScript 错误 (\(code)): \(msg)")
                }
                return nil
            }
            guard let path = descriptor.stringValue, !path.isEmpty else {
                setLastError("Finder 当前未选中任何文件")
                return nil
            }
            return URL(fileURLWithPath: path)
        }
    }

    private func setLastError(_ msg: String) {
        lock.lock()
        lastFetchError = msg
        lock.unlock()
    }
}
