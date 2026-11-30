import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import UniformTypeIdentifiers

// MARK: - Window Enumeration, Focus & Management Engine (Public APIs Only)

public final class WindowEngine {
    private var mruTimestamps: [pid_t: Date] = [:]
    private var cachedWindowsByPID: [pid_t: [ManagedWindow]] = [:]
    private var workspaceObserver: NSObjectProtocol?
    private var terminateObserver: NSObjectProtocol?

    public init() {
        let now = Date()
        for (idx, app) in NSWorkspace.shared.runningApplications.enumerated() where app.activationPolicy == .regular {
            mruTimestamps[app.processIdentifier] = now.addingTimeInterval(-Double(idx))
        }
        if let front = NSWorkspace.shared.frontmostApplication {
            mruTimestamps[front.processIdentifier] = Date()
        }

        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                self?.mruTimestamps[app.processIdentifier] = Date()
            }
        }

        terminateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                self?.mruTimestamps.removeValue(forKey: app.processIdentifier)
                self?.cachedWindowsByPID.removeValue(forKey: app.processIdentifier)
            }
        }
    }

    deinit {
        if let obs = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        if let obs = terminateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
    }

    public func frontmostBundleIdentifier() -> String? {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    }

    // MARK: - Snapshot Running Apps & Sub-Windows

    public func snapshotRunningApps(settings: AppSettings) -> [RunningAppGroup] {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let cgMap = fetchCGWindowMap()
        let trusted = AXIsProcessTrusted()
        let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier

        let running = NSWorkspace.shared.runningApplications.filter { app in
            guard app.activationPolicy == .regular else { return false }
            guard app.processIdentifier != selfPID else { return false }
            guard !app.isTerminated else { return false }
            if !settings.showHiddenApps && app.isHidden { return false }
            return true
        }

        // Capture lightweight AppKit metadata on the calling thread, sort & trim BEFORE cross-process AX IPC.
        struct AppDescriptor {
            let pid: pid_t
            let name: String
            let bundleID: String
            let icon: NSImage
            let isActive: Bool
            let isHidden: Bool
        }

        var descriptors: [AppDescriptor] = running.map { app in
            let pid = app.processIdentifier
            return AppDescriptor(
                pid: pid,
                name: app.localizedName ?? "App",
                bundleID: app.bundleIdentifier ?? "pid.\(pid)",
                icon: app.icon ?? NSWorkspace.shared.icon(for: .application),
                isActive: pid == frontPID,
                isHidden: app.isHidden
            )
        }

        switch settings.appSortOrder {
        case .mostRecentlyUsed:
            descriptors.sort { a, b in
                let ta = mruTimestamps[a.pid] ?? .distantPast
                let tb = mruTimestamps[b.pid] ?? .distantPast
                if ta != tb { return ta > tb }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
        case .alphabetical:
            descriptors.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }

        if descriptors.count > settings.maxInnerItems {
            descriptors = Array(descriptors.prefix(settings.maxInnerItems))
        }

        let protectedBrowsers = Set(settings.protectedBrowserBundleIDs)
        let includeMinimized = settings.showMinimizedWindows
        let cachedSnapshot = cachedWindowsByPID

        // Query each app's AX windows/tabs concurrently so 12 apps resolve in ~60-120ms instead of ~800ms.
        let lock = NSLock()
        var windowsPerIndex = Array<[ManagedWindow]>(repeating: [], count: descriptors.count)

        DispatchQueue.concurrentPerform(iterations: descriptors.count) { idx in
            let desc = descriptors[idx]
            let cgWindows = cgMap[desc.pid] ?? []
            var windows: [ManagedWindow] = []

            if trusted {
                windows = self.enumerateAXWindows(
                    pid: desc.pid,
                    appName: desc.name,
                    bundleID: desc.bundleID,
                    cgWindows: cgWindows,
                    includeMinimized: includeMinimized,
                    protectedBrowserBundleIDs: protectedBrowsers
                )
            }

            if windows.isEmpty && !cgWindows.isEmpty {
                windows = cgWindows.enumerated().map { cIdx, info in
                    ManagedWindow(
                        id: "cg-\(desc.pid)-\(info.windowID)",
                        pid: desc.pid,
                        appName: desc.name,
                        bundleIdentifier: desc.bundleID,
                        title: info.title.isEmpty ? desc.name : info.title,
                        windowNumber: info.windowID,
                        axIndex: cIdx,
                        frameAX: info.bounds,
                        isMinimized: !info.isOnScreen && !desc.isHidden,
                        isMain: cIdx == 0,
                        isOnScreen: info.isOnScreen
                    )
                }
            }

            lock.lock()
            windowsPerIndex[idx] = windows
            lock.unlock()
        }

        var groups: [RunningAppGroup] = []
        groups.reserveCapacity(descriptors.count)

        for (idx, desc) in descriptors.enumerated() {
            var windows = windowsPerIndex[idx]

            // Cache active windows so we remember windows across Spaces when user switches Space.
            if !windows.isEmpty {
                cachedWindowsByPID[desc.pid] = windows
            } else if let cached = cachedSnapshot[desc.pid], !cached.isEmpty {
                windows = cached.map { w in
                    ManagedWindow(
                        id: w.id,
                        pid: w.pid,
                        appName: w.appName,
                        bundleIdentifier: w.bundleIdentifier,
                        title: w.title,
                        windowNumber: w.windowNumber,
                        axIndex: w.axIndex,
                        frameAX: w.frameAX,
                        isMinimized: w.isMinimized,
                        isMain: w.isMain,
                        isOnScreen: false,
                        isCachedFromOtherSpace: true,
                        tabActivation: w.tabActivation
                    )
                }
            }

            groups.append(
                RunningAppGroup(
                    id: "\(desc.pid)",
                    pid: desc.pid,
                    name: desc.name,
                    bundleIdentifier: desc.bundleID,
                    icon: desc.icon,
                    isActive: desc.isActive,
                    isHidden: desc.isHidden,
                    windows: windows
                )
            )
        }

        return groups
    }

    // MARK: - Window Actions

    public func focusApp(pid: pid_t) {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return }
        if app.isHidden {
            app.unhide()
        }
        if AXIsProcessTrusted() {
            let axApp = AXUIElementCreateApplication(pid)
            AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
        app.activate()
        mruTimestamps[pid] = Date()
    }

    public func focusWindow(_ window: ManagedWindow) {
        guard let app = NSRunningApplication(processIdentifier: window.pid) else { return }
        if app.isHidden {
            app.unhide()
        }

        if AXIsProcessTrusted() {
            let axApp = AXUIElementCreateApplication(window.pid)
            AXUIElementSetMessagingTimeout(axApp, 0.15)

            if let axWin = resolveAXWindow(for: window) {
                if isWindowMinimized(axWin) {
                    AXUIElementSetAttributeValue(axWin, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                }
                AXUIElementPerformAction(axWin, kAXRaiseAction as CFString)
                AXUIElementSetAttributeValue(axWin, kAXMainAttribute as CFString, kCFBooleanTrue)
                AXUIElementSetAttributeValue(axWin, kAXFocusedAttribute as CFString, kCFBooleanTrue)

                if case let .axTabButton(tabTitle, tabIndex) = window.tabActivation {
                    _ = activateAXTabButton(in: axWin, title: tabTitle, index: tabIndex)
                }
            }

            if case let .windowMenuItem(rawTitle, menuIndex) = window.tabActivation {
                _ = activateWindowMenuItem(axApp: axApp, rawTitle: rawTitle, cleanTitle: window.title, menuIndex: menuIndex)
            }

            AXUIElementSetAttributeValue(axApp, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }

        app.activate()
        mruTimestamps[window.pid] = Date()
    }

    @discardableResult
    public func closeWindow(_ window: ManagedWindow) -> Bool {
        guard AXIsProcessTrusted() else { return false }

        switch window.tabActivation {
        case .axTabButton(let tabTitle, let tabIndex):
            guard let axWin = resolveAXWindow(for: window),
                  let tabButton = resolveAXTabButton(in: axWin, title: tabTitle, index: tabIndex),
                  let children = copyElementArrayAttribute(tabButton, kAXChildrenAttribute as CFString) else {
                return false
            }
            // Only press a tab's own close button; never close the entire host window.
            if let closeBtn = children.first(where: { copyStringAttribute($0, kAXRoleAttribute as CFString) == (kAXButtonRole as String) }) {
                return AXUIElementPerformAction(closeBtn, kAXPressAction as CFString) == .success
            }
            return false

        case .windowMenuItem(let rawTitle, let menuIndex):
            // Switch to the target WPS tab first, verify it became active, then invoke File -> Close (closes only that tab).
            let axApp = AXUIElementCreateApplication(window.pid)
            AXUIElementSetMessagingTimeout(axApp, 0.15)
            guard activateWindowMenuItem(axApp: axApp, rawTitle: rawTitle, cleanTitle: window.title, menuIndex: menuIndex) else {
                return false
            }
            usleep(60_000)
            if let axWin = resolveAXWindow(for: window) {
                let currentTitle = copyStringAttribute(axWin, kAXTitleAttribute as CFString) ?? ""
                if !currentTitle.isEmpty && !currentTitle.localizedCaseInsensitiveContains(window.title) && !window.title.localizedCaseInsensitiveContains(currentTitle) {
                    return false
                }
            }
            return triggerMenuItem(axApp: axApp, topMenuTitles: ["文件", "File"], itemTitles: ["关闭", "Close"])

        case .none:
            guard let axWin = resolveAXWindow(for: window) else { return false }
            var closeButtonRef: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(axWin, kAXCloseButtonAttribute as CFString, &closeButtonRef)
            guard status == .success, let ref = closeButtonRef, CFGetTypeID(ref) == AXUIElementGetTypeID() else {
                return false
            }
            let closeButton = unsafeBitCast(ref, to: AXUIElement.self)
            return AXUIElementPerformAction(closeButton, kAXPressAction as CFString) == .success
        }
    }

    @discardableResult
    public func minimizeWindow(_ window: ManagedWindow) -> Bool {
        guard AXIsProcessTrusted(), let axWin = resolveAXWindow(for: window) else { return false }
        let currentlyMin = isWindowMinimized(axWin)
        let target: CFBoolean = currentlyMin ? kCFBooleanFalse : kCFBooleanTrue
        return AXUIElementSetAttributeValue(axWin, kAXMinimizedAttribute as CFString, target) == .success
    }

    public func hideApp(pid: pid_t) {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return }
        if app.isHidden {
            app.unhide()
            app.activate()
        } else {
            app.hide()
        }
    }

    @discardableResult
    public func snapWindow(_ window: ManagedWindow, action: WindowSnapAction) -> Bool {
        guard AXIsProcessTrusted(), let axWin = resolveAXWindow(for: window) else { return false }
        guard let primaryScreen = NSScreen.screens.first else { return false }
        let primaryHeight = primaryScreen.frame.height

        if isWindowMinimized(axWin) {
            AXUIElementSetAttributeValue(axWin, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
        }

        // Choose the screen currently containing the window center (or mouse screen fallback).
        let winCenterAX = CGPoint(x: window.frameAX.midX, y: window.frameAX.midY)
        let winCenterCocoa = ScreenGeometry.axPointToCocoaPoint(winCenterAX, primaryScreenHeight: primaryHeight)
        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(winCenterCocoa) })
            ?? NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
            ?? primaryScreen

        let targetAX = ScreenGeometry.snapTargetAXRect(
            action: action,
            visibleFrameCocoa: targetScreen.visibleFrame,
            primaryScreenHeight: primaryHeight
        )

        var pos = targetAX.origin
        var size = targetAX.size
        if let posVal = AXValueCreate(.cgPoint, &pos),
           let sizeVal = AXValueCreate(.cgSize, &size) {
            // Set position -> size -> position to handle apps with aspect/min-size constraints.
            AXUIElementSetAttributeValue(axWin, kAXPositionAttribute as CFString, posVal)
            AXUIElementSetAttributeValue(axWin, kAXSizeAttribute as CFString, sizeVal)
            AXUIElementSetAttributeValue(axWin, kAXPositionAttribute as CFString, posVal)
        }

        focusWindow(window)
        return true
    }

    /// Executes a custom sub-task: focuses matched live window if available, else launches app/file/URL.
    public func executeSubTask(_ subTask: SubTaskItem, matchedWindow: ManagedWindow?) {
        if let live = matchedWindow {
            focusWindow(live)
            return
        }

        switch subTask.kind {
        case .windowMatch, .appLaunch:
            if let bundleID = subTask.bundleIdentifier,
               let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
                focusApp(pid: running.processIdentifier)
                return
            }
            if let bundleID = subTask.bundleIdentifier,
               let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                NSWorkspace.shared.openApplication(at: appURL, configuration: config)
            }
        case .fileOrFolder:
            if let path = subTask.targetPathOrURL, !path.isEmpty {
                let expanded = (path as NSString).expandingTildeInPath
                NSWorkspace.shared.open(URL(fileURLWithPath: expanded))
            }
        case .webURL:
            if let raw = subTask.targetPathOrURL,
               let url = URL(string: raw.contains("://") ? raw : "https://\(raw)") {
                NSWorkspace.shared.open(url)
            }
        }
    }

    /// Focuses all matched live windows in a workspace (or launches its first item if none open).
    public func focusWorkspace(_ workspace: TaskWorkspace, runningApps: [RunningAppGroup]) {
        var focusedAny = false
        for sub in workspace.subTasks.reversed() {
            if let match = TaskWorkspaceStore.matchLiveWindow(for: sub, in: runningApps) {
                focusWindow(match)
                focusedAny = true
            }
        }
        if !focusedAny, let first = workspace.subTasks.first {
            executeSubTask(first, matchedWindow: nil)
        }
    }

    // MARK: - Private AX & CG Helpers

    private struct CGWindowEntry {
        let windowID: CGWindowID
        let title: String
        let bounds: CGRect
        let isOnScreen: Bool
    }

    private func fetchCGWindowMap() -> [pid_t: [CGWindowEntry]] {
        let options: CGWindowListOption = [.optionAll, .excludeDesktopElements]
        guard let rawList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return [:]
        }

        var map: [pid_t: [CGWindowEntry]] = [:]
        for entry in rawList {
            guard let pid = entry[kCGWindowOwnerPID as String] as? pid_t else { continue }
            let layer = entry[kCGWindowLayer as String] as? Int ?? 0
            guard layer == 0 else { continue }

            let winID = entry[kCGWindowNumber as String] as? CGWindowID ?? 0
            let alpha = entry[kCGWindowAlpha as String] as? Double ?? 1.0
            guard alpha > 0.01 else { continue }

            var bounds = CGRect.zero
            if let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary {
                CGRectMakeWithDictionaryRepresentation(boundsDict, &bounds)
            }
            guard bounds.width >= 60 && bounds.height >= 40 else { continue }

            let title = entry[kCGWindowName as String] as? String ?? ""
            let isOnScreen = (entry[kCGWindowIsOnscreen as String] as? Bool) ?? false

            map[pid, default: []].append(
                CGWindowEntry(windowID: winID, title: title, bounds: bounds, isOnScreen: isOnScreen)
            )
        }
        return map
    }

    // MARK: - Tabbed Document Helpers (WPS Office + Native Tabbed Apps)

    /// Parses WPS-style numbered Window-menu entries such as `"1 报告.docx"` -> `(1, "报告.docx")`.
    public static func parseNumberedWindowMenuItem(_ rawTitle: String) -> (ordinal: Int, cleanTitle: String)? {
        let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var digitsEnd = trimmed.startIndex
        while digitsEnd < trimmed.endIndex, trimmed[digitsEnd].isASCII, trimmed[digitsEnd].isNumber {
            digitsEnd = trimmed.index(after: digitsEnd)
        }
        guard digitsEnd > trimmed.startIndex, digitsEnd < trimmed.endIndex else { return nil }
        let restStart = digitsEnd
        guard trimmed[restStart].isWhitespace else { return nil }
        guard let ordinal = Int(trimmed[..<digitsEnd]), ordinal >= 1, ordinal <= 99 else { return nil }
        let clean = trimmed[restStart...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        return (ordinal, clean)
    }

    private func isWPSBundle(_ bundleID: String) -> Bool {
        let lower = bundleID.lowercased()
        return lower.contains("wpsoffice") || lower.contains("kingsoft.wps")
    }

    private func isBrowserBundle(_ bundleID: String, protectedBrowsers: Set<String>) -> Bool {
        if protectedBrowsers.contains(bundleID) || AppSettings.defaultBrowserBundleIDs.contains(bundleID) {
            return true
        }
        let lower = bundleID.lowercased()
        return lower.contains("safari")
            || lower.contains("chrome")
            || lower.contains("firefox")
            || lower.contains("edgemac")
            || lower.contains("brave")
            || lower.contains("opera")
            || lower.contains("vivaldi")
            || lower.contains("thebrowser")
            || lower.contains("zen-browser")
    }

    private func enumerateAXWindows(
        pid: pid_t,
        appName: String,
        bundleID: String,
        cgWindows: [CGWindowEntry],
        includeMinimized: Bool,
        protectedBrowserBundleIDs: Set<String>
    ) -> [ManagedWindow] {
        let axApp = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(axApp, 0.15)

        var windowsRef: CFTypeRef?
        let axWindows: [AXUIElement]
        if AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef) == .success,
           let list = windowsRef as? [AXUIElement] {
            axWindows = list
        } else {
            axWindows = []
        }

        var usedCGIDs = Set<CGWindowID>()
        var results: [ManagedWindow] = []
        let skipNativeTabs = isWPSBundle(bundleID) || isBrowserBundle(bundleID, protectedBrowsers: protectedBrowserBundleIDs)

        for (idx, axWin) in axWindows.enumerated() {
            let role = copyStringAttribute(axWin, kAXRoleAttribute as CFString) ?? ""
            if !role.isEmpty && role != (kAXWindowRole as String) { continue }

            let subrole = copyStringAttribute(axWin, kAXSubroleAttribute as CFString) ?? ""
            if subrole == "AXSystemDialog" || subrole == "AXUnknown" || subrole == "AXFloatingWindow" {
                continue
            }

            let minimized = isWindowMinimized(axWin)
            if minimized && !includeMinimized { continue }

            let frame = copyAXFrame(axWin)
            if !minimized && (frame.width < 60 || frame.height < 40) { continue }

            let axTitle = copyStringAttribute(axWin, kAXTitleAttribute as CFString) ?? ""
            let isMain = copyBoolAttribute(axWin, kAXMainAttribute as CFString)

            // Match to public CGWindowEntry by closest frame & title
            let matchedCG = matchCGEntry(axTitle: axTitle, axFrame: frame, candidates: cgWindows, excluding: usedCGIDs)
            if let id = matchedCG?.windowID {
                usedCGIDs.insert(id)
            }

            let finalTitle = !axTitle.isEmpty ? axTitle : (matchedCG?.title ?? "")
            let winIDString = matchedCG.map { "win-\(pid)-\($0.windowID)" } ?? "ax-\(pid)-\(idx)-\(finalTitle.hashValue)"

            let baseWindow = ManagedWindow(
                id: winIDString,
                pid: pid,
                appName: appName,
                bundleIdentifier: bundleID,
                title: finalTitle,
                windowNumber: matchedCG?.windowID,
                axIndex: idx,
                frameAX: frame,
                isMinimized: minimized,
                isMain: isMain,
                isOnScreen: matchedCG?.isOnScreen ?? !minimized
            )

            // Expand native macOS document tabs (e.g. CorelDRAW, tabbed Finder/Preview/Pages) into selectable outer entries.
            if !skipNativeTabs,
               let tabWindows = enumerateNativeAXTabs(for: axWin, parent: baseWindow) {
                results.append(contentsOf: tabWindows)
            } else {
                results.append(baseWindow)
            }
        }

        // Expand WPS Office's Qt multi-tab open documents from its Window ("窗口") menu.
        if isWPSBundle(bundleID),
           let merged = enumerateWPSMenuTabs(
                axApp: axApp,
                pid: pid,
                appName: appName,
                bundleID: bundleID,
                existingWindows: results
           ) {
            return merged
        }

        return results
    }

    private func enumerateWPSMenuTabs(
        axApp: AXUIElement,
        pid: pid_t,
        appName: String,
        bundleID: String,
        existingWindows: [ManagedWindow]
    ) -> [ManagedWindow]? {
        guard let menuItems = copySubmenuItems(axApp: axApp, topMenuTitles: ["窗口", "Window"]),
              !menuItems.isEmpty else {
            return nil
        }

        struct ParsedWPSTab {
            let menuIndex: Int
            let rawTitle: String
            let cleanTitle: String
            let isChecked: Bool
        }

        var parsed: [ParsedWPSTab] = []
        for (idx, item) in menuItems.enumerated() {
            guard copyBoolAttribute(item, kAXEnabledAttribute as CFString) else { continue }
            guard let rawTitle = copyStringAttribute(item, kAXTitleAttribute as CFString),
                  let (_, cleanTitle) = Self.parseNumberedWindowMenuItem(rawTitle) else {
                continue
            }
            let mark = copyStringAttribute(item, kAXMenuItemMarkCharAttribute as CFString) ?? ""
            let isChecked = !mark.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            parsed.append(ParsedWPSTab(menuIndex: idx, rawTitle: rawTitle, cleanTitle: cleanTitle, isChecked: isChecked))
        }

        guard !parsed.isEmpty else { return nil }

        // Locate the parent host AXWindow corresponding to the checked tab (or main/first WPS window).
        let checkedTitle = parsed.first(where: \.isChecked)?.cleanTitle
        let parentWindow: ManagedWindow? = {
            if let ct = checkedTitle,
               let exact = existingWindows.first(where: { $0.title == ct || $0.title.localizedCaseInsensitiveContains(ct) || ct.localizedCaseInsensitiveContains($0.title) }) {
                return exact
            }
            return existingWindows.first(where: \.isMain) ?? existingWindows.first
        }()

        let tabWindows: [ManagedWindow] = parsed.map { entry in
            ManagedWindow(
                id: "wps-tab-\(pid)-\(entry.menuIndex)-\(entry.cleanTitle.hashValue)",
                pid: pid,
                appName: appName,
                bundleIdentifier: bundleID,
                title: entry.cleanTitle,
                windowNumber: entry.isChecked ? parentWindow?.windowNumber : nil,
                axIndex: parentWindow?.axIndex ?? 0,
                frameAX: parentWindow?.frameAX ?? .zero,
                isMinimized: parentWindow?.isMinimized ?? false,
                isMain: (parentWindow?.isMain ?? true) && entry.isChecked,
                isOnScreen: parentWindow?.isOnScreen ?? false,
                isCachedFromOtherSpace: parentWindow == nil,
                tabActivation: .windowMenuItem(rawTitle: entry.rawTitle, menuIndex: entry.menuIndex)
            )
        }

        // Preserve any separate WPS workspace windows whose title is not already represented by these tabs.
        let tabTitleSet = Set(parsed.map { $0.cleanTitle.lowercased() })
        let otherWorkspaceWindows = existingWindows.filter { win in
            if let p = parentWindow, win.id == p.id { return false }
            return !tabTitleSet.contains(win.title.lowercased())
        }

        return tabWindows + otherWorkspaceWindows
    }

    private func enumerateNativeAXTabs(
        for axWin: AXUIElement,
        parent: ManagedWindow
    ) -> [ManagedWindow]? {
        guard let tabGroup = findWindowTabGroup(in: axWin, maxDepth: 2),
              let tabButtons = extractAXTabButtons(from: tabGroup),
              tabButtons.count >= 2 else {
            return nil
        }

        let groupTitle = (copyStringAttribute(tabGroup, kAXTitleAttribute as CFString) ?? "").lowercased()
        let groupDesc = (copyStringAttribute(tabGroup, kAXDescriptionAttribute as CFString) ?? "").lowercased()
        let isExplicitTabBar = groupTitle.contains("tab") || groupDesc.contains("tab")

        let entries: [(index: Int, title: String, isSelected: Bool)] = tabButtons.enumerated().compactMap { idx, btn in
            let title = (copyStringAttribute(btn, kAXTitleAttribute as CFString)
                ?? copyStringAttribute(btn, kAXDescriptionAttribute as CFString)
                ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { return nil }
            let isSelected = copyBoolAttribute(btn, kAXValueAttribute as CFString)
            return (idx, title, isSelected)
        }

        guard entries.count >= 2 else { return nil }

        // Guard against non-document AXTabGroups (e.g. tool ribbons / sidebars):
        // require either an explicit tab-bar label or a tab title matching the host window title.
        let parentTitleLower = parent.title.lowercased()
        let matchesWindowTitle = !parentTitleLower.isEmpty && entries.contains { entry in
            let tl = entry.title.lowercased()
            return tl == parentTitleLower || parentTitleLower.contains(tl) || tl.contains(parentTitleLower)
        }
        guard isExplicitTabBar || matchesWindowTitle else { return nil }

        return entries.map { entry in
            ManagedWindow(
                id: "axtab-\(parent.pid)-\(parent.axIndex)-\(entry.index)-\(entry.title.hashValue)",
                pid: parent.pid,
                appName: parent.appName,
                bundleIdentifier: parent.bundleIdentifier,
                title: entry.title,
                windowNumber: entry.isSelected ? parent.windowNumber : nil,
                axIndex: parent.axIndex,
                frameAX: parent.frameAX,
                isMinimized: parent.isMinimized,
                isMain: parent.isMain && entry.isSelected,
                isOnScreen: parent.isOnScreen,
                isCachedFromOtherSpace: parent.isCachedFromOtherSpace,
                tabActivation: .axTabButton(tabTitle: entry.title, tabIndex: entry.index)
            )
        }
    }

    private func findWindowTabGroup(in element: AXUIElement, maxDepth: Int, depth: Int = 0) -> AXUIElement? {
        if depth > maxDepth { return nil }
        if depth > 0 {
            let role = copyStringAttribute(element, kAXRoleAttribute as CFString) ?? ""
            if role == (kAXTabGroupRole as String) {
                if let buttons = extractAXTabButtons(from: element), buttons.count >= 2 {
                    return element
                }
                return nil
            }
            // Only descend into lightweight container roles to avoid crawling heavy toolbars / web views.
            if role != (kAXGroupRole as String) && role != (kAXSplitGroupRole as String) {
                return nil
            }
        }
        guard depth < maxDepth,
              let children = copyElementArrayAttribute(element, kAXChildrenAttribute as CFString) else {
            return nil
        }
        for child in children {
            if let found = findWindowTabGroup(in: child, maxDepth: maxDepth, depth: depth + 1) {
                return found
            }
        }
        return nil
    }

    private func extractAXTabButtons(from tabGroup: AXUIElement) -> [AXUIElement]? {
        guard let children = copyElementArrayAttribute(tabGroup, kAXChildrenAttribute as CFString) else {
            return nil
        }
        let buttons = children.filter { el in
            let role = copyStringAttribute(el, kAXRoleAttribute as CFString) ?? ""
            let subrole = copyStringAttribute(el, kAXSubroleAttribute as CFString) ?? ""
            return role == (kAXRadioButtonRole as String) && subrole == "AXTabButton"
        }
        return buttons.isEmpty ? nil : buttons
    }

    private func resolveAXTabButton(in axWin: AXUIElement, title: String, index: Int) -> AXUIElement? {
        guard let tabGroup = findWindowTabGroup(in: axWin, maxDepth: 2),
              let buttons = extractAXTabButtons(from: tabGroup) else {
            return nil
        }
        if let exact = buttons.first(where: {
            let t = copyStringAttribute($0, kAXTitleAttribute as CFString)
                ?? copyStringAttribute($0, kAXDescriptionAttribute as CFString)
                ?? ""
            return t.trimmingCharacters(in: .whitespacesAndNewlines) == title
        }) {
            return exact
        }
        return buttons.indices.contains(index) ? buttons[index] : nil
    }

    @discardableResult
    private func activateAXTabButton(in axWin: AXUIElement, title: String, index: Int) -> Bool {
        guard let button = resolveAXTabButton(in: axWin, title: title, index: index) else { return false }
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }

    private func copySubmenuItems(axApp: AXUIElement, topMenuTitles: [String]) -> [AXUIElement]? {
        var menuBarRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
              let mbRef = menuBarRef,
              CFGetTypeID(mbRef) == AXUIElementGetTypeID() else {
            return nil
        }
        let menuBar = unsafeBitCast(mbRef, to: AXUIElement.self)
        guard let topItems = copyElementArrayAttribute(menuBar, kAXChildrenAttribute as CFString) else {
            return nil
        }

        let wanted = Set(topMenuTitles.map { $0.lowercased() })
        for topItem in topItems {
            let title = (copyStringAttribute(topItem, kAXTitleAttribute as CFString) ?? "").lowercased()
            if wanted.contains(title),
               let subMenus = copyElementArrayAttribute(topItem, kAXChildrenAttribute as CFString),
               let menu = subMenus.first,
               let items = copyElementArrayAttribute(menu, kAXChildrenAttribute as CFString) {
                return items
            }
        }
        return nil
    }

    @discardableResult
    private func activateWindowMenuItem(
        axApp: AXUIElement,
        rawTitle: String,
        cleanTitle: String,
        menuIndex: Int
    ) -> Bool {
        guard let items = copySubmenuItems(axApp: axApp, topMenuTitles: ["窗口", "Window"]) else {
            return false
        }

        // 1. Exact raw menu title match (e.g. "1 合同整改.docx")
        if let exact = items.first(where: { copyStringAttribute($0, kAXTitleAttribute as CFString) == rawTitle }) {
            return AXUIElementPerformAction(exact, kAXPressAction as CFString) == .success
        }

        // 2. Clean filename match (survives tab index renumbering if another tab was closed)
        if let byClean = items.first(where: { item in
            guard let t = copyStringAttribute(item, kAXTitleAttribute as CFString),
                  let parsed = Self.parseNumberedWindowMenuItem(t) else {
                return false
            }
            return parsed.cleanTitle == cleanTitle
        }) {
            return AXUIElementPerformAction(byClean, kAXPressAction as CFString) == .success
        }

        // 3. Fallback by menu index
        if items.indices.contains(menuIndex) {
            return AXUIElementPerformAction(items[menuIndex], kAXPressAction as CFString) == .success
        }
        return false
    }

    @discardableResult
    private func triggerMenuItem(
        axApp: AXUIElement,
        topMenuTitles: [String],
        itemTitles: [String]
    ) -> Bool {
        guard let items = copySubmenuItems(axApp: axApp, topMenuTitles: topMenuTitles) else { return false }
        let wanted = Set(itemTitles.map { $0.lowercased() })
        guard let match = items.first(where: {
            let t = (copyStringAttribute($0, kAXTitleAttribute as CFString) ?? "").lowercased()
            return wanted.contains(t) && copyBoolAttribute($0, kAXEnabledAttribute as CFString)
        }) else {
            return false
        }
        return AXUIElementPerformAction(match, kAXPressAction as CFString) == .success
    }

    private func copyElementArrayAttribute(_ element: AXUIElement, _ attribute: CFString) -> [AXUIElement]? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return value as? [AXUIElement]
    }

    private func resolveAXWindow(for target: ManagedWindow) -> AXUIElement? {
        let axApp = AXUIElementCreateApplication(target.pid)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let axWindows = windowsRef as? [AXUIElement],
              !axWindows.isEmpty else {
            return nil
        }

        // Score every live AXWindow by title + geometry + index match for rock-solid targeting.
        var bestElement: AXUIElement?
        var bestScore = -1.0

        for (idx, axWin) in axWindows.enumerated() {
            var score = 0.0
            let axTitle = copyStringAttribute(axWin, kAXTitleAttribute as CFString) ?? ""
            let frame = copyAXFrame(axWin)

            if !target.title.isEmpty && axTitle == target.title {
                score += 60.0
            } else if !target.title.isEmpty && axTitle.localizedCaseInsensitiveContains(target.title) {
                score += 25.0
            }

            if frame.width > 0 && target.frameAX.width > 0 {
                let delta = abs(frame.origin.x - target.frameAX.origin.x)
                    + abs(frame.origin.y - target.frameAX.origin.y)
                    + abs(frame.width - target.frameAX.width)
                    + abs(frame.height - target.frameAX.height)
                if delta < 8 {
                    score += 40.0
                } else if delta < 40 {
                    score += 18.0
                }
            }

            if idx == target.axIndex {
                score += 10.0
            }

            if score > bestScore {
                bestScore = score
                bestElement = axWin
            }
        }

        return bestElement ?? axWindows.first
    }

    private func matchCGEntry(
        axTitle: String,
        axFrame: CGRect,
        candidates: [CGWindowEntry],
        excluding used: Set<CGWindowID>
    ) -> CGWindowEntry? {
        var best: CGWindowEntry?
        var bestScore = 0.0
        for item in candidates where !used.contains(item.windowID) {
            var score = 0.0
            let delta = abs(item.bounds.origin.x - axFrame.origin.x)
                + abs(item.bounds.origin.y - axFrame.origin.y)
                + abs(item.bounds.width - axFrame.width)
                + abs(item.bounds.height - axFrame.height)
            if delta < 6 {
                score += 70.0
            } else if delta < 30 {
                score += 35.0
            } else if delta < 120 {
                score += 10.0
            }

            if !axTitle.isEmpty && item.title == axTitle {
                score += 50.0
            }

            if score > bestScore {
                bestScore = score
                best = item
            }
        }
        return best
    }

    private func copyStringAttribute(_ element: AXUIElement, _ attribute: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return value as? String
    }

    private func copyBoolAttribute(_ element: AXUIElement, _ attribute: CFString) -> Bool {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return false }
        return (value as? Bool) ?? ((value as? NSNumber)?.boolValue ?? false)
    }

    private func isWindowMinimized(_ element: AXUIElement) -> Bool {
        copyBoolAttribute(element, kAXMinimizedAttribute as CFString)
    }

    private func copyAXFrame(_ element: AXUIElement) -> CGRect {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        var origin = CGPoint.zero
        var size = CGSize.zero

        if AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
           let pRef = posRef, CFGetTypeID(pRef) == AXValueGetTypeID() {
            let axVal = unsafeBitCast(pRef, to: AXValue.self)
            AXValueGetValue(axVal, .cgPoint, &origin)
        }
        if AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
           let sRef = sizeRef, CFGetTypeID(sRef) == AXValueGetTypeID() {
            let axVal = unsafeBitCast(sRef, to: AXValue.self)
            AXValueGetValue(axVal, .cgSize, &size)
        }
        return CGRect(origin: origin, size: size)
    }
}
