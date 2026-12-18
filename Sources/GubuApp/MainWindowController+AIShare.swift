import AppKit
import GubuCore
import GubuUI

// “Share with AI”: the window's switch, its menu commands and what the MCP
// tools read and do. Only the visible tab of each pane is shared, and none
// of the tools changes a file.

extension MainWindowController {
    static let shareWithAIItem = NSToolbarItem.Identifier("shareWithAI")

    var isSharingWithAI: Bool { AIShareService.shared.isSharing(self) }

    // MARK: - Commands

    @objc func toggleShareWithAI(_ sender: Any?) {
        let service = AIShareService.shared
        service.setSharing(!isSharingWithAI, for: self)
        guard let window else { return }
        if isSharingWithAI {
            HUDMessage.show(
                NSLocalizedString("Sharing with AI", comment: "HUD title when sharing with AI is turned on"),
                detail: NSLocalizedString("AI tools connected to Gubu see the visible tab of each pane and can steer them.", comment: "HUD detail when sharing with AI is turned on"),
                over: window
            )
        } else {
            HUDMessage.show(
                NSLocalizedString("Not Sharing with AI", comment: "HUD title when sharing with AI is turned off"),
                detail: NSLocalizedString("AI tools get nothing from this window.", comment: "HUD detail when sharing with AI is turned off"),
                over: window
            )
        }
    }

    @objc func copyClaudeCodeSetupCommand(_ sender: Any?) {
        AIShareService.shared.copySetupCommand()
        guard let window else { return }
        HUDMessage.show(
            NSLocalizedString("Setup Command Copied", comment: "HUD title after copying the Claude Code setup command"),
            detail: NSLocalizedString("Paste it into a terminal and press Return, then start Claude Code. Turn on Share with AI to let it see this window.", comment: "HUD detail after copying the Claude Code setup command"),
            over: window
        )
    }

    @objc func resetAIAccessToken(_ sender: Any?) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Make a new AI access token?", comment: "Alert title")
        alert.informativeText = NSLocalizedString("AI tools set up with the old token can no longer reach Gubu. Copy the setup command again and run it to connect Claude Code.", comment: "Alert text for a new AI access token")
        alert.addButton(withTitle: NSLocalizedString("New Token", comment: "Alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            MainActor.assumeIsolated {
                AIShareService.shared.resetToken()
            }
        }
    }

    // MARK: - Toolbar

    func makeShareWithAIItem() -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: Self.shareWithAIItem)
        item.label = NSLocalizedString("Share with AI", comment: "Toolbar item label")
        item.paletteLabel = item.label
        let button = NSButton(image: NSImage(), target: self, action: #selector(toggleShareWithAI(_:)))
        button.bezelStyle = .texturedRounded
        button.setButtonType(.pushOnPushOff)
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        item.view = button
        styleShareWithAIItem(item)
        NotificationCenter.default.addObserver(self, selector: #selector(aiShareDidChange(_:)), name: AIShareService.didChange, object: nil)
        return item
    }

    @objc private func aiShareDidChange(_ notification: Notification) {
        guard let item = window?.toolbar?.items.first(where: { $0.itemIdentifier == Self.shareWithAIItem }) else { return }
        styleShareWithAIItem(item)
    }

    /// Off: a plain sparkles button among the others. On: a lit button of
    /// its own with “AI” in the accent colour beside the symbol, so it shows
    /// at a glance.
    private func styleShareWithAIItem(_ item: NSToolbarItem) {
        guard let button = item.view as? NSButton else { return }
        let on = isSharingWithAI
        let service = AIShareService.shared
        button.state = on ? .on : .off
        let symbol = NSImage(systemSymbolName: "sparkles", accessibilityDescription: item.label)
        if on {
            button.image = symbol
            button.contentTintColor = .gubuAccent
            button.attributedTitle = NSAttributedString(
                string: NSLocalizedString("AI", comment: "Toolbar button title while sharing with AI is on"),
                attributes: [.foregroundColor: NSColor.gubuAccent, .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)]
            )
            button.imagePosition = .imageLeading
        } else {
            button.image = symbol
            button.contentTintColor = nil
            button.title = ""
            button.imagePosition = .imageOnly
        }
        button.setAccessibilityValue(on ? NSLocalizedString("on", comment: "Accessibility value of a switch") : NSLocalizedString("off", comment: "Accessibility value of a switch"))
        var tip = on
            ? NSLocalizedString("Sharing with AI: AI tools connected to Gubu see the folder and selection of the visible tab in each pane, and can open folders, select items and show files. They cannot change files here. Click to stop sharing.", comment: "Toolbar item tooltip")
            : NSLocalizedString("Share with AI: let AI tools such as Claude Code see the visible tab of each pane and steer them. Click to start sharing. Set up Claude Code with Window ▸ Copy Claude Code Setup Command.", comment: "Toolbar item tooltip")
        if case .failed(let reason) = service.state {
            tip += "\n" + String(format: NSLocalizedString("The AI connection could not start: %@", comment: "Toolbar tooltip addition; %@ is the error"), reason)
        }
        button.toolTip = tip
        item.toolTip = tip
    }

    // MARK: - What the tools read and do

    func performAICommand(_ command: GubuMCPCommand) -> MCPToolOutcome {
        switch command {
        case .getState:
            return .result(aiState())
        case .openFolder(let path, let pane):
            return aiOpenFolder(path, pane: pane)
        case .selectItems(let paths, let pane):
            return aiSelect(paths, pane: pane, preview: false)
        case .showInPreview(let path, let pane):
            return aiSelect([path], pane: pane, preview: true)
        case .revealItem(let path, let pane):
            return aiSelect([path], pane: pane, preview: false)
        case .refresh(let pane):
            let sides: [Int]
            if pane == .both {
                sides = isSinglePane ? [0] : [0, 1]
            } else {
                switch aiSide(pane) {
                case .success(let side): sides = [side]
                case .failure(let message): return .failure(message.text)
                }
            }
            for side in sides { aiTabs(side).activePane.model.reload() }
            return .result(["refreshed": .array(sides.map { .string(Self.aiSideName($0)) })])
        }
    }

    private struct AIMessage: Error { var text: String }

    private static func aiSideName(_ side: Int) -> String { side == 0 ? "left" : "right" }

    private func aiTabs(_ side: Int) -> BrowserTabsViewController { side == 0 ? leftTabs : rightTabs }

    private func aiSide(_ pane: MCPPane) -> Result<Int, AIMessage> {
        let side: Int
        switch pane {
        case .left, .both: side = 0
        case .right: side = 1
        case .active: side = activePaneIndex
        case .other: side = 1 - activePaneIndex
        }
        if side == 1, isSinglePane {
            return .failure(AIMessage(text: "The right pane is hidden: Gubu shows one pane. Use the left pane, or ask the user to show both panes (View ▸ Single Pane, ⌘\\)."))
        }
        return .success(side)
    }

    // MARK: State

    private func aiState() -> JSONValue {
        var panes: [String: JSONValue] = [:]
        for side in [0, 1] {
            panes[Self.aiSideName(side)] = side == 1 && isSinglePane
                ? ["visible": false]
                : aiPaneState(aiTabs(side))
        }
        return [
            "window": .string(window?.title ?? "Gubu"),
            "activePane": .string(Self.aiSideName(activePaneIndex)),
            "singlePane": .bool(isSinglePane),
            "panes": .object(panes)
        ]
    }

    private static let aiSelectionLimit = 500

    private func aiPaneState(_ tabs: BrowserTabsViewController) -> JSONValue {
        let pane = tabs.activePane
        let model = pane.model
        var state: [String: JSONValue] = [
            "visible": true,
            "title": .string(model.displayName),
            "itemCount": .int(Int64(model.displayItems.count)),
            "showsHiddenFiles": .bool(model.settings.showHidden)
        ]
        if model.isRemote {
            state["kind"] = "server"
            state["path"] = .string(model.directory.path)
        } else if model.isArchive {
            state["kind"] = "archive"
            state["pathInArchive"] = .string(model.directory.path)
        } else if model.isRecents {
            state["kind"] = "recents"
        } else if model.isSearchResults {
            state["kind"] = "searchResults"
        } else {
            state["kind"] = "folder"
            state["path"] = .string(model.directory.path)
        }
        if !model.searchQuery.isEmpty {
            state["filter"] = .string(model.searchQuery)
        }
        let selected = pane.selectedItems
        state["selectionCount"] = .int(Int64(selected.count))
        state["selection"] = .array(selected.prefix(Self.aiSelectionLimit).map(Self.aiItem))
        if selected.count > Self.aiSelectionLimit { state["selectionTruncated"] = true }
        if tabs.showsTerminal {
            state["bottomArea"] = "terminal"
        } else if tabs.isBottomAreaVisible {
            state["bottomArea"] = "preview"
            if let url = tabs.previewedURL { state["preview"] = .string(url.path) }
        } else {
            state["bottomArea"] = "closed"
        }
        return .object(state)
    }

    private static func aiItem(_ item: FileItem) -> JSONValue {
        let kind = item.isSymlink ? "link" : item.isPackage ? "package" : item.isDirectory ? "folder" : "file"
        var entry: [String: JSONValue] = [
            "path": .string(item.url.path),
            "name": .string(item.name),
            "kind": .string(kind)
        ]
        if let size = item.size, !item.isDirectory || item.isPackage { entry["size"] = .int(size) }
        return .object(entry)
    }

    // MARK: Steering

    /// The path with every link resolved, as realpath(3) gives it.
    private static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// The visible tab of a side if it shows a folder of this Mac; a new tab
    /// at `folder` otherwise (results, servers and archives cannot show one).
    private func aiLocalPane(_ side: Int, opening folder: URL) -> BrowserPaneViewController {
        let tabs = aiTabs(side)
        let model = tabs.activePane.model
        if model.isSearchResults || model.isRemote || model.isArchive {
            tabs.newTab(at: folder)
        }
        return tabs.activePane
    }

    private func aiOpenFolder(_ path: String, pane: MCPPane) -> MCPToolOutcome {
        let side: Int
        switch aiSide(pane) {
        case .success(let value): side = value
        case .failure(let message): return .failure(message.text)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            return .failure("There is nothing at \(path).")
        }
        guard isDirectory.boolValue else {
            return .failure("\(path) is a file, not a folder. Use reveal_item or show_in_preview for files.")
        }
        guard FileManager.default.isReadableFile(atPath: path) else {
            return .failure("Gubu may not read \(path) (no permission).")
        }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let target = aiLocalPane(side, opening: url)
        if target.model.directory.standardizedFileURL != url.standardizedFileURL {
            target.model.navigate(to: url)
        }
        return .result(["pane": .string(Self.aiSideName(side)), "path": .string(path)])
    }

    /// Selects items in one folder, opening it first if needed; with
    /// `preview`, also shows the (one) item in that side's preview area.
    private func aiSelect(_ paths: [String], pane: MCPPane, preview: Bool) -> MCPToolOutcome {
        var side: Int
        switch aiSide(pane) {
        case .success(let value): side = value
        case .failure(let message): return .failure(message.text)
        }
        let parents = Set(paths.map { ($0 as NSString).deletingLastPathComponent })
        guard parents.count == 1, let parentPath = parents.first else {
            return .failure("The paths are in different folders. A pane shows one folder: select items of one folder at a time.")
        }
        guard paths.allSatisfy({ $0 != "/" }) else {
            return .failure("/ has no folder around it to show it in.")
        }
        var urls: [URL] = []
        var missing: [String] = []
        for path in paths {
            if FileManager.default.fileExists(atPath: path) {
                // As the listing has it: a link to a folder is no folder.
                let isDirectory = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                urls.append(URL(fileURLWithPath: path, isDirectory: isDirectory))
            } else {
                missing.append(path)
            }
        }
        guard missing.isEmpty else {
            return .failure("Not found: \(missing.prefix(20).joined(separator: ", ")).")
        }
        // A terminal in front of the bottom area (perhaps the AI's own)
        // stays; the file is shown on the other side if that one has none.
        var note: String?
        if preview, aiTabs(side).showsTerminal {
            let other = 1 - side
            if !(other == 1 && isSinglePane), !aiTabs(other).showsTerminal {
                note = "The \(Self.aiSideName(side)) side shows a terminal below its pane, so the file is shown on the \(Self.aiSideName(other)) side."
                side = other
            }
        }
        // The listing names items by the folder's real path (/private/tmp,
        // not /tmp), so the selection does too.
        let parent = URL(fileURLWithPath: Self.realPath(parentPath), isDirectory: true)
        let target = aiLocalPane(side, opening: parent)
        let selection = urls.map { parent.appendingPathComponent($0.lastPathComponent, isDirectory: $0.hasDirectoryPath) }
        target.reveal(selection)
        if preview { aiTabs(side).showPreviewTab() }

        var result: [String: JSONValue] = [
            "pane": .string(Self.aiSideName(side)),
            "folder": .string(parentPath),
            "selected": .array(paths.map { .string($0) })
        ]
        if !target.model.settings.showHidden {
            let hidden = paths.filter { ($0 as NSString).lastPathComponent.hasPrefix(".") }
            if !hidden.isEmpty {
                result["notShown"] = .array(hidden.map { .string($0) })
                note = [note, "Hidden files are not shown in Gubu right now, so these cannot be selected."].compactMap { $0 }.joined(separator: " ")
            }
        }
        if preview { result["preview"] = .string(paths[0]) }
        if let note { result["note"] = .string(note) }
        return .result(.object(result))
    }
}
