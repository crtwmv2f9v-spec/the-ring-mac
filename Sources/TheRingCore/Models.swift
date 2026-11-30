import AppKit
import CoreGraphics
import Foundation

// MARK: - Ring Mode & Window Actions

public enum RingDisplayMode: String, Codable, CaseIterable, Sendable {
    case appsAndWindows
    case taskWorkspaces

    public var title: String {
        switch self {
        case .appsAndWindows: return "应用与子窗口"
        case .taskWorkspaces: return "任务工作区"
        }
    }

    public var shortLabel: String {
        switch self {
        case .appsAndWindows: return "应用"
        case .taskWorkspaces: return "任务"
        }
    }
}

public enum WindowSnapAction: String, CaseIterable, Sendable {
    case leftHalf
    case rightHalf
    case maximize
    case center

    public var label: String {
        switch self {
        case .leftHalf: return "左半屏"
        case .rightHalf: return "右半屏"
        case .maximize: return "铺满"
        case .center: return "居中"
        }
    }

    public var symbolName: String {
        switch self {
        case .leftHalf: return "rectangle.lefthalf.filled"
        case .rightHalf: return "rectangle.righthalf.filled"
        case .maximize: return "arrow.up.left.and.arrow.down.right"
        case .center: return "viewfinder"
        }
    }
}

public enum AppSortOrder: String, Codable, CaseIterable, Sendable {
    case mostRecentlyUsed
    case alphabetical

    public var title: String {
        switch self {
        case .mostRecentlyUsed: return "最近使用优先"
        case .alphabetical: return "按名称排序"
        }
    }
}

public enum RingAnchorBehavior: String, Codable, CaseIterable, Sendable {
    case followCursor
    case screenCenter

    public var title: String {
        switch self {
        case .followCursor: return "跟随鼠标光标"
        case .screenCenter: return "当前屏幕中央"
        }
    }
}

public enum RingSizePreset: String, Codable, CaseIterable, Sendable {
    case compact
    case large
    case extraLarge

    public var title: String {
        switch self {
        case .compact: return "紧凑 (0.85×)"
        case .large: return "大号精致 (1.0× 推荐)"
        case .extraLarge: return "大屏超大 (1.16×)"
        }
    }

    public var scale: CGFloat {
        switch self {
        case .compact: return 0.85
        case .large: return 1.0
        case .extraLarge: return 1.16
        }
    }
}

public enum BackupShortcutPreset: String, Codable, CaseIterable, Sendable {
    case none
    case optionSpace
    case optionC
    case optionTab
    case f4

    public var title: String {
        switch self {
        case .none: return "关闭"
        case .optionSpace: return "⌥ + Space"
        case .optionC: return "⌥ + C"
        case .optionTab: return "⌥ + Tab"
        case .f4: return "F4"
        }
    }

    /// Virtual keyCode + required modifier flags (nil when disabled).
    public var keyMatch: (keyCode: Int64, requiresOption: Bool)? {
        switch self {
        case .none: return nil
        case .optionSpace: return (49, true)   // kVK_Space
        case .optionC: return (8, true)        // kVK_ANSI_C
        case .optionTab: return (48, true)     // kVK_Tab
        case .f4: return (118, false)          // kVK_F4
        }
    }
}

// MARK: - App Settings

public struct AppSettings: Codable, Equatable, Sendable {
    public var middleClickEnabled: Bool
    public var middleClickBrowserHoldOnly: Bool
    public var protectedBrowserBundleIDs: [String]
    public var f3TriggerEnabled: Bool
    public var backupShortcut: BackupShortcutPreset
    public var holdThresholdMs: Int
    public var anchorBehavior: RingAnchorBehavior
    public var appSortOrder: AppSortOrder
    public var showHiddenApps: Bool
    public var showMinimizedWindows: Bool
    public var enableLiveThumbnails: Bool
    public var maxInnerItems: Int
    public var defaultMode: RingDisplayMode
    public var ringSize: RingSizePreset

    public static let defaultBrowserBundleIDs: [String] = [
        "com.google.Chrome",
        "com.apple.Safari",
        "com.microsoft.edgemac",
        "company.thebrowser.Browser",
        "org.mozilla.firefox",
        "com.brave.Browser",
        "com.operasoftware.Opera",
        "com.vivaldi.Vivaldi",
        "app.zen-browser.zen"
    ]

    public static let `default` = AppSettings(
        middleClickEnabled: true,
        middleClickBrowserHoldOnly: true,
        protectedBrowserBundleIDs: defaultBrowserBundleIDs,
        f3TriggerEnabled: true,
        backupShortcut: .optionC,
        holdThresholdMs: 220,
        anchorBehavior: .followCursor,
        appSortOrder: .mostRecentlyUsed,
        showHiddenApps: true,
        showMinimizedWindows: true,
        enableLiveThumbnails: false,
        maxInnerItems: 12,
        defaultMode: .appsAndWindows,
        ringSize: .large
    )

    public init(
        middleClickEnabled: Bool = true,
        middleClickBrowserHoldOnly: Bool = true,
        protectedBrowserBundleIDs: [String] = AppSettings.defaultBrowserBundleIDs,
        f3TriggerEnabled: Bool = true,
        backupShortcut: BackupShortcutPreset = .optionC,
        holdThresholdMs: Int = 220,
        anchorBehavior: RingAnchorBehavior = .followCursor,
        appSortOrder: AppSortOrder = .mostRecentlyUsed,
        showHiddenApps: Bool = true,
        showMinimizedWindows: Bool = true,
        enableLiveThumbnails: Bool = false,
        maxInnerItems: Int = 12,
        defaultMode: RingDisplayMode = .appsAndWindows,
        ringSize: RingSizePreset = .large
    ) {
        self.middleClickEnabled = middleClickEnabled
        self.middleClickBrowserHoldOnly = middleClickBrowserHoldOnly
        self.protectedBrowserBundleIDs = protectedBrowserBundleIDs
        self.f3TriggerEnabled = f3TriggerEnabled
        self.backupShortcut = backupShortcut
        self.holdThresholdMs = holdThresholdMs
        self.anchorBehavior = anchorBehavior
        self.appSortOrder = appSortOrder
        self.showHiddenApps = showHiddenApps
        self.showMinimizedWindows = showMinimizedWindows
        self.enableLiveThumbnails = enableLiveThumbnails
        self.maxInnerItems = maxInnerItems
        self.defaultMode = defaultMode
        self.ringSize = ringSize
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings.default
        self.middleClickEnabled = try c.decodeIfPresent(Bool.self, forKey: .middleClickEnabled) ?? d.middleClickEnabled
        self.middleClickBrowserHoldOnly = try c.decodeIfPresent(Bool.self, forKey: .middleClickBrowserHoldOnly) ?? d.middleClickBrowserHoldOnly
        self.protectedBrowserBundleIDs = try c.decodeIfPresent([String].self, forKey: .protectedBrowserBundleIDs) ?? d.protectedBrowserBundleIDs
        self.f3TriggerEnabled = try c.decodeIfPresent(Bool.self, forKey: .f3TriggerEnabled) ?? d.f3TriggerEnabled
        self.backupShortcut = try c.decodeIfPresent(BackupShortcutPreset.self, forKey: .backupShortcut) ?? d.backupShortcut
        self.holdThresholdMs = try c.decodeIfPresent(Int.self, forKey: .holdThresholdMs) ?? d.holdThresholdMs
        self.anchorBehavior = try c.decodeIfPresent(RingAnchorBehavior.self, forKey: .anchorBehavior) ?? d.anchorBehavior
        self.appSortOrder = try c.decodeIfPresent(AppSortOrder.self, forKey: .appSortOrder) ?? d.appSortOrder
        self.showHiddenApps = try c.decodeIfPresent(Bool.self, forKey: .showHiddenApps) ?? d.showHiddenApps
        self.showMinimizedWindows = try c.decodeIfPresent(Bool.self, forKey: .showMinimizedWindows) ?? d.showMinimizedWindows
        self.enableLiveThumbnails = try c.decodeIfPresent(Bool.self, forKey: .enableLiveThumbnails) ?? d.enableLiveThumbnails
        self.maxInnerItems = try c.decodeIfPresent(Int.self, forKey: .maxInnerItems) ?? d.maxInnerItems
        self.defaultMode = try c.decodeIfPresent(RingDisplayMode.self, forKey: .defaultMode) ?? d.defaultMode
        self.ringSize = try c.decodeIfPresent(RingSizePreset.self, forKey: .ringSize) ?? d.ringSize
    }
}

public final class SettingsStore: ObservableObject {
    @Published public var settings: AppSettings {
        didSet {
            persist()
        }
    }

    private let defaults: UserDefaults
    private let storageKey = "TheRingMac.AppSettings.v1"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            self.settings = decoded
        } else {
            self.settings = .default
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: storageKey)
        }
    }

    public func resetToDefaults() {
        settings = .default
    }
}

// MARK: - Live Window & App Snapshots

public enum WindowTabActivation: Hashable, Sendable {
    case none
    case windowMenuItem(rawTitle: String, menuIndex: Int)
    case axTabButton(tabTitle: String, tabIndex: Int)
}

public struct ManagedWindow: Identifiable, Hashable {
    public let id: String
    public let pid: pid_t
    public let appName: String
    public let bundleIdentifier: String
    public let title: String
    public let windowNumber: CGWindowID?
    public let axIndex: Int
    public let frameAX: CGRect
    public let isMinimized: Bool
    public let isMain: Bool
    public let isOnScreen: Bool
    public let isCachedFromOtherSpace: Bool
    public let tabActivation: WindowTabActivation

    public init(
        id: String,
        pid: pid_t,
        appName: String,
        bundleIdentifier: String,
        title: String,
        windowNumber: CGWindowID?,
        axIndex: Int,
        frameAX: CGRect,
        isMinimized: Bool,
        isMain: Bool,
        isOnScreen: Bool,
        isCachedFromOtherSpace: Bool = false,
        tabActivation: WindowTabActivation = .none
    ) {
        self.id = id
        self.pid = pid
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.title = title
        self.windowNumber = windowNumber
        self.axIndex = axIndex
        self.frameAX = frameAX
        self.isMinimized = isMinimized
        self.isMain = isMain
        self.isOnScreen = isOnScreen
        self.isCachedFromOtherSpace = isCachedFromOtherSpace
        self.tabActivation = tabActivation
    }

    public var isDocumentTab: Bool {
        tabActivation != .none
    }

    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? appName : trimmed
    }
}

public struct RunningAppGroup: Identifiable {
    public let id: String
    public let pid: pid_t
    public let name: String
    public let bundleIdentifier: String
    public let icon: NSImage
    public let isActive: Bool
    public let isHidden: Bool
    public let windows: [ManagedWindow]

    public init(
        id: String,
        pid: pid_t,
        name: String,
        bundleIdentifier: String,
        icon: NSImage,
        isActive: Bool,
        isHidden: Bool,
        windows: [ManagedWindow]
    ) {
        self.id = id
        self.pid = pid
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.icon = icon
        self.isActive = isActive
        self.isHidden = isHidden
        self.windows = windows
    }
}

// MARK: - Custom Task Workspaces & Sub-Tasks

public enum SubTaskKind: String, Codable, CaseIterable, Sendable {
    case windowMatch
    case appLaunch
    case fileOrFolder
    case webURL

    public var label: String {
        switch self {
        case .windowMatch: return "绑定窗口"
        case .appLaunch: return "应用"
        case .fileOrFolder: return "文件/目录"
        case .webURL: return "网页链接"
        }
    }
}

public struct SubTaskItem: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var title: String
    public var kind: SubTaskKind
    public var bundleIdentifier: String?
    public var windowTitleContains: String?
    public var targetPathOrURL: String?

    public init(
        id: UUID = UUID(),
        title: String,
        kind: SubTaskKind,
        bundleIdentifier: String? = nil,
        windowTitleContains: String? = nil,
        targetPathOrURL: String? = nil
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.bundleIdentifier = bundleIdentifier
        self.windowTitleContains = windowTitleContains
        self.targetPathOrURL = targetPathOrURL
    }
}

public struct TaskWorkspace: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var symbolName: String
    public var accentHex: String
    public var subTasks: [SubTaskItem]

    public init(
        id: UUID = UUID(),
        name: String,
        symbolName: String = "square.stack.3d.up.fill",
        accentHex: String = "#4F8BFF",
        subTasks: [SubTaskItem] = []
    ) {
        self.id = id
        self.name = name
        self.symbolName = symbolName
        self.accentHex = accentHex
        self.subTasks = subTasks
    }
}

// MARK: - Unified Ring Display Models

public enum RingOuterTarget {
    case liveWindow(ManagedWindow)
    case taskSubItem(workspaceID: UUID, subTask: SubTaskItem, matchedWindow: ManagedWindow?)
}

public struct RingOuterItem: Identifiable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let icon: NSImage?
    public let symbolName: String?
    public let isMinimized: Bool
    public let isLiveMatched: Bool
    public let windowNumber: CGWindowID?
    public let target: RingOuterTarget

    public init(
        id: String,
        title: String,
        subtitle: String,
        icon: NSImage?,
        symbolName: String? = nil,
        isMinimized: Bool = false,
        isLiveMatched: Bool = true,
        windowNumber: CGWindowID? = nil,
        target: RingOuterTarget
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.symbolName = symbolName
        self.isMinimized = isMinimized
        self.isLiveMatched = isLiveMatched
        self.windowNumber = windowNumber
        self.target = target
    }
}

public enum RingInnerTarget {
    case runningApp(RunningAppGroup)
    case taskWorkspace(TaskWorkspace)
}

public struct RingInnerItem: Identifiable {
    public let id: String
    public let title: String
    public let icon: NSImage?
    public let symbolName: String?
    public let accentHex: String
    public let isActive: Bool
    public let isHidden: Bool
    public let badgeCount: Int
    public let outerItems: [RingOuterItem]
    public let target: RingInnerTarget

    public init(
        id: String,
        title: String,
        icon: NSImage?,
        symbolName: String? = nil,
        accentHex: String = "#5CA3FF",
        isActive: Bool = false,
        isHidden: Bool = false,
        badgeCount: Int = 0,
        outerItems: [RingOuterItem] = [],
        target: RingInnerTarget
    ) {
        self.id = id
        self.title = title
        self.icon = icon
        self.symbolName = symbolName
        self.accentHex = accentHex
        self.isActive = isActive
        self.isHidden = isHidden
        self.badgeCount = badgeCount
        self.outerItems = outerItems
        self.target = target
    }
}
