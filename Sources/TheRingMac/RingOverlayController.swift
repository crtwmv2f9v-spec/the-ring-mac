import AppKit
import Combine
import Foundation
import SwiftUI
import TheRingCore

// MARK: - Non-Activating Overlay Panel

final class RingOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        hidesOnDeactivate = false
    }
}

// MARK: - Observable Ring State & Controller

@MainActor
final class RingOverlayController: ObservableObject {
    @Published private(set) var isVisible: Bool = false
    @Published private(set) var isStickyMode: Bool = false
    @Published private(set) var displayMode: RingDisplayMode = .appsAndWindows
    @Published private(set) var innerItems: [RingInnerItem] = []
    @Published private(set) var selection: RadialSelection = .empty
    @Published private(set) var canvasSize: CGSize = CGSize(width: 1440, height: 900)
    @Published private(set) var ringCenter: CGPoint = CGPoint(x: 720, y: 450)
    @Published private(set) var pointerLocal: CGPoint = CGPoint(x: 720, y: 450)
    @Published private(set) var statusBanner: String?
    @Published private(set) var accessibilityGranted: Bool = false
    @Published var hoveredActionID: String?

    let settingsStore: SettingsStore
    let workspaceStore: TaskWorkspaceStore
    let windowEngine: WindowEngine
    let thumbnailService: ThumbnailService
    var onOpenSettings: (() -> Void)?
    var onDismiss: (() -> Void)?

    private var panel: RingOverlayPanel?
    private var activeScreenFrame: CGRect = .zero
    private var runningAppsCache: [RunningAppGroup] = []
    private var bannerClearWork: DispatchWorkItem?
    private var localKeyMonitor: Any?

    init(
        settingsStore: SettingsStore,
        workspaceStore: TaskWorkspaceStore,
        windowEngine: WindowEngine,
        thumbnailService: ThumbnailService
    ) {
        self.settingsStore = settingsStore
        self.workspaceStore = workspaceStore
        self.windowEngine = windowEngine
        self.thumbnailService = thumbnailService
        self.displayMode = settingsStore.settings.defaultMode
    }

    var currentMetrics: RadialMetrics {
        RadialMetrics(
            innerItemCount: innerItems.count,
            thumbnailsEnabled: settingsStore.settings.enableLiveThumbnails && PermissionService.currentStatus().screenRecordingGranted,
            sizeScale: settingsStore.settings.ringSize.scale
        )
    }

    var selectedInnerItem: RingInnerItem? {
        guard let idx = selection.hoveredInnerIndex, innerItems.indices.contains(idx) else { return nil }
        return innerItems[idx]
    }

    var selectedOuterItem: RingOuterItem? {
        guard let inner = selectedInnerItem,
              let oIdx = selection.hoveredOuterIndex,
              inner.outerItems.indices.contains(oIdx) else { return nil }
        return inner.outerItems[oIdx]
    }

    // MARK: - Lifecycle

    func show(atCocoaLocation cocoaLocation: CGPoint, initialSticky: Bool) {
        displayMode = settingsStore.settings.defaultMode
        accessibilityGranted = PermissionService.currentStatus().accessibilityGranted
        statusBanner = nil

        let targetScreen = NSScreen.screens.first(where: { $0.frame.contains(cocoaLocation) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let screen = targetScreen else { return }

        activeScreenFrame = screen.frame
        canvasSize = screen.frame.size
        rebuildItems()

        let metrics = currentMetrics
        let desiredLocal: CGPoint
        switch settingsStore.settings.anchorBehavior {
        case .followCursor:
            desiredLocal = ScreenGeometry.cocoaPointToSwiftUILocal(cocoaLocation, screenFrame: screen.frame)
        case .screenCenter:
            desiredLocal = CGPoint(x: screen.frame.width * 0.5, y: screen.frame.height * 0.5)
        }

        ringCenter = RadialLayoutEngine.clampedCenter(
            desired: desiredLocal,
            canvasSize: screen.frame.size,
            metrics: metrics
        )
        pointerLocal = ScreenGeometry.cocoaPointToSwiftUILocal(cocoaLocation, screenFrame: screen.frame)

        // Pre-highlight the first item softly so pressing Enter/F3 works smoothly even from center.
        selection = RadialSelection(
            hoveredInnerIndex: innerItems.isEmpty ? nil : 0,
            hoveredOuterIndex: nil,
            isInCenterHub: true,
            pointerAngle: -.pi / 2,
            pointerDistance: 0
        )

        isStickyMode = initialSticky
        ensurePanel(frame: screen.frame)
        panel?.setFrame(screen.frame, display: true)
        panel?.orderFrontRegardless()
        isVisible = true

        installLocalFallbackKeyMonitor()
        prefetchVisibleThumbnails()
    }

    func enterStickyMode() {
        isStickyMode = true
    }

    func dismiss() {
        guard isVisible else { return }
        isVisible = false
        isStickyMode = false
        panel?.orderOut(nil)
        removeLocalFallbackKeyMonitor()
        onDismiss?()
    }

    func toggleMode() {
        displayMode = (displayMode == .appsAndWindows) ? .taskWorkspaces : .appsAndWindows
        rebuildItems()
        let nextInner: Int? = innerItems.isEmpty ? nil : 0
        selection = RadialSelection(
            hoveredInnerIndex: nextInner,
            hoveredOuterIndex: nil,
            isInCenterHub: selection.isInCenterHub,
            pointerAngle: selection.pointerAngle,
            pointerDistance: selection.pointerDistance
        )
        prefetchVisibleThumbnails()
        flashBanner("已切换至：\(displayMode.title)")
    }

    // MARK: - Pointer & Keyboard Selection

    func updatePointer(cocoaLocation: CGPoint) {
        guard isVisible else { return }
        let local = ScreenGeometry.cocoaPointToSwiftUILocal(cocoaLocation, screenFrame: activeScreenFrame)
        updatePointerLocal(local)
    }

    func updatePointerLocal(_ local: CGPoint) {
        guard isVisible else { return }
        pointerLocal = local
        let prevInner = selection.hoveredInnerIndex
        let metrics = currentMetrics
        let resolved = RadialLayoutEngine.resolveSelection(
            pointer: local,
            center: ringCenter,
            innerCount: innerItems.count,
            previousInnerIndex: prevInner,
            outerCountForInner: { idx in
                guard innerItems.indices.contains(idx) else { return 0 }
                return innerItems[idx].outerItems.count
            },
            metrics: metrics,
            canvasSize: canvasSize
        )
        selection = resolved

        if resolved.hoveredInnerIndex != prevInner {
            prefetchVisibleThumbnails()
        }
    }

    func selectInner(index: Int) {
        guard innerItems.indices.contains(index) else { return }
        let placements = RadialLayoutEngine.innerPlacements(
            count: innerItems.count,
            center: ringCenter,
            radius: currentMetrics.innerRadius
        )
        let angle = placements[index].angle
        selection = RadialSelection(
            hoveredInnerIndex: index,
            hoveredOuterIndex: innerItems[index].outerItems.isEmpty ? nil : 0,
            isInCenterHub: false,
            pointerAngle: angle,
            pointerDistance: currentMetrics.innerRadius
        )
        prefetchVisibleThumbnails()
    }

    func selectAndCommitOuter(index: Int) {
        guard let inner = selectedInnerItem, inner.outerItems.indices.contains(index) else { return }
        commitOuterItem(inner.outerItems[index])
    }

    func cycleInner(delta: Int) {
        guard !innerItems.isEmpty else { return }
        let current = selection.hoveredInnerIndex ?? 0
        let next = (current + delta + innerItems.count) % innerItems.count
        selectInner(index: next)
    }

    func cycleOuter(delta: Int) {
        guard let innerIdx = selection.hoveredInnerIndex,
              innerItems.indices.contains(innerIdx) else {
            cycleInner(delta: delta)
            return
        }
        let outerCount = innerItems[innerIdx].outerItems.count
        guard outerCount > 0 else {
            cycleInner(delta: delta)
            return
        }
        let currentOuter = selection.hoveredOuterIndex ?? (delta > 0 ? -1 : 0)
        let nextOuter = (currentOuter + delta + outerCount) % outerCount
        selection = RadialSelection(
            hoveredInnerIndex: innerIdx,
            hoveredOuterIndex: nextOuter,
            isInCenterHub: false,
            pointerAngle: selection.pointerAngle,
            pointerDistance: currentMetrics.outerCardRadius
        )
    }

    // MARK: - Actions & Execution

    func commitCurrentSelectionAndDismiss() {
        if selection.isInCenterHub {
            dismiss()
            return
        }
        if let outer = selectedOuterItem {
            commitOuterItem(outer)
            return
        }
        if let inner = selectedInnerItem {
            commitInnerItem(inner)
            return
        }
        dismiss()
    }

    func commitInnerItem(_ item: RingInnerItem) {
        dismiss()
        switch item.target {
        case .runningApp(let app):
            if let frontWin = app.windows.first(where: \.isMain) ?? app.windows.first {
                windowEngine.focusWindow(frontWin)
            } else {
                windowEngine.focusApp(pid: app.pid)
            }
        case .taskWorkspace(let ws):
            windowEngine.focusWorkspace(ws, runningApps: runningAppsCache)
        }
    }

    func commitOuterItem(_ item: RingOuterItem) {
        dismiss()
        switch item.target {
        case .liveWindow(let win):
            windowEngine.focusWindow(win)
        case .taskSubItem(_, let subTask, let matched):
            windowEngine.executeSubTask(subTask, matchedWindow: matched)
        }
    }

    func performClose(on outer: RingOuterItem) {
        guard let win = extractLiveWindow(from: outer) else { return }
        if windowEngine.closeWindow(win) {
            flashBanner("已关闭：\(win.displayTitle)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
                self?.refreshInPlace()
            }
        } else {
            flashBanner("关闭失败（请检查辅助功能权限）")
        }
    }

    func performMinimize(on outer: RingOuterItem) {
        guard let win = extractLiveWindow(from: outer) else { return }
        if windowEngine.minimizeWindow(win) {
            flashBanner(win.isMinimized ? "已还原：\(win.displayTitle)" : "已最小化：\(win.displayTitle)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [weak self] in
                self?.refreshInPlace()
            }
        }
    }

    func performSnap(on outer: RingOuterItem, action: WindowSnapAction) {
        guard let win = extractLiveWindow(from: outer) else { return }
        dismiss()
        _ = windowEngine.snapWindow(win, action: action)
    }

    func performPinToWorkspace(on outer: RingOuterItem) {
        guard let win = extractLiveWindow(from: outer) else { return }
        workspaceStore.pinLiveWindow(win)
        let wsName = workspaceStore.workspaces.first?.name ?? "当前任务"
        flashBanner("已钉入任务「\(wsName)」")
    }

    func performHideApp(on inner: RingInnerItem) {
        guard case .runningApp(let app) = inner.target else { return }
        windowEngine.hideApp(pid: app.pid)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.refreshInPlace()
        }
    }

    func performCloseOnHovered() {
        if let outer = selectedOuterItem {
            performClose(on: outer)
        } else if let inner = selectedInnerItem, let first = inner.outerItems.first {
            performClose(on: first)
        }
    }

    func performMinimizeOnHovered() {
        if let outer = selectedOuterItem {
            performMinimize(on: outer)
        } else if let inner = selectedInnerItem, let first = inner.outerItems.first {
            performMinimize(on: first)
        }
    }

    func performSnapOnHovered(_ action: WindowSnapAction) {
        if let outer = selectedOuterItem {
            performSnap(on: outer, action: action)
        } else if let inner = selectedInnerItem, let first = inner.outerItems.first {
            performSnap(on: first, action: action)
        }
    }

    func openSettingsFromOverlay() {
        dismiss()
        onOpenSettings?()
    }

    // MARK: - Internal Snapshot Builder

    private func refreshInPlace() {
        guard isVisible else { return }
        let prevInnerID = selectedInnerItem?.id
        rebuildItems()
        if let prevID = prevInnerID, let newIdx = innerItems.firstIndex(where: { $0.id == prevID }) {
            let clampedOuter: Int?
            if let oldOuter = selection.hoveredOuterIndex, innerItems[newIdx].outerItems.indices.contains(oldOuter) {
                clampedOuter = oldOuter
            } else {
                clampedOuter = nil
            }
            selection = RadialSelection(
                hoveredInnerIndex: newIdx,
                hoveredOuterIndex: clampedOuter,
                isInCenterHub: selection.isInCenterHub,
                pointerAngle: selection.pointerAngle,
                pointerDistance: selection.pointerDistance
            )
        }
        prefetchVisibleThumbnails()
    }

    private func rebuildItems() {
        let runningApps = windowEngine.snapshotRunningApps(settings: settingsStore.settings)
        runningAppsCache = runningApps

        switch displayMode {
        case .appsAndWindows:
            innerItems = runningApps.map { app in
                let outer = app.windows.map { win in
                    let stateTag: String
                    if win.isDocumentTab {
                        if win.isCachedFromOtherSpace {
                            stateTag = "其他桌面 · 文档标签"
                        } else if win.isMinimized {
                            stateTag = "已最小化 · 文档"
                        } else if win.isMain {
                            stateTag = "当前文档"
                        } else {
                            stateTag = "已打开文档"
                        }
                    } else if win.isCachedFromOtherSpace {
                        stateTag = "其他桌面"
                    } else if win.isMinimized {
                        stateTag = "已最小化"
                    } else if win.isMain {
                        stateTag = "主窗口"
                    } else {
                        stateTag = app.name
                    }
                    return RingOuterItem(
                        id: win.id,
                        title: win.displayTitle,
                        subtitle: stateTag,
                        icon: app.icon,
                        isMinimized: win.isMinimized,
                        isLiveMatched: true,
                        windowNumber: win.windowNumber,
                        target: .liveWindow(win)
                    )
                }
                return RingInnerItem(
                    id: app.id,
                    title: app.name,
                    icon: app.icon,
                    accentHex: app.isActive ? "#5AC8FA" : "#6D8EFF",
                    isActive: app.isActive,
                    isHidden: app.isHidden,
                    badgeCount: app.windows.count,
                    outerItems: outer,
                    target: .runningApp(app)
                )
            }

        case .taskWorkspaces:
            let appIconsByBundle = Dictionary(
                runningApps.map { ($0.bundleIdentifier, $0.icon) },
                uniquingKeysWith: { first, _ in first }
            )
            innerItems = workspaceStore.workspaces.map { ws in
                var liveCount = 0
                let outer = ws.subTasks.map { sub -> RingOuterItem in
                    let matched = TaskWorkspaceStore.matchLiveWindow(for: sub, in: runningApps)
                    if matched != nil { liveCount += 1 }
                    let appIcon: NSImage? = sub.bundleIdentifier.flatMap { bid in
                        if let cached = appIconsByBundle[bid] { return cached }
                        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
                            return NSWorkspace.shared.icon(forFile: url.path)
                        }
                        return nil
                    }
                    let subtitle: String
                    if let m = matched {
                        subtitle = m.isMinimized ? "\(m.appName) · 已最小化" : "\(m.appName) · 运行中"
                    } else {
                        subtitle = "\(sub.kind.label) · 点击启动"
                    }
                    return RingOuterItem(
                        id: sub.id.uuidString,
                        title: sub.title,
                        subtitle: subtitle,
                        icon: appIcon,
                        symbolName: appIcon == nil ? symbolForSubTask(sub.kind) : nil,
                        isMinimized: matched?.isMinimized ?? false,
                        isLiveMatched: matched != nil,
                        windowNumber: matched?.windowNumber,
                        target: .taskSubItem(workspaceID: ws.id, subTask: sub, matchedWindow: matched)
                    )
                }
                return RingInnerItem(
                    id: ws.id.uuidString,
                    title: ws.name,
                    icon: nil,
                    symbolName: ws.symbolName,
                    accentHex: ws.accentHex,
                    isActive: liveCount > 0,
                    isHidden: false,
                    badgeCount: ws.subTasks.count,
                    outerItems: outer,
                    target: .taskWorkspace(ws)
                )
            }
        }
    }

    private func prefetchVisibleThumbnails() {
        guard settingsStore.settings.enableLiveThumbnails else { return }
        guard let inner = selectedInnerItem else { return }
        let ids = inner.outerItems.compactMap(\.windowNumber)
        thumbnailService.prefetch(windowIDs: ids, enabled: true)
    }

    private func extractLiveWindow(from outer: RingOuterItem) -> ManagedWindow? {
        switch outer.target {
        case .liveWindow(let win):
            return win
        case .taskSubItem(_, _, let matched):
            return matched
        }
    }

    private func symbolForSubTask(_ kind: SubTaskKind) -> String {
        switch kind {
        case .windowMatch: return "macwindow"
        case .appLaunch: return "app.badge"
        case .fileOrFolder: return "folder.fill"
        case .webURL: return "globe"
        }
    }

    private func flashBanner(_ text: String) {
        bannerClearWork?.cancel()
        statusBanner = text
        let work = DispatchWorkItem { [weak self] in
            self?.statusBanner = nil
        }
        bannerClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
    }

    private func ensurePanel(frame: NSRect) {
        if panel != nil { return }
        let newPanel = RingOverlayPanel(contentRect: frame)
        let rootView = RingOverlayView(
            controller: self,
            thumbnailService: thumbnailService
        )
        let hosting = NSHostingView(rootView: rootView)
        hosting.frame = NSRect(origin: .zero, size: frame.size)
        hosting.autoresizingMask = [.width, .height]
        newPanel.contentView = hosting
        self.panel = newPanel
    }

    /// Fallback Escape listener when opened from Menu Bar before Accessibility permission is granted.
    private func installLocalFallbackKeyMonitor() {
        removeLocalFallbackKeyMonitor()
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53 { // Esc
                self?.dismiss()
                return nil
            }
            if event.keyCode == 48 { // Tab
                self?.toggleMode()
                return nil
            }
            return event
        }
    }

    private func removeLocalFallbackKeyMonitor() {
        if let mon = localKeyMonitor {
            NSEvent.removeMonitor(mon)
            localKeyMonitor = nil
        }
    }
}
