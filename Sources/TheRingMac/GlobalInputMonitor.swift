import AppKit
import Carbon
import CoreGraphics
import Foundation
import TheRingCore

// MARK: - Global Middle-Click, F3, and Ring Keyboard/Mouse Monitor

@MainActor
final class GlobalInputMonitor: ObservableObject {
    @Published private(set) var isTapRunning: Bool = false
    @Published private(set) var lastTriggerLog: String = "等待触发（按住 F3 / 鼠标中键）"

    private let settingsStore: SettingsStore
    private let windowEngine: WindowEngine
    private weak var overlayController: RingOverlayController?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?

    private static let syntheticPassThroughTag: Int64 = 0x5452494E47 // "TRING"

    private enum ActiveTrigger {
        case middleMouse(downTime: TimeInterval, startCocoa: CGPoint, openedViaHoldTimer: Bool, generation: UInt64)
        case keyboardKey(
            keyCode: Int64,
            isF3Family: Bool,
            downTime: TimeInterval,
            startCocoa: CGPoint,
            generation: UInt64
        )
    }

    private struct PendingReleaseBeforeShow {
        let downTime: TimeInterval
        let startCocoa: CGPoint
        let releaseCocoa: CGPoint
        let generation: UInt64
        let isF3Family: Bool
    }

    private struct PendingBrowserMiddle {
        let downTime: TimeInterval
        let cgLocation: CGPoint
        let cocoaLocation: CGPoint
        let timerWorkItem: DispatchWorkItem
    }

    private var activeTrigger: ActiveTrigger?
    private var pendingBrowserMiddle: PendingBrowserMiddle?
    private var swallowNextMiddleUp = false
    private var swallowNextKeyUpCode: Int64?
    private var swallowNextKeyUpIsF3 = false

    private var triggerGeneration: UInt64 = 0
    private var pendingShowGeneration: UInt64?
    private var pendingReleaseBeforeShow: PendingReleaseBeforeShow?

    /// Edge-triggered hardware keyState watchdog: catches F3 release even if macOS / Fn-order /
    /// Mission Control drops or remaps the CGEvent `.keyUp` packet.
    private var keyReleaseWatchdog: Timer?
    private var observedHardwareKeyDown: Bool = false

    init(
        settingsStore: SettingsStore,
        windowEngine: WindowEngine,
        overlayController: RingOverlayController
    ) {
        self.settingsStore = settingsStore
        self.windowEngine = windowEngine
        self.overlayController = overlayController
    }

    deinit {
        keyReleaseWatchdog?.invalidate()
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
    }

    /// Called when the overlay closes externally (e.g. Esc, outside click, card tap).
    func handleOverlayDidDismiss() {
        stopKeyReleaseWatchdog()
        activeTrigger = nil
        pendingShowGeneration = nil
        pendingReleaseBeforeShow = nil
    }

    @discardableResult
    func start() -> Bool {
        stop()

        let mask: CGEventMask =
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue) |
            (1 << CGEventType.otherMouseDragged.rawValue) |
            (1 << CGEventType.mouseMoved.rawValue) |
            (1 << CGEventType.leftMouseDragged.rawValue) |
            (1 << CGEventType.rightMouseDragged.rawValue) |
            (1 << CGEventType.keyDown.rawValue) |
            (1 << CGEventType.keyUp.rawValue) |
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.scrollWheel.rawValue) |
            (1 << 14) // NX_SYSDEFINED (hardware media/function key fallback)

        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: { proxy, type, event, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<GlobalInputMonitor>.fromOpaque(userInfo).takeUnretainedValue()
                return monitor.handleCGEvent(proxy: proxy, type: type, event: event)
            },
            userInfo: refcon
        ) else {
            isTapRunning = false
            lastTriggerLog = "事件监听未启动（需授予「辅助功能」权限）"
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        self.eventTap = tap
        self.runLoopSource = source
        self.isTapRunning = true
        self.lastTriggerLog = "监听已就绪（按住 F3 移选松手即切 · 中键）"
        return true
    }

    func stop() {
        cancelPendingBrowserMiddle()
        stopKeyReleaseWatchdog()
        activeTrigger = nil
        pendingShowGeneration = nil
        pendingReleaseBeforeShow = nil
        swallowNextMiddleUp = false
        swallowNextKeyUpCode = nil
        swallowNextKeyUpIsF3 = false

        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            eventTap = nil
        }
        isTapRunning = false
    }

    // MARK: - Core CGEvent Callback (Runs on Main RunLoop; Must Return Immediately < 0.2ms)

    private func handleCGEvent(
        proxy: CGEventTapProxy,
        type: CGEventType,
        event: CGEvent
    ) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return Unmanaged.passUnretained(event)
        }

        if type.rawValue == 14 { // NX_SYSDEFINED
            return handleSysDefined(event)
        }

        switch type {
        case .mouseMoved, .leftMouseDragged, .rightMouseDragged:
            if let overlay = overlayController, overlay.isVisible {
                overlay.updatePointer(cocoaLocation: NSEvent.mouseLocation)
            }
            return Unmanaged.passUnretained(event)

        case .otherMouseDragged:
            let btn = event.getIntegerValueField(.mouseEventButtonNumber)
            if btn == 2 {
                if let pending = pendingBrowserMiddle {
                    let dist = hypot(
                        event.location.x - pending.cgLocation.x,
                        event.location.y - pending.cgLocation.y
                    )
                    if dist >= 12 {
                        promotePendingBrowserMiddleToRing()
                        return nil
                    }
                }
                if let overlay = overlayController, overlay.isVisible {
                    overlay.updatePointer(cocoaLocation: NSEvent.mouseLocation)
                    return nil
                }
            }
            return Unmanaged.passUnretained(event)

        case .otherMouseDown:
            return handleOtherMouseDown(event)

        case .otherMouseUp:
            return handleOtherMouseUp(event)

        case .keyDown:
            return handleKeyDown(event)

        case .keyUp:
            return handleKeyUp(event)

        case .flagsChanged:
            checkHardwareKeyReleaseIfNeeded()
            return Unmanaged.passUnretained(event)

        case .scrollWheel:
            if let overlay = overlayController, overlay.isVisible {
                let deltaY = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
                if deltaY != 0 {
                    overlay.cycleOuter(delta: deltaY > 0 ? -1 : 1)
                    return nil
                }
            }
            return Unmanaged.passUnretained(event)

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    // MARK: - Middle Mouse Handling

    private func handleOtherMouseDown(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let buttonNumber = event.getIntegerValueField(.mouseEventButtonNumber)
        guard buttonNumber == 2 else {
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticPassThroughTag {
            return Unmanaged.passUnretained(event)
        }

        let settings = settingsStore.settings
        guard settings.middleClickEnabled else {
            return Unmanaged.passUnretained(event)
        }

        // If ring is already visible in sticky mode, dismiss it cleanly on middle-click.
        if let overlay = overlayController, overlay.isVisible {
            swallowNextMiddleUp = true
            lastTriggerLog = "鼠标中键：关闭圆环"
            DispatchQueue.main.async { [weak self] in
                self?.overlayController?.dismiss()
            }
            return nil
        }

        let now = ProcessInfo.processInfo.systemUptime
        let cgLoc = event.location
        let cocoaLoc = NSEvent.mouseLocation

        if settings.middleClickBrowserHoldOnly,
           let frontBundle = windowEngine.frontmostBundleIdentifier(),
           settings.protectedBrowserBundleIDs.contains(frontBundle) {
            // Defer opening so a quick middle-click opens browser tabs normally, while holding triggers the ring.
            cancelPendingBrowserMiddle()
            let holdDelay = Double(max(120, min(400, settings.holdThresholdMs))) / 1000.0
            let work = DispatchWorkItem { [weak self] in
                self?.promotePendingBrowserMiddleToRing()
            }
            pendingBrowserMiddle = PendingBrowserMiddle(
                downTime: now,
                cgLocation: cgLoc,
                cocoaLocation: cocoaLoc,
                timerWorkItem: work
            )
            DispatchQueue.main.asyncAfter(deadline: .now() + holdDelay, execute: work)
            return nil
        }

        triggerGeneration &+= 1
        let gen = triggerGeneration
        activeTrigger = .middleMouse(downTime: now, startCocoa: cocoaLoc, openedViaHoldTimer: false, generation: gen)
        pendingShowGeneration = gen
        pendingReleaseBeforeShow = nil
        lastTriggerLog = "鼠标中键：已呼出圆环"

        DispatchQueue.main.async { [weak self] in
            self?.presentOverlayAsync(at: cocoaLoc, generation: gen)
        }
        return nil
    }

    private func handleOtherMouseUp(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let buttonNumber = event.getIntegerValueField(.mouseEventButtonNumber)
        guard buttonNumber == 2 else {
            return Unmanaged.passUnretained(event)
        }

        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticPassThroughTag {
            return Unmanaged.passUnretained(event)
        }

        if swallowNextMiddleUp {
            swallowNextMiddleUp = false
            return nil
        }

        // Quick click inside a protected browser: replay synthetic middle-click so opening links in new tab still works!
        if let pending = pendingBrowserMiddle {
            pending.timerWorkItem.cancel()
            pendingBrowserMiddle = nil
            lastTriggerLog = "浏览器轻点中键：已透传原功能"
            repostSyntheticMiddleClick(at: pending.cgLocation)
            return nil
        }

        guard case let .middleMouse(downTime, startCocoa, openedViaHoldTimer, generation) = activeTrigger else {
            return Unmanaged.passUnretained(event)
        }
        activeTrigger = nil

        let releaseCocoa = NSEvent.mouseLocation
        let elapsedMs = (ProcessInfo.processInfo.systemUptime - downTime) * 1000.0
        let dragDist = hypot(releaseCocoa.x - startCocoa.x, releaseCocoa.y - startCocoa.y)
        let threshold = Double(settingsStore.settings.holdThresholdMs)

        if pendingShowGeneration == generation {
            pendingReleaseBeforeShow = PendingReleaseBeforeShow(
                downTime: downTime,
                startCocoa: startCocoa,
                releaseCocoa: releaseCocoa,
                generation: generation,
                isF3Family: false
            )
            return nil
        }

        DispatchQueue.main.async { [weak self] in
            guard let self, let overlay = self.overlayController, overlay.isVisible else { return }
            overlay.updatePointer(cocoaLocation: releaseCocoa)
            let hasHoveredTarget = !overlay.selection.isInCenterHub
                && (overlay.selectedOuterItem != nil || overlay.selectedInnerItem != nil)
            if hasHoveredTarget && (dragDist >= 10 || elapsedMs >= threshold || openedViaHoldTimer) {
                overlay.commitCurrentSelectionAndDismiss()
                self.lastTriggerLog = "鼠标中键松手：切换选中窗口"
            } else if openedViaHoldTimer || elapsedMs >= threshold || dragDist >= 26 {
                overlay.commitCurrentSelectionAndDismiss()
                self.lastTriggerLog = "鼠标中键松手：切换选中窗口"
            } else {
                overlay.enterStickyMode()
                self.lastTriggerLog = "鼠标中键轻点：锁定圆环等待点选"
            }
        }
        return nil
    }

    private func promotePendingBrowserMiddleToRing() {
        guard let pending = pendingBrowserMiddle else { return }
        pending.timerWorkItem.cancel()
        pendingBrowserMiddle = nil

        let currentCocoa = NSEvent.mouseLocation
        triggerGeneration &+= 1
        let gen = triggerGeneration
        activeTrigger = .middleMouse(
            downTime: pending.downTime,
            startCocoa: pending.cocoaLocation,
            openedViaHoldTimer: true,
            generation: gen
        )
        lastTriggerLog = "浏览器长按中键：已呼出圆环"
        overlayController?.show(atCocoaLocation: pending.cocoaLocation, initialSticky: false)
        overlayController?.updatePointer(cocoaLocation: currentCocoa)
    }

    private func cancelPendingBrowserMiddle() {
        pendingBrowserMiddle?.timerWorkItem.cancel()
        pendingBrowserMiddle = nil
    }

    private func repostSyntheticMiddleClick(at cgLocation: CGPoint) {
        DispatchQueue.main.async {
            guard let src = CGEventSource(stateID: .hidSystemState),
                  let down = CGEvent(
                      mouseEventSource: src,
                      mouseType: .otherMouseDown,
                      mouseCursorPosition: cgLocation,
                      mouseButton: .center
                  ),
                  let up = CGEvent(
                      mouseEventSource: src,
                      mouseType: .otherMouseUp,
                      mouseCursorPosition: cgLocation,
                      mouseButton: .center
                  ) else { return }

            down.setIntegerValueField(.eventSourceUserData, value: Self.syntheticPassThroughTag)
            up.setIntegerValueField(.eventSourceUserData, value: Self.syntheticPassThroughTag)
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }

    // MARK: - F3, Backup Hotkey & Overlay Keyboard Navigation

    private func isF3KeyCode(_ keyCode: Int64) -> Bool {
        // 99 = kVK_F3 (standard F3), 160 = Apple Mission Control physical F3 key
        keyCode == 99 || keyCode == 160
    }

    private func isF3TriggerMatch(keyCode: Int64, flags: CGEventFlags) -> Bool {
        guard settingsStore.settings.f3TriggerEnabled else { return false }
        guard isF3KeyCode(keyCode) else { return false }
        let forbidden: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate]
        return flags.intersection(forbidden).isEmpty
    }

    private func isBackupShortcutMatch(keyCode: Int64, flags: CGEventFlags) -> Bool {
        guard let match = settingsStore.settings.backupShortcut.keyMatch else { return false }
        guard keyCode == match.keyCode else { return false }
        if match.requiresOption {
            let hasOpt = flags.contains(.maskAlternate)
            let forbidden: CGEventFlags = [.maskCommand, .maskControl]
            return hasOpt && flags.intersection(forbidden).isEmpty
        } else {
            let forbidden: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate]
            return flags.intersection(forbidden).isEmpty
        }
    }

    private func isHardwareTriggerPressed(keyCode: Int64, isF3Family: Bool) -> Bool {
        if isF3Family {
            return CGEventSource.keyState(.hidSystemState, key: CGKeyCode(99))
                || CGEventSource.keyState(.hidSystemState, key: CGKeyCode(160))
        }
        guard keyCode >= 0 && keyCode <= Int64(UInt16.max) else { return false }
        return CGEventSource.keyState(.hidSystemState, key: CGKeyCode(keyCode))
    }

    private func startKeyReleaseWatchdog(keyCode: Int64, isF3Family: Bool) {
        stopKeyReleaseWatchdog()
        observedHardwareKeyDown = isHardwareTriggerPressed(keyCode: keyCode, isF3Family: isF3Family)

        let timer = Timer(timeInterval: 0.025, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.checkHardwareKeyReleaseIfNeeded()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        keyReleaseWatchdog = timer
    }

    private func stopKeyReleaseWatchdog() {
        keyReleaseWatchdog?.invalidate()
        keyReleaseWatchdog = nil
        observedHardwareKeyDown = false
    }

    private func checkHardwareKeyReleaseIfNeeded() {
        guard case let .keyboardKey(triggerCode, isF3Family, downTime, startCocoa, generation) = activeTrigger else {
            stopKeyReleaseWatchdog()
            return
        }
        let pressedNow = isHardwareTriggerPressed(keyCode: triggerCode, isF3Family: isF3Family)
        if pressedNow {
            observedHardwareKeyDown = true
        } else if observedHardwareKeyDown {
            // Hardware key transitioned down -> up without a matching CGEvent .keyUp (e.g. Fn released before F3).
            finishKeyboardRelease(
                downTime: downTime,
                startCocoa: startCocoa,
                releaseCocoa: NSEvent.mouseLocation,
                generation: generation,
                isF3Family: isF3Family
            )
        }
    }

    private func handleSysDefined(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        guard let nsEvent = NSEvent(cgEvent: event),
              nsEvent.subtype.rawValue == 8 else { // NX_SUBTYPE_AUX_CONTROL_BUTTONS
            return Unmanaged.passUnretained(event)
        }
        let data1 = nsEvent.data1
        let keyFlags = data1 & 0x0000FFFF
        let keyState = (keyFlags & 0xFF00) >> 8
        let isKeyUp = (keyState == 0x0B)

        if isKeyUp,
           case let .keyboardKey(triggerCode, isF3Family, downTime, startCocoa, generation) = activeTrigger,
           isF3Family,
           observedHardwareKeyDown,
           !isHardwareTriggerPressed(keyCode: triggerCode, isF3Family: true) {
            finishKeyboardRelease(
                downTime: downTime,
                startCocoa: startCocoa,
                releaseCocoa: NSEvent.mouseLocation,
                generation: generation,
                isF3Family: true
            )
            return nil
        }
        return Unmanaged.passUnretained(event)
    }

    private func handleKeyDown(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
        let flags = event.flags

        let matchedF3 = isF3TriggerMatch(keyCode: keyCode, flags: flags)
        let matchedBackup = !matchedF3 && isBackupShortcutMatch(keyCode: keyCode, flags: flags)

        if matchedF3 || matchedBackup {
            if isRepeat { return nil }

            let label = matchedF3 ? (keyCode == 160 ? "F3 (调度中心键)" : "F3") : settingsStore.settings.backupShortcut.title
            if let overlay = overlayController, overlay.isVisible {
                swallowNextKeyUpCode = keyCode
                swallowNextKeyUpIsF3 = matchedF3
                lastTriggerLog = "\(label)：关闭圆环"
                DispatchQueue.main.async { [weak self] in
                    self?.overlayController?.dismiss()
                }
                return nil
            }

            let now = ProcessInfo.processInfo.systemUptime
            let cocoaLoc = NSEvent.mouseLocation
            triggerGeneration &+= 1
            let gen = triggerGeneration
            activeTrigger = .keyboardKey(
                keyCode: keyCode,
                isF3Family: matchedF3,
                downTime: now,
                startCocoa: cocoaLoc,
                generation: gen
            )
            pendingShowGeneration = gen
            pendingReleaseBeforeShow = nil
            lastTriggerLog = "\(label)：按住滑选，松手切换"
            startKeyReleaseWatchdog(keyCode: keyCode, isF3Family: matchedF3)

            // Dispatch overlay presentation asynchronously so CGEventTap returns in <0.1ms and never times out.
            DispatchQueue.main.async { [weak self] in
                self?.presentOverlayAsync(at: cocoaLoc, generation: gen)
            }
            return nil
        }

        // Handle navigation & window-management hotkeys while the radial overlay is open
        if let overlay = overlayController, overlay.isVisible {
            let hasCmd = flags.contains(.maskCommand)
            let hasCtrl = flags.contains(.maskControl)
            if !hasCmd && !hasCtrl {
                switch keyCode {
                case 53: // Esc
                    DispatchQueue.main.async { overlay.dismiss() }
                    return nil
                case 48: // Tab -> switch between Apps/Windows and Task Workspaces
                    DispatchQueue.main.async { overlay.toggleMode() }
                    return nil
                case 36, 76, 49: // Return / Enter / Space -> commit selection
                    DispatchQueue.main.async { overlay.commitCurrentSelectionAndDismiss() }
                    return nil
                case 123: // Left arrow
                    overlay.cycleInner(delta: -1)
                    return nil
                case 124: // Right arrow
                    overlay.cycleInner(delta: 1)
                    return nil
                case 126: // Up arrow
                    overlay.cycleOuter(delta: -1)
                    return nil
                case 125: // Down arrow
                    overlay.cycleOuter(delta: 1)
                    return nil
                case 13, 51: // W / Delete -> close hovered window
                    DispatchQueue.main.async { overlay.performCloseOnHovered() }
                    return nil
                case 46: // M -> minimize/unminimize hovered window
                    DispatchQueue.main.async { overlay.performMinimizeOnHovered() }
                    return nil
                case 37: // L -> snap left half
                    DispatchQueue.main.async { overlay.performSnapOnHovered(.leftHalf) }
                    return nil
                case 15: // R -> snap right half
                    DispatchQueue.main.async { overlay.performSnapOnHovered(.rightHalf) }
                    return nil
                case 3: // F -> maximize
                    DispatchQueue.main.async { overlay.performSnapOnHovered(.maximize) }
                    return nil
                case 8 where !flags.contains(.maskAlternate): // C -> center
                    DispatchQueue.main.async { overlay.performSnapOnHovered(.center) }
                    return nil
                case 18, 19, 20, 21, 23, 22, 26, 28, 25: // Top-row 1..9
                    let numberMap: [Int64: Int] = [
                        18: 0, 19: 1, 20: 2, 21: 3, 23: 4, 22: 5, 26: 6, 28: 7, 25: 8
                    ]
                    if let idx = numberMap[keyCode] {
                        if flags.contains(.maskShift) {
                            DispatchQueue.main.async { overlay.selectAndCommitOuter(index: idx) }
                        } else {
                            overlay.selectInner(index: idx)
                        }
                        return nil
                    }
                default:
                    break
                }
            }
        }

        return Unmanaged.passUnretained(event)
    }

    private func handleKeyUp(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

        if let swallowCode = swallowNextKeyUpCode,
           swallowCode == keyCode || (swallowNextKeyUpIsF3 && isF3KeyCode(keyCode)) {
            swallowNextKeyUpCode = nil
            swallowNextKeyUpIsF3 = false
            return nil
        }

        guard case let .keyboardKey(triggerCode, isF3Family, downTime, startCocoa, generation) = activeTrigger,
              triggerCode == keyCode || (isF3Family && isF3KeyCode(keyCode)) else {
            return Unmanaged.passUnretained(event)
        }

        finishKeyboardRelease(
            downTime: downTime,
            startCocoa: startCocoa,
            releaseCocoa: NSEvent.mouseLocation,
            generation: generation,
            isF3Family: isF3Family
        )
        return nil
    }

    private func presentOverlayAsync(at cocoaLoc: CGPoint, generation: UInt64) {
        guard pendingShowGeneration == generation else { return }
        pendingShowGeneration = nil

        overlayController?.show(atCocoaLocation: cocoaLoc, initialSticky: false)

        // If user already started moving the mouse while the ring was initializing, sync immediately.
        let liveCocoa = NSEvent.mouseLocation
        if hypot(liveCocoa.x - cocoaLoc.x, liveCocoa.y - cocoaLoc.y) >= 4 {
            overlayController?.updatePointer(cocoaLocation: liveCocoa)
        }

        // If the trigger was released during async presentation, apply the release decision right away.
        if let pendingRel = pendingReleaseBeforeShow, pendingRel.generation == generation {
            pendingReleaseBeforeShow = nil
            applyKeyboardReleaseDecision(
                downTime: pendingRel.downTime,
                startCocoa: pendingRel.startCocoa,
                releaseCocoa: pendingRel.releaseCocoa,
                isF3Family: pendingRel.isF3Family
            )
        }
    }

    private func finishKeyboardRelease(
        downTime: TimeInterval,
        startCocoa: CGPoint,
        releaseCocoa: CGPoint,
        generation: UInt64,
        isF3Family: Bool
    ) {
        stopKeyReleaseWatchdog()
        activeTrigger = nil

        if pendingShowGeneration == generation {
            pendingReleaseBeforeShow = PendingReleaseBeforeShow(
                downTime: downTime,
                startCocoa: startCocoa,
                releaseCocoa: releaseCocoa,
                generation: generation,
                isF3Family: isF3Family
            )
            return
        }

        DispatchQueue.main.async { [weak self] in
            self?.applyKeyboardReleaseDecision(
                downTime: downTime,
                startCocoa: startCocoa,
                releaseCocoa: releaseCocoa,
                isF3Family: isF3Family
            )
        }
    }

    private func applyKeyboardReleaseDecision(
        downTime: TimeInterval,
        startCocoa: CGPoint,
        releaseCocoa: CGPoint,
        isF3Family: Bool
    ) {
        guard let overlay = overlayController, overlay.isVisible else { return }

        // Always sync the exact cursor coordinate at the instant F3 is released.
        overlay.updatePointer(cocoaLocation: releaseCocoa)

        let elapsedMs = (ProcessInfo.processInfo.systemUptime - downTime) * 1000.0
        let dragDist = hypot(releaseCocoa.x - startCocoa.x, releaseCocoa.y - startCocoa.y)
        let threshold = Double(settingsStore.settings.holdThresholdMs)
        let hasHoveredTarget = !overlay.selection.isInCenterHub
            && (overlay.selectedOuterItem != nil || overlay.selectedInnerItem != nil)

        if hasHoveredTarget && (dragDist >= 8 || elapsedMs >= threshold) {
            // Pointer is hovering an app icon or outer file/window card -> switch immediately on F3 release!
            overlay.commitCurrentSelectionAndDismiss()
            lastTriggerLog = isF3Family ? "F3 松手：直接切换选中窗口" : "快捷键松手：直接切换选中窗口"
        } else if elapsedMs >= threshold || dragDist >= 24 {
            // Held and released back in center hub -> cancel & dismiss cleanly.
            overlay.commitCurrentSelectionAndDismiss()
            lastTriggerLog = isF3Family ? "F3 松手：已取消" : "快捷键松手：已取消"
        } else {
            // Very quick tap without moving cursor -> sticky mode for optional click / arrow-key navigation.
            overlay.enterStickyMode()
            lastTriggerLog = "快捷键轻按：锁定圆环等待点选"
        }
    }
}
