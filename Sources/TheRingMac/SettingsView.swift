import AppKit
import SwiftUI
import TheRingCore

// MARK: - Observable Settings UI State (Zero @State macro dependency for CLT compatibility)

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published var newBundleID: String = ""
    @Published var selectedWorkspaceID: UUID?
    @Published var newWorkspaceName: String = ""
    @Published var selectedAccentHex: String = "#4F8BFF"
    @Published var selectedSymbol: String = "folder.fill"
    @Published var showLivePicker: Bool = false
    @Published var liveWindows: [ManagedWindow] = []
    @Published var manualTitle: String = ""
    @Published var manualTarget: String = ""
    @Published var manualKind: SubTaskKind = .fileOrFolder
    @Published var permissionStatus: PermissionStatus = PermissionService.currentStatus()

    func refreshPermissions() {
        permissionStatus = PermissionService.currentStatus()
    }
}

// MARK: - Preferences & Task Workspace Manager

struct SettingsRootView: View {
    @ObservedObject var viewModel: SettingsViewModel
    @ObservedObject var settingsStore: SettingsStore
    @ObservedObject var workspaceStore: TaskWorkspaceStore
    @ObservedObject var inputMonitor: GlobalInputMonitor
    let windowEngine: WindowEngine
    let onRestartTap: () -> Void
    let onTestRing: () -> Void

    var body: some View {
        TabView {
            TriggerSettingsTab(
                viewModel: viewModel,
                settingsStore: settingsStore,
                inputMonitor: inputMonitor,
                onRestartTap: onRestartTap,
                onTestRing: onTestRing
            )
            .tabItem {
                Label("触发与快捷键", systemImage: "cursorarrow.click.2")
            }

            TaskWorkspaceManagerTab(
                viewModel: viewModel,
                workspaceStore: workspaceStore,
                windowEngine: windowEngine,
                settingsStore: settingsStore
            )
            .tabItem {
                Label("任务工作区", systemImage: "square.stack.3d.up.fill")
            }

            DisplayAndPermissionsTab(
                viewModel: viewModel,
                settingsStore: settingsStore,
                inputMonitor: inputMonitor,
                onRestartTap: onRestartTap
            )
            .tabItem {
                Label("外观与权限", systemImage: "slider.horizontal.3")
            }
        }
        .padding(16)
        .frame(width: 650, height: 480)
    }
}

// MARK: - Tab 1: Triggers

private struct TriggerSettingsTab: View {
    @ObservedObject var viewModel: SettingsViewModel
    @ObservedObject var settingsStore: SettingsStore
    @ObservedObject var inputMonitor: GlobalInputMonitor
    let onRestartTap: () -> Void
    let onTestRing: () -> Void

    var body: some View {
        Form {
            Section("全局监听状态") {
                HStack {
                    Circle()
                        .fill(inputMonitor.isTapRunning ? Color.green : Color.orange)
                        .frame(width: 9, height: 9)
                    Text(inputMonitor.lastTriggerLog)
                        .font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    Button("测试呼出圆环") { onTestRing() }
                    Button("重启监听") { onRestartTap() }
                }
            }

            Section("鼠标中键激活") {
                Toggle("启用鼠标中键呼出圆环（轻点锁定点选 / 长按滑选松手即切）", isOn: $settingsStore.settings.middleClickEnabled)
                Toggle("浏览器保护：轻点保留中键开新标签，按住触发圆环", isOn: $settingsStore.settings.middleClickBrowserHoldOnly)
                    .disabled(!settingsStore.settings.middleClickEnabled)

                HStack {
                    Text("长按判定阈值：\(settingsStore.settings.holdThresholdMs) ms")
                        .frame(width: 175, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { Double(settingsStore.settings.holdThresholdMs) },
                            set: { settingsStore.settings.holdThresholdMs = Int($0) }
                        ),
                        in: 130...380,
                        step: 10
                    )
                }

                if settingsStore.settings.middleClickBrowserHoldOnly {
                    HStack {
                        TextField("添加浏览器 Bundle ID（如 com.google.Chrome）", text: $viewModel.newBundleID)
                            .textFieldStyle(.roundedBorder)
                        Button("添加") {
                            let trimmed = viewModel.newBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !trimmed.isEmpty && !settingsStore.settings.protectedBrowserBundleIDs.contains(trimmed) {
                                settingsStore.settings.protectedBrowserBundleIDs.append(trimmed)
                                viewModel.newBundleID = ""
                            }
                        }
                    }
                    Text("已保护：\(settingsStore.settings.protectedBrowserBundleIDs.joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }

            Section("F3 与备用快捷键") {
                Toggle("启用 F3 键呼出（按住 F3 移到目标上松手即切，兼容标准 F3 与调度中心键）", isOn: $settingsStore.settings.f3TriggerEnabled)
                HStack {
                    Text("若系统先触发调度中心，请在系统快捷键中关闭「调度中心」绑定")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("打开键盘快捷键设置") {
                        PermissionService.openKeyboardShortcutsSettings()
                    }
                    .controlSize(.small)
                }

                Picker("备用全局热键", selection: $settingsStore.settings.backupShortcut) {
                    ForEach(BackupShortcutPreset.allCases, id: \.self) { preset in
                        Text(preset.title).tag(preset)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Tab 2: Custom Task Workspaces & Sub-Tasks

private struct TaskWorkspaceManagerTab: View {
    @ObservedObject var viewModel: SettingsViewModel
    @ObservedObject var workspaceStore: TaskWorkspaceStore
    let windowEngine: WindowEngine
    @ObservedObject var settingsStore: SettingsStore

    private let colorChoices = ["#4F8BFF", "#34C759", "#FF9F0A", "#AF52DE", "#FF375F", "#5AC8FA"]
    private let symbolChoices = [
        "folder.fill", "doc.text.fill", "terminal.fill", "flask.fill",
        "chart.xyaxis.line", "book.fill", "hammer.fill", "star.fill"
    ]

    var body: some View {
        HStack(spacing: 12) {
            // Left column: Task Workspaces
            VStack(alignment: .leading, spacing: 8) {
                Text("主任务列表（内环）")
                    .font(.headline)

                List(selection: $viewModel.selectedWorkspaceID) {
                    ForEach(workspaceStore.workspaces) { ws in
                        HStack(spacing: 8) {
                            Image(systemName: ws.symbolName)
                                .foregroundStyle(Color(hex: ws.accentHex))
                            Text(ws.name)
                                .lineLimit(1)
                            Spacer()
                            Text("\(ws.subTasks.count)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .tag(ws.id)
                    }
                }
                .listStyle(.bordered(alternatesRowBackgrounds: true))

                HStack(spacing: 6) {
                    TextField("新建任务名称", text: $viewModel.newWorkspaceName)
                        .textFieldStyle(.roundedBorder)
                    Button("新增") {
                        workspaceStore.addWorkspace(
                            name: viewModel.newWorkspaceName,
                            symbolName: viewModel.selectedSymbol,
                            accentHex: viewModel.selectedAccentHex
                        )
                        viewModel.newWorkspaceName = ""
                        viewModel.selectedWorkspaceID = workspaceStore.workspaces.last?.id
                    }
                    .disabled(viewModel.newWorkspaceName.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                HStack(spacing: 5) {
                    ForEach(colorChoices, id: \.self) { hex in
                        Circle()
                            .fill(Color(hex: hex))
                            .frame(width: 15, height: 15)
                            .overlay(
                                Circle().stroke(Color.primary, lineWidth: viewModel.selectedAccentHex == hex ? 2 : 0)
                            )
                            .onTapGesture { viewModel.selectedAccentHex = hex }
                    }
                    Spacer()
                    Picker("", selection: $viewModel.selectedSymbol) {
                        ForEach(symbolChoices, id: \.self) { sym in
                            Image(systemName: sym).tag(sym)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 56)
                }
            }
            .frame(width: 225)

            Divider()

            // Right column: Sub-Tasks inside selected workspace
            VStack(alignment: .leading, spacing: 8) {
                if let ws = currentWorkspace {
                    HStack {
                        Image(systemName: ws.symbolName)
                            .foregroundStyle(Color(hex: ws.accentHex))
                        Text("子任务（外环）：\(ws.name)")
                            .font(.headline)
                        Spacer()
                        Button("聚焦整组") {
                            let apps = windowEngine.snapshotRunningApps(settings: settingsStore.settings)
                            windowEngine.focusWorkspace(ws, runningApps: apps)
                        }
                        .controlSize(.small)
                        Button(role: .destructive) {
                            workspaceStore.deleteWorkspace(id: ws.id)
                            viewModel.selectedWorkspaceID = workspaceStore.workspaces.first?.id
                        } label: {
                            Image(systemName: "trash")
                        }
                        .controlSize(.small)
                    }

                    List {
                        ForEach(ws.subTasks) { sub in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(sub.title)
                                        .font(.system(size: 12.5, weight: .medium))
                                    Text(subDetail(sub))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Button {
                                    workspaceStore.removeSubTask(id: sub.id, fromWorkspaceID: ws.id)
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .foregroundStyle(.red.opacity(0.8))
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .listStyle(.bordered(alternatesRowBackgrounds: true))

                    HStack {
                        Button("从当前打开窗口一键捕获…") {
                            let apps = windowEngine.snapshotRunningApps(settings: settingsStore.settings)
                            viewModel.liveWindows = apps.flatMap(\.windows)
                            viewModel.showLivePicker = true
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        Spacer()
                    }

                    // Quick add file / folder / URL sub-task
                    HStack(spacing: 6) {
                        Picker("", selection: $viewModel.manualKind) {
                            Text("文件/目录").tag(SubTaskKind.fileOrFolder)
                            Text("网页").tag(SubTaskKind.webURL)
                        }
                        .labelsHidden()
                        .frame(width: 90)
                        TextField("名称", text: $viewModel.manualTitle)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 95)
                        TextField(viewModel.manualKind == .webURL ? "https://..." : "~/路径", text: $viewModel.manualTarget)
                            .textFieldStyle(.roundedBorder)
                        Button("加子项") {
                            let t = viewModel.manualTitle.trimmingCharacters(in: .whitespaces)
                            let target = viewModel.manualTarget.trimmingCharacters(in: .whitespaces)
                            guard !t.isEmpty, !target.isEmpty else { return }
                            workspaceStore.addSubTask(
                                SubTaskItem(title: t, kind: viewModel.manualKind, targetPathOrURL: target),
                                toWorkspaceID: ws.id
                            )
                            viewModel.manualTitle = ""
                            viewModel.manualTarget = ""
                        }
                        .controlSize(.small)
                    }
                } else {
                    VStack(spacing: 8) {
                        Spacer()
                        Image(systemName: "square.stack.3d.up")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("在左侧选择一个任务，或新建任务工作区")
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .onAppear {
            if viewModel.selectedWorkspaceID == nil {
                viewModel.selectedWorkspaceID = workspaceStore.workspaces.first?.id
            }
        }
        .sheet(isPresented: $viewModel.showLivePicker) {
            VStack(alignment: .leading, spacing: 10) {
                Text("选择要绑定的当前打开窗口")
                    .font(.headline)
                List(viewModel.liveWindows) { win in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(win.displayTitle)
                                .font(.system(size: 12.5, weight: .semibold))
                            Text("\(win.appName)  (\(win.bundleIdentifier))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("绑定") {
                            if let wsID = currentWorkspace?.id {
                                workspaceStore.pinLiveWindow(win, toWorkspaceID: wsID)
                            }
                            viewModel.showLivePicker = false
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
                HStack {
                    Spacer()
                    Button("关闭") { viewModel.showLivePicker = false }
                }
            }
            .padding(16)
            .frame(width: 480, height: 340)
        }
    }

    private var currentWorkspace: TaskWorkspace? {
        guard let id = viewModel.selectedWorkspaceID else { return workspaceStore.workspaces.first }
        return workspaceStore.workspaces.first(where: { $0.id == id })
    }

    private func subDetail(_ sub: SubTaskItem) -> String {
        switch sub.kind {
        case .windowMatch:
            return "窗口匹配 · \(sub.bundleIdentifier ?? "") · \(sub.windowTitleContains ?? "任意窗口")"
        case .appLaunch:
            return "应用 · \(sub.bundleIdentifier ?? "")"
        case .fileOrFolder, .webURL:
            return "\(sub.kind.label) · \(sub.targetPathOrURL ?? "")"
        }
    }
}

// MARK: - Tab 3: Display & System Permissions

private struct DisplayAndPermissionsTab: View {
    @ObservedObject var viewModel: SettingsViewModel
    @ObservedObject var settingsStore: SettingsStore
    @ObservedObject var inputMonitor: GlobalInputMonitor
    let onRestartTap: () -> Void

    var body: some View {
        Form {
            Section("圆环显示与排序") {
                Picker("呼出默认视图", selection: $settingsStore.settings.defaultMode) {
                    ForEach(RingDisplayMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                Picker("圆环弹出位置", selection: $settingsStore.settings.anchorBehavior) {
                    ForEach(RingAnchorBehavior.allCases, id: \.self) { pos in
                        Text(pos.title).tag(pos)
                    }
                }
                Picker("圆环尺寸规格", selection: $settingsStore.settings.ringSize) {
                    ForEach(RingSizePreset.allCases, id: \.self) { sz in
                        Text(sz.title).tag(sz)
                    }
                }
                Picker("应用排列顺序", selection: $settingsStore.settings.appSortOrder) {
                    ForEach(AppSortOrder.allCases, id: \.self) { order in
                        Text(order.title).tag(order)
                    }
                }
                Stepper("内环最大显示项数：\(settingsStore.settings.maxInnerItems)", value: $settingsStore.settings.maxInnerItems, in: 5...16)
                Toggle("显示已隐藏的应用", isOn: $settingsStore.settings.showHiddenApps)
                Toggle("显示最小化的子窗口", isOn: $settingsStore.settings.showMinimizedWindows)
                Toggle("启用子窗口实时缩略图（需「屏幕录制」权限）", isOn: $settingsStore.settings.enableLiveThumbnails)
            }

            Section("macOS 系统权限") {
                HStack {
                    Image(systemName: viewModel.permissionStatus.accessibilityGranted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(viewModel.permissionStatus.accessibilityGranted ? .green : .orange)
                    VStack(alignment: .leading) {
                        Text("辅助功能（Accessibility）— 必需")
                            .fontWeight(.medium)
                        Text("用于全局拦截中键/F3 与枚举/置顶/管理各应用子窗口")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("请求授权") {
                        _ = PermissionService.requestAccessibilityPrompt()
                        PermissionService.openAccessibilitySettings()
                    }
                    .controlSize(.small)
                }

                HStack {
                    Image(systemName: viewModel.permissionStatus.screenRecordingGranted ? "checkmark.circle.fill" : "circle.dashed")
                        .foregroundStyle(viewModel.permissionStatus.screenRecordingGranted ? .green : .secondary)
                    VStack(alignment: .leading) {
                        Text("屏幕录制（Screen Recording）— 可选")
                            .fontWeight(.medium)
                        Text("仅在开启「实时缩略图」时需要；关闭时零开销运行")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("开启权限") {
                        _ = PermissionService.requestScreenRecordingPrompt()
                        PermissionService.openScreenRecordingSettings()
                    }
                    .controlSize(.small)
                }

                HStack {
                    Spacer()
                    Button("刷新权限状态并重启监听") {
                        viewModel.refreshPermissions()
                        onRestartTap()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear {
            viewModel.refreshPermissions()
        }
    }
}
