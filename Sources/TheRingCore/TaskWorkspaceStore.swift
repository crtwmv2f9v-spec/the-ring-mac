import AppKit
import Foundation

// MARK: - Task Workspace Persistence & Live Window Matcher

public final class TaskWorkspaceStore: ObservableObject {
    @Published public var workspaces: [TaskWorkspace] = []

    public let fileURL: URL

    public init(fileURL: URL? = nil) {
        if let customURL = fileURL {
            self.fileURL = customURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.fileURL = appSupport
                .appendingPathComponent("TheRingMac", isDirectory: true)
                .appendingPathComponent("tasks.json")
        }
        load()
    }

    public func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            workspaces = Self.starterWorkspaces()
            save()
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            workspaces = try JSONDecoder().decode([TaskWorkspace].self, from: data)
        } catch {
            workspaces = Self.starterWorkspaces()
        }
    }

    public func save() {
        do {
            let dir = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(workspaces)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            NSLog("[TheRingMac] Failed to save tasks.json: \(error.localizedDescription)")
        }
    }

    public func addWorkspace(name: String, symbolName: String = "folder.fill", accentHex: String = "#4F8BFF") {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        workspaces.append(TaskWorkspace(name: trimmed, symbolName: symbolName, accentHex: accentHex, subTasks: []))
        save()
    }

    public func deleteWorkspace(id: UUID) {
        workspaces.removeAll { $0.id == id }
        save()
    }

    public func updateWorkspace(_ updated: TaskWorkspace) {
        guard let idx = workspaces.firstIndex(where: { $0.id == updated.id }) else { return }
        workspaces[idx] = updated
        save()
    }

    public func addSubTask(_ item: SubTaskItem, toWorkspaceID workspaceID: UUID) {
        guard let idx = workspaces.firstIndex(where: { $0.id == workspaceID }) else { return }
        workspaces[idx].subTasks.append(item)
        save()
    }

    public func removeSubTask(id: UUID, fromWorkspaceID workspaceID: UUID) {
        guard let idx = workspaces.firstIndex(where: { $0.id == workspaceID }) else { return }
        workspaces[idx].subTasks.removeAll { $0.id == id }
        save()
    }

    /// Pins a currently live window into the specified workspace (or creates a default workspace if none exists).
    public func pinLiveWindow(_ window: ManagedWindow, toWorkspaceID workspaceID: UUID? = nil) {
        if workspaces.isEmpty {
            workspaces.append(TaskWorkspace(name: "当前任务", symbolName: "star.fill", accentHex: "#5AC8FA", subTasks: []))
        }
        let targetIndex: Int
        if let targetID = workspaceID,
           let idx = workspaces.firstIndex(where: { $0.id == targetID }) {
            targetIndex = idx
        } else {
            targetIndex = 0
        }

        let titlePattern = window.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let sub = SubTaskItem(
            title: window.displayTitle,
            kind: .windowMatch,
            bundleIdentifier: window.bundleIdentifier,
            windowTitleContains: titlePattern.isEmpty ? nil : String(titlePattern.prefix(48)),
            targetPathOrURL: nil
        )

        // Avoid exact duplicates inside the same workspace.
        let exists = workspaces[targetIndex].subTasks.contains { existing in
            existing.bundleIdentifier == sub.bundleIdentifier &&
            existing.windowTitleContains == sub.windowTitleContains &&
            existing.title == sub.title
        }
        if !exists {
            workspaces[targetIndex].subTasks.append(sub)
            save()
        }
    }

    /// Finds the best live window matching a sub-task item.
    public static func matchLiveWindow(
        for subTask: SubTaskItem,
        in runningApps: [RunningAppGroup]
    ) -> ManagedWindow? {
        guard let bundleID = subTask.bundleIdentifier, !bundleID.isEmpty else {
            // Try matching by title fragment alone if no bundle ID specified
            if let pattern = subTask.windowTitleContains, !pattern.isEmpty {
                let lower = pattern.lowercased()
                for app in runningApps {
                    if let hit = app.windows.first(where: { $0.title.lowercased().contains(lower) }) {
                        return hit
                    }
                }
            }
            return nil
        }

        let matchingApps = runningApps.filter { $0.bundleIdentifier == bundleID }
        let candidateWindows = matchingApps.flatMap(\.windows)
        if candidateWindows.isEmpty { return nil }

        if let pattern = subTask.windowTitleContains?.trimmingCharacters(in: .whitespacesAndNewlines),
           !pattern.isEmpty {
            let lower = pattern.lowercased()
            if let exactTitle = candidateWindows.first(where: { $0.title.lowercased() == lower }) {
                return exactTitle
            }
            if let partial = candidateWindows.first(where: { $0.title.lowercased().contains(lower) }) {
                return partial
            }
        }

        // Fall back to main/first window of that app when kind == .appLaunch or no title filter was set
        if subTask.kind == .appLaunch || (subTask.windowTitleContains ?? "").isEmpty {
            return candidateWindows.first(where: \.isMain) ?? candidateWindows.first
        }
        return nil
    }

    private static func starterWorkspaces() -> [TaskWorkspace] {
        [
            TaskWorkspace(
                name: "文档与浏览",
                symbolName: "doc.text.fill",
                accentHex: "#4F8BFF",
                subTasks: [
                    SubTaskItem(title: "访达 (Finder)", kind: .appLaunch, bundleIdentifier: "com.apple.finder"),
                    SubTaskItem(title: "Safari 浏览器", kind: .appLaunch, bundleIdentifier: "com.apple.Safari"),
                    SubTaskItem(title: "备忘录", kind: .appLaunch, bundleIdentifier: "com.apple.Notes")
                ]
            ),
            TaskWorkspace(
                name: "开发与终端",
                symbolName: "terminal.fill",
                accentHex: "#34C759",
                subTasks: [
                    SubTaskItem(title: "终端 (Terminal)", kind: .appLaunch, bundleIdentifier: "com.apple.Terminal"),
                    SubTaskItem(title: "活动监视器", kind: .appLaunch, bundleIdentifier: "com.apple.ActivityMonitor")
                ]
            )
        ]
    }
}
