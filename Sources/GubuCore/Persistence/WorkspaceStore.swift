import Foundation

/// A named set of tabs on both sides that the user saved and can open again.
public struct Workspace: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var leftTabs: [PaneState]
    public var rightTabs: [PaneState]
    public var leftActiveTab: Int
    public var rightActiveTab: Int
    public var activePane: Int

    public init(
        id: UUID = UUID(),
        name: String,
        leftTabs: [PaneState],
        rightTabs: [PaneState],
        leftActiveTab: Int = 0,
        rightActiveTab: Int = 0,
        activePane: Int = 0
    ) {
        self.id = id
        self.name = name
        self.leftTabs = leftTabs
        self.rightTabs = rightTabs
        self.leftActiveTab = leftActiveTab
        self.rightActiveTab = rightActiveTab
        self.activePane = activePane
    }

    /// The folders of all tabs, left side first, for a tooltip.
    public var summary: String {
        let names = { (tabs: [PaneState]) in
            tabs.map { ($0.path as NSString).abbreviatingWithTildeInPath }.joined(separator: ", ")
        }
        return names(leftTabs) + "  |  " + names(rightTabs)
    }

    /// Whether both hold the same folders in the same tabs, whatever their
    /// names, histories and view settings.
    public func hasSameTabs(as other: Workspace) -> Bool {
        leftTabs.map(\.path) == other.leftTabs.map(\.path)
            && rightTabs.map(\.path) == other.rightTabs.map(\.path)
    }

    /// A name made of the folders in the active tab of each side, such as
    /// "Aurora + Photos", for tabs that have no name yet.
    public var suggestedName: String {
        func folder(_ tabs: [PaneState], _ active: Int) -> String? {
            guard !tabs.isEmpty else { return nil }
            let path = tabs[min(max(active, 0), tabs.count - 1)].path
            let name = (path as NSString).lastPathComponent
            return name.isEmpty || name == "/" ? path : name
        }
        let names = [folder(leftTabs, leftActiveTab), folder(rightTabs, rightActiveTab)].compactMap { $0 }
        var unique: [String] = []
        for name in names where !unique.contains(name) { unique.append(name) }
        return unique.joined(separator: " + ")
    }
}

extension AppPaths {
    public static var workspacesFile: URL {
        supportDirectory.appendingPathComponent("workspaces.json")
    }
}

/// Persists the user's workspaces as JSON, in the order the user keeps them.
public final class WorkspaceStore: @unchecked Sendable {
    private let fileURL: URL
    private let queue = DispatchQueue(label: "dev.gubu.workspaces")

    public init(fileURL: URL = AppPaths.workspacesFile) {
        self.fileURL = fileURL
    }

    public func load() -> [Workspace] {
        queue.sync {
            guard let data = try? Data(contentsOf: fileURL),
                  let list = try? JSONDecoder().decode([Workspace].self, from: data) else { return [] }
            return list
        }
    }

    public func save(_ workspaces: [Workspace]) {
        queue.sync {
            do {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                try encoder.encode(workspaces).write(to: fileURL, options: .atomic)
            } catch {
                NSLog("Gubu: failed to save workspaces — \(error.localizedDescription)")
            }
        }
        NotificationCenter.default.post(name: .gubuWorkspacesDidChange, object: nil)
    }

    /// Adds a workspace, or replaces the tabs of the one with the same name.
    @discardableResult
    public func add(_ workspace: Workspace) -> Workspace {
        var list = load()
        if let index = list.firstIndex(where: { $0.name.caseInsensitiveCompare(workspace.name) == .orderedSame }) {
            var replaced = workspace
            replaced.id = list[index].id
            replaced.name = list[index].name
            list[index] = replaced
            save(list)
            return replaced
        }
        list.append(workspace)
        save(list)
        return workspace
    }

    /// Puts the tabs of `tabs` into the workspace `id`, keeping its name.
    public func update(_ id: UUID, with tabs: Workspace) {
        var list = load()
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        var updated = tabs
        updated.id = id
        updated.name = list[index].name
        list[index] = updated
        save(list)
    }

    public func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var list = load()
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        list[index].name = trimmed
        save(list)
    }

    public func delete(_ id: UUID) {
        save(load().filter { $0.id != id })
    }

    /// Moves the workspace at `from` to the gap `to` (counted before the move).
    public func move(from: Int, to: Int) {
        var list = load()
        guard from >= 0, from < list.count, to >= 0, to <= list.count else { return }
        let item = list.remove(at: from)
        list.insert(item, at: to > from ? to - 1 : to)
        save(list)
    }
}

extension Notification.Name {
    public static let gubuWorkspacesDidChange = Notification.Name("GubuWorkspacesDidChange")
}

/// Finding a folder to show when a saved one is gone.
public enum FolderFallback {
    /// `path` when it is a folder, otherwise its nearest parent that is one,
    /// otherwise the home folder. An ejected drive's tab lands in /Volumes'
    /// parent chain only if nothing closer exists, so it goes home instead.
    public static func existingFolder(for path: String, home: String = NSHomeDirectory(), fileManager: FileManager = .default) -> String {
        var candidate = (path as NSString).standardizingPath
        var isDirectory: ObjCBool = false
        while !candidate.isEmpty {
            if candidate == "/Volumes" || candidate == "/" { break }
            if fileManager.fileExists(atPath: candidate, isDirectory: &isDirectory), isDirectory.boolValue {
                return candidate
            }
            let parent = (candidate as NSString).deletingLastPathComponent
            if parent == candidate { break }
            candidate = parent
        }
        if path == "/" { return "/" }
        return home
    }
}
