import AppKit
import Foundation
import TheRingCore

if CommandLine.arguments.contains("--live-snapshot") {
    let engine = WindowEngine()
    var settings = AppSettings.default
    settings.maxInnerItems = 16
    let t0 = CFAbsoluteTimeGetCurrent()
    let apps = engine.snapshotRunningApps(settings: settings)
    let elapsedMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
    print(String(format: "Live snapshotRunningApps: %.1f ms, %d apps", elapsedMs, apps.count))
    for app in apps {
        print("  [\(app.name)] (\(app.bundleIdentifier)) count=\(app.windows.count)")
        for w in app.windows {
            print("    - \(w.displayTitle) | main=\(w.isMain) tab=\(w.isDocumentTab) activation=\(w.tabActivation)")
        }
    }
    exit(0)
}

struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

func assertTrue(_ cond: Bool, _ msg: String = "Assertion failed") throws {
    if !cond { throw TestFailure(description: msg) }
}

func assertEqual<T: Equatable>(_ a: T, _ b: T, _ msg: String = "") throws {
    if a != b { throw TestFailure(description: "\(msg) expected \(b), got \(a)") }
}

func assertApprox(_ a: CGFloat, _ b: CGFloat, tol: CGFloat = 0.01, _ msg: String = "") throws {
    if abs(a - b) > tol { throw TestFailure(description: "\(msg) expected \(b) ± \(tol), got \(a)") }
}

var passed = 0
var failed = 0

func runTest(_ name: String, _ body: () throws -> Void) {
    do {
        try body()
        print("  [PASS] \(name)")
        passed += 1
    } catch {
        print("  [FAIL] \(name): \(error)")
        failed += 1
    }
}

print("Running TheRingCore verification suite...")

runTest("Inner ring placements start at 12 o'clock and distribute symmetrically") {
    let center = CGPoint(x: 500, y: 400)
    let nodes = RadialLayoutEngine.innerPlacements(count: 4, center: center, radius: 100)
    try assertEqual(nodes.count, 4)
    try assertApprox(nodes[0].position.x, 500)
    try assertApprox(nodes[0].position.y, 300)
    try assertApprox(nodes[1].position.x, 600)
    try assertApprox(nodes[1].position.y, 400)
    try assertApprox(nodes[2].position.x, 500)
    try assertApprox(nodes[2].position.y, 500)
    try assertApprox(nodes[3].position.x, 400)
    try assertApprox(nodes[3].position.y, 400)
}

runTest("Center clamping keeps ring and outer cards inside screen edges") {
    let metrics = RadialMetrics(innerItemCount: 6, thumbnailsEnabled: false)
    let canvas = CGSize(width: 1440, height: 900)
    let topLeft = RadialLayoutEngine.clampedCenter(desired: CGPoint(x: 10, y: 10), canvasSize: canvas, metrics: metrics)
    try assertTrue(topLeft.x >= 200 && topLeft.y >= 200, "top-left not clamped: \(topLeft)")
    let bottomRight = RadialLayoutEngine.clampedCenter(desired: CGPoint(x: 1435, y: 895), canvasSize: canvas, metrics: metrics)
    try assertTrue(bottomRight.x <= canvas.width - 200 && bottomRight.y <= canvas.height - 200, "bottom-right not clamped: \(bottomRight)")
}

runTest("Outer fan placements never clip canvas for 1, 3, 6, 12 sub-windows") {
    let metrics = RadialMetrics(innerItemCount: 6, thumbnailsEnabled: true)
    let canvas = CGSize(width: 1280, height: 800)
    let center = RadialLayoutEngine.clampedCenter(desired: CGPoint(x: 640, y: 400), canvasSize: canvas, metrics: metrics)
    for count in [1, 3, 6, 12] {
        let cards = RadialLayoutEngine.outerPlacements(
            count: count,
            aroundAngle: -.pi / 2,
            center: center,
            metrics: metrics,
            canvasSize: canvas
        )
        try assertEqual(cards.count, count)
        for card in cards {
            try assertTrue(card.position.x - metrics.cardSize.width * 0.5 >= 0, "left clip")
            try assertTrue(card.position.x + metrics.cardSize.width * 0.5 <= canvas.width, "right clip")
            try assertTrue(card.position.y - metrics.cardSize.height * 0.5 >= 0, "top clip")
            try assertTrue(card.position.y + metrics.cardSize.height * 0.5 <= canvas.height, "bottom clip")
        }
    }
}

runTest("Radial-lock hysteresis keeps inner sector locked when sweeping peripheral outer cards") {
    let metrics = RadialMetrics(innerItemCount: 8, thumbnailsEnabled: false)
    let canvas = CGSize(width: 1440, height: 900)
    let center = CGPoint(x: 720, y: 450)
    let innerNodes = RadialLayoutEngine.innerPlacements(count: 8, center: center, radius: metrics.innerRadius)
    let outerForZero = RadialLayoutEngine.outerPlacements(
        count: 5,
        aroundAngle: innerNodes[0].angle,
        center: center,
        metrics: metrics,
        canvasSize: canvas
    )
    let peripheral = outerForZero.last!
    let resolved = RadialLayoutEngine.resolveSelection(
        pointer: peripheral.position,
        center: center,
        innerCount: 8,
        previousInnerIndex: 0,
        outerCountForInner: { $0 == 0 ? 5 : 1 },
        metrics: metrics,
        canvasSize: canvas
    )
    try assertEqual(resolved.hoveredInnerIndex, 0, "Inner sector slipped during outer sweep")
    try assertEqual(resolved.hoveredOuterIndex, peripheral.index, "Wrong outer card hit")
    try assertTrue(!resolved.isInCenterHub)
}

runTest("Cocoa <-> AX coordinate conversion across primary and upper secondary display") {
    let primaryHeight: CGFloat = 900
    let primaryVisible = CGRect(x: 0, y: 60, width: 1440, height: 810)
    let axPrimary = ScreenGeometry.cocoaRectToAXRect(primaryVisible, primaryScreenHeight: primaryHeight)
    try assertApprox(axPrimary.origin.x, 0)
    try assertApprox(axPrimary.origin.y, 30)
    try assertApprox(axPrimary.width, 1440)
    try assertApprox(axPrimary.height, 810)

    let upperVisible = CGRect(x: 0, y: 900, width: 1920, height: 1050)
    let axUpper = ScreenGeometry.cocoaRectToAXRect(upperVisible, primaryScreenHeight: primaryHeight)
    try assertApprox(axUpper.origin.y, -1050)
    try assertApprox(axUpper.height, 1050)
}

runTest("Window snap rects produce non-overlapping halves and contained center rect") {
    let visible = CGRect(x: 0, y: 50, width: 1440, height: 820)
    let left = ScreenGeometry.snapTargetAXRect(action: .leftHalf, visibleFrameCocoa: visible, primaryScreenHeight: 900)
    let right = ScreenGeometry.snapTargetAXRect(action: .rightHalf, visibleFrameCocoa: visible, primaryScreenHeight: 900)
    let maxRect = ScreenGeometry.snapTargetAXRect(action: .maximize, visibleFrameCocoa: visible, primaryScreenHeight: 900)
    let centerRect = ScreenGeometry.snapTargetAXRect(action: .center, visibleFrameCocoa: visible, primaryScreenHeight: 900)

    try assertTrue(left.maxX < right.minX, "Left/Right halves overlap")
    try assertApprox(left.height, right.height)
    try assertTrue(maxRect.width > left.width * 1.9)
    try assertTrue(maxRect.contains(centerRect))
}

runTest("TaskWorkspaceStore JSON persistence and pin deduplication") {
    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("TheRingVerify-\(UUID().uuidString)")
    let fileURL = tmpDir.appendingPathComponent("tasks.json")
    defer { try? FileManager.default.removeItem(at: tmpDir) }

    let store = TaskWorkspaceStore(fileURL: fileURL)
    store.workspaces = []
    store.addWorkspace(name: "科研写作", symbolName: "doc.text.fill", accentHex: "#4F8BFF")
    try assertEqual(store.workspaces.count, 1)

    let win = ManagedWindow(
        id: "w-1", pid: 42, appName: "Word", bundleIdentifier: "com.microsoft.Word",
        title: "Manuscript_v3.docx", windowNumber: 101, axIndex: 0,
        frameAX: CGRect(x: 100, y: 100, width: 900, height: 700),
        isMinimized: false, isMain: true, isOnScreen: true
    )
    let wsID = store.workspaces[0].id
    store.pinLiveWindow(win, toWorkspaceID: wsID)
    store.pinLiveWindow(win, toWorkspaceID: wsID)
    try assertEqual(store.workspaces[0].subTasks.count, 1, "Duplicate pin not ignored")

    let reloaded = TaskWorkspaceStore(fileURL: fileURL)
    try assertEqual(reloaded.workspaces.count, 1)
    try assertEqual(reloaded.workspaces[0].name, "科研写作")
    try assertEqual(reloaded.workspaces[0].subTasks.first?.windowTitleContains, "Manuscript_v3.docx")
}

runTest("Sub-task live window matcher prioritizes title substring over main window fallback") {
    let w1 = ManagedWindow(
        id: "w-1", pid: 10, appName: "Chrome", bundleIdentifier: "com.google.Chrome",
        title: "GitHub - Pull Requests", windowNumber: 1, axIndex: 0,
        frameAX: .zero, isMinimized: false, isMain: true, isOnScreen: true
    )
    let w2 = ManagedWindow(
        id: "w-2", pid: 10, appName: "Chrome", bundleIdentifier: "com.google.Chrome",
        title: "Draft - Overleaf", windowNumber: 2, axIndex: 1,
        frameAX: .zero, isMinimized: false, isMain: false, isOnScreen: true
    )
    let group = RunningAppGroup(
        id: "10", pid: 10, name: "Chrome", bundleIdentifier: "com.google.Chrome",
        icon: NSImage(), isActive: true, isHidden: false, windows: [w1, w2]
    )

    let specific = SubTaskItem(title: "论文", kind: .windowMatch, bundleIdentifier: "com.google.Chrome", windowTitleContains: "Overleaf")
    try assertEqual(TaskWorkspaceStore.matchLiveWindow(for: specific, in: [group])?.id, "w-2")

    let generic = SubTaskItem(title: "Chrome", kind: .appLaunch, bundleIdentifier: "com.google.Chrome")
    try assertEqual(TaskWorkspaceStore.matchLiveWindow(for: generic, in: [group])?.id, "w-1")
}

runTest("AppSettings Codable serialization round-trip and backward compatibility") {
    var s = AppSettings.default
    s.holdThresholdMs = 280
    s.backupShortcut = .optionSpace
    s.defaultMode = .taskWorkspaces
    s.ringSize = .extraLarge
    let data = try JSONEncoder().encode(s)
    let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
    try assertEqual(decoded, s)

    // Older v1 JSON without ringSize should decode cleanly with .large default
    let legacyJSON = #"{"middleClickEnabled":true,"f3TriggerEnabled":true,"holdThresholdMs":200}"#.data(using: .utf8)!
    let legacy = try JSONDecoder().decode(AppSettings.self, from: legacyJSON)
    try assertEqual(legacy.ringSize, .large)
    try assertEqual(legacy.holdThresholdMs, 200)
}

runTest("Enlarged RadialMetrics scales cleanly across compact, large, and extraLarge") {
    let mCompact = RadialMetrics(innerItemCount: 6, thumbnailsEnabled: false, sizeScale: RingSizePreset.compact.scale)
    let mLarge = RadialMetrics(innerItemCount: 6, thumbnailsEnabled: false, sizeScale: RingSizePreset.large.scale)
    let mXL = RadialMetrics(innerItemCount: 6, thumbnailsEnabled: false, sizeScale: RingSizePreset.extraLarge.scale)
    try assertTrue(mCompact.innerRadius < mLarge.innerRadius && mLarge.innerRadius < mXL.innerRadius)
    try assertTrue(mLarge.cardSize.width >= 240 && mLarge.deadZoneRadius >= 58)
}

runTest("WPS numbered Window-menu parser extracts clean document titles and ignores commands") {
    let r1 = WindowEngine.parseNumberedWindowMenuItem("1 项目方案修订与评审意见.docx")
    try assertEqual(r1?.ordinal, 1)
    try assertEqual(r1?.cleanTitle, "项目方案修订与评审意见.docx")

    let r2 = WindowEngine.parseNumberedWindowMenuItem("12 Q4 Summary 2026.xlsx")
    try assertEqual(r2?.ordinal, 12)
    try assertEqual(r2?.cleanTitle, "Q4 Summary 2026.xlsx")

    try assertTrue(WindowEngine.parseNumberedWindowMenuItem("新建窗口") == nil)
    try assertTrue(WindowEngine.parseNumberedWindowMenuItem("关闭窗口") == nil)
    try assertTrue(WindowEngine.parseNumberedWindowMenuItem("") == nil)
    try assertTrue(WindowEngine.parseNumberedWindowMenuItem("100 too-large.docx") == nil)
}

runTest("Direct outer card hit-test succeeds even when clamped near screen edge") {
    let metrics = RadialMetrics(innerItemCount: 6, thumbnailsEnabled: false)
    let canvas = CGSize(width: 900, height: 600)
    let center = CGPoint(x: 450, y: 120) // Close to top edge so top outer cards clamp downward
    let innerNodes = RadialLayoutEngine.innerPlacements(count: 6, center: center, radius: metrics.innerRadius)
    let outerCards = RadialLayoutEngine.outerPlacements(
        count: 3,
        aroundAngle: innerNodes[0].angle,
        center: center,
        metrics: metrics,
        canvasSize: canvas
    )
    let targetCard = outerCards[1]
    let resolved = RadialLayoutEngine.resolveSelection(
        pointer: targetCard.position,
        center: center,
        innerCount: 6,
        previousInnerIndex: 0,
        outerCountForInner: { $0 == 0 ? 3 : 1 },
        metrics: metrics,
        canvasSize: canvas
    )
    try assertEqual(resolved.hoveredInnerIndex, 0, "Expected locked inner sector for edge-clamped card")
    try assertEqual(resolved.hoveredOuterIndex, targetCard.index, "Expected direct hit on edge-clamped outer card")
    try assertTrue(!resolved.isInCenterHub)
}

runTest("ManagedWindow document tab flag distinguishes tabs from regular windows") {
    let regular = ManagedWindow(
        id: "r1", pid: 1, appName: "Word", bundleIdentifier: "com.microsoft.Word",
        title: "Doc.docx", windowNumber: 10, axIndex: 0, frameAX: .zero,
        isMinimized: false, isMain: true, isOnScreen: true
    )
    try assertTrue(!regular.isDocumentTab)

    let wpsTab = ManagedWindow(
        id: "t1", pid: 2, appName: "WPS Office", bundleIdentifier: "com.kingsoft.wpsoffice.mac",
        title: "合同.docx", windowNumber: nil, axIndex: 0, frameAX: .zero,
        isMinimized: false, isMain: false, isOnScreen: true,
        tabActivation: .windowMenuItem(rawTitle: "1 合同.docx", menuIndex: 24)
    )
    try assertTrue(wpsTab.isDocumentTab)
}

print("Verification complete: \(passed) passed, \(failed) failed.")
exit(failed == 0 ? 0 : 1)
