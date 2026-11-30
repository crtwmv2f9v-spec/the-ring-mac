import AppKit
import SwiftUI
import TheRingCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let settingsStore = SettingsStore()
    private let workspaceStore = TaskWorkspaceStore()
    private let windowEngine = WindowEngine()
    private let thumbnailService = ThumbnailService()

    private var overlayController: RingOverlayController!
    private var inputMonitor: GlobalInputMonitor!

    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var settingsWindow: NSWindow?
    private let settingsViewModel = SettingsViewModel()
    private var permissionPollTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        overlayController = RingOverlayController(
            settingsStore: settingsStore,
            workspaceStore: workspaceStore,
            windowEngine: windowEngine,
            thumbnailService: thumbnailService
        )
        overlayController.onOpenSettings = { [weak self] in
            self?.openSettingsWindow()
        }

        inputMonitor = GlobalInputMonitor(
            settingsStore: settingsStore,
            windowEngine: windowEngine,
            overlayController: overlayController
        )
        overlayController.onDismiss = { [weak self] in
            self?.inputMonitor?.handleOverlayDidDismiss()
        }

        setupMenuBar()
        startInputMonitoringWithGuidance()

        // If Accessibility isn't granted yet, open Settings once so the user sees live setup & test button.
        if !PermissionService.currentStatus().accessibilityGranted {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.openSettingsWindow()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        permissionPollTimer?.invalidate()
        inputMonitor?.stop()
    }

    // MARK: - Menu Bar

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let btn = item.button {
            let img = NSImage(systemSymbolName: "circle.circle.fill", accessibilityDescription: "TheRingMac")
            img?.isTemplate = true
            btn.image = img
            btn.toolTip = "TheRingMac 环形任务与窗口切换器"
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        statusMenu = menu
        populateMenu(menu)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        populateMenu(menu)
    }

    private func rebuildMenu() {
        if let menu = statusMenu {
            populateMenu(menu)
        }
    }

    private func populateMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let perms = PermissionService.currentStatus()

        let openRingItem = NSMenuItem(title: "立即呼出圆环", action: #selector(triggerRingFromMenu), keyEquivalent: "")
        openRingItem.target = self
        menu.addItem(openRingItem)

        let modeTitle = settingsStore.settings.defaultMode == .appsAndWindows
            ? "默认模式：应用与子窗口（点此切到任务工作区）"
            : "默认模式：任务工作区（点此切到应用与子窗口）"
        let toggleDefaultMode = NSMenuItem(title: modeTitle, action: #selector(toggleDefaultModeAction), keyEquivalent: "")
        toggleDefaultMode.target = self
        menu.addItem(toggleDefaultMode)

        menu.addItem(.separator())

        let statusText = inputMonitor.isTapRunning
            ? "监听运行中：中键\(settingsStore.settings.middleClickEnabled ? "✓" : "×") · F3\(settingsStore.settings.f3TriggerEnabled ? "✓" : "×")"
            : (perms.accessibilityGranted ? "监听未激活（点击重启）" : "未授「辅助功能」权限（点击前往设置）")
        let statusEntry = NSMenuItem(
            title: statusText,
            action: #selector(handleStatusClick),
            keyEquivalent: ""
        )
        statusEntry.target = self
        menu.addItem(statusEntry)

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "偏好设置与任务工作区…", action: #selector(openSettingsWindow), keyEquivalent: ",")
        settingsItem.target = self
        menu.addItem(settingsItem)

        let quitItem = NSMenuItem(title: "退出 TheRingMac", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Event Tap & Permission Polling

    private func startInputMonitoringWithGuidance() {
        let started = inputMonitor.start()
        rebuildMenu()

        if !started {
            // Poll gently every 2 seconds until Accessibility permission is granted, then auto-start tap.
            permissionPollTimer?.invalidate()
            permissionPollTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] timer in
                Task { @MainActor in
                    guard let self else {
                        timer.invalidate()
                        return
                    }
                    if PermissionService.currentStatus().accessibilityGranted {
                        if self.inputMonitor.start() {
                            self.rebuildMenu()
                            timer.invalidate()
                            self.permissionPollTimer = nil
                        }
                    }
                }
            }
        }
    }

    // MARK: - Menu Actions

    @objc private func triggerRingFromMenu() {
        overlayController.show(atCocoaLocation: NSEvent.mouseLocation, initialSticky: true)
    }

    @objc private func toggleDefaultModeAction() {
        settingsStore.settings.defaultMode = settingsStore.settings.defaultMode == .appsAndWindows
            ? .taskWorkspaces
            : .appsAndWindows
        rebuildMenu()
    }

    @objc private func handleStatusClick() {
        if PermissionService.currentStatus().accessibilityGranted {
            _ = inputMonitor.start()
            rebuildMenu()
        } else {
            _ = PermissionService.requestAccessibilityPrompt()
            PermissionService.openAccessibilitySettings()
        }
    }

    @objc func openSettingsWindow() {
        settingsViewModel.refreshPermissions()
        if settingsWindow == nil {
            let root = SettingsRootView(
                viewModel: settingsViewModel,
                settingsStore: settingsStore,
                workspaceStore: workspaceStore,
                inputMonitor: inputMonitor,
                windowEngine: windowEngine,
                onRestartTap: { [weak self] in
                    guard let self else { return }
                    _ = self.inputMonitor.start()
                    self.settingsViewModel.refreshPermissions()
                    self.rebuildMenu()
                },
                onTestRing: { [weak self] in
                    self?.triggerRingFromMenu()
                }
            )
            let hosting = NSHostingController(rootView: root)
            let win = NSWindow(contentViewController: hosting)
            win.title = "TheRingMac 偏好设置与任务工作区"
            win.styleMask = [.titled, .closable, .miniaturizable]
            win.center()
            win.isReleasedWhenClosed = false
            settingsWindow = win
        }

        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}
