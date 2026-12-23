#if DEBUG
import AppKit
import GubuCore
import GubuUI

/// Dev-only command channel for UI tests.
///
/// Enabled with `GUBU_TESTING=1`. Tests post a distributed notification
/// (`dev.gubu.test`) with a command and arguments, which lets them drive
/// the app without activating it, moving the cursor or using the menu bar.
/// A virtual display can host the windows, so a person keeps working on the
/// main display while tests run.
@MainActor
final class TestingBridge: NSObject {
    private weak var controller: MainWindowController?
    nonisolated(unsafe) private var observer: NSObjectProtocol?

    /// Plain strings extracted from the notification before hopping onto the
    /// main actor; distributed notifications may carry arbitrary property-list
    /// values, so everything else is ignored.
    private struct Payload: Sendable {
        var command: String
        var values: [String: String]
        var recursive: Bool
        var focusContent: Bool

        func value(_ key: String) -> String? {
            let value = values[key]?.trimmingCharacters(in: .whitespacesAndNewlines)
            return value?.isEmpty == false ? value : nil
        }
    }

    private static let allowedSelectors: Set<String> = [
        "openSelection:",
        "quickLook:",
        "showInfo:",
        "newFolder:",
        "newFile:",
        "paste:",
        "compressSelection:",
        "moveToTrash:",
        "copyToOtherPane:",
        "moveToOtherPane:",
        "showAdvancedSearch:",
        "goHome:",
        "refresh:",
        "searchHereFromMenu:",
        "searchRecursivelyFromMenu:",
        "searchContentsFromMenu:",
        "filterFromMenu:",
        "showShortcuts:",
        "showSettings:",
        "batchRenameSelection:",
        "undo:",
        "redo:",
        "connectToServer:",
        "renameSelection:",
        "compareFolders:",
        "extractToOtherPane:",
        "refreshGitStatus:",
        "stageGitSelection:",
        "unstageGitSelection:",
        "commitGitChanges:",
        "discardGitChanges:",
        "duplicateSelection:",
        "extractHere:",
        "addTerminal:",
        "invertSelection:",
        "renameSelection:",
        "newFile:",
        "find:",
        "deleteImmediately:",
        "useNextShortcutLayout:",
        "closeTab:",
        "showFavoritesHotlist:",
        "addFolderToFavorites:",
        "removeFolderFromFavorites:",
        "configureFavorites:"
    ]

    init(controller: MainWindowController) {
        self.controller = controller
        super.init()
        // A block observer keeps the entry point out of the Objective-C
        // selector machinery and makes the main-queue hop explicit.
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("dev.gubu.test"),
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let info = notification.userInfo
            var values: [String: String] = [:]
            for (key, value) in info ?? [:] {
                if let key = key as? String, let value = value as? String {
                    values[key] = value
                }
            }
            let payload = Payload(
                command: (values["command"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                values: values,
                recursive: info?["recursive"] as? Bool ?? true,
                focusContent: info?["focusContent"] as? Bool ?? false
            )
            MainActor.assumeIsolated {
                self?.handle(payload)
            }
        }
    }

    deinit {
        if let observer {
            DistributedNotificationCenter.default().removeObserver(observer)
        }
    }

    private static func flags(_ modifiers: ShortcutModifiers) -> NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains(.command) { flags.insert(.command) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.control) { flags.insert(.control) }
        return flags
    }

    private func handle(_ payload: Payload) {
        guard !payload.command.isEmpty, let controller else { return }
        ScriptedDialogAnswers.log("[bridge] \(payload.command) \(payload.values.filter { $0.key != "command" && $0.key != "password" })")

        switch payload.command {
        case "invoke":
            guard let name = payload.value("selector"),
                  Self.allowedSelectors.contains(name) else { return }
            _ = controller.testInvoke(name)

        case "shortcutPreset":
            controller.testSetShortcutPreset(payload.value("name") ?? "")

        case "postKey":
            // As `menuKey`, with the key code, through the event queue.
            controller.testPostKey(
                payload.value("key") ?? "", code: UInt16(payload.value("code") ?? "") ?? 0,
                modifiers: ShortcutModifiers(rawValue: Int(payload.value("modifiers") ?? "") ?? 0)
            )

        case "focus":
            // `part`: list, sidebar, preview, nothing; empty only answers.
            ScriptedDialogAnswers.log("[focus] " + controller.testFocus(payload.value("part") ?? ""))

        case "layout":
            // The shortcut layout in use and the saved ones; `clear`
            // deletes those first.
            ScriptedDialogAnswers.log("[savedLayouts] " + controller.testShortcutsEditor.testLayouts(clear: payload.value("clear") != nil))

        case "recordKey":
            // Records a key for the command `id` in the shortcut editor's
            // own window: `key` typed with the key `code`. `conflict` is
            // the button for a key already in use (0 takes it, 1 cancels).
            let flags = Self.flags(ShortcutModifiers(rawValue: Int(payload.value("modifiers") ?? "") ?? 0))
            let values = payload.values
            // From a timer, not from here: the window runs a loop of its own.
            RunLoop.main.add(Timer(timeInterval: 0, repeats: false) { _ in
                MainActor.assumeIsolated {
                    let answer = controller.testShortcutsEditor.testRecord(
                        id: values["id"] ?? "", slot: Int(values["slot"] ?? "") ?? 0, key: values["key"] ?? "",
                        code: UInt16(values["code"] ?? "") ?? 0, flags: flags, conflictButton: Int(values["conflict"] ?? "") ?? 0,
                        showing: values["showing"] ?? "", copyName: values["copyName"] ?? "",
                        confirm: values["confirm"] == "1"
                    )
                    ScriptedDialogAnswers.log("[recordKey] \(answer)")
                }
            }, forMode: .common)

        case "menuKey":
            // `key` as a menu item spells it; `modifiers` as the sum of
            // command 1, shift 2, option 4, control 8.
            guard let key = payload.value("key") else { return }
            let handled = controller.testPressMenuKey(key, modifiers: ShortcutModifiers(rawValue: Int(payload.value("modifiers") ?? "") ?? 0))
            ScriptedDialogAnswers.log("[menuKey] \(handled)")

        case "palette":
            // Opens the command palette, types `query` and, with `run`,
            // presses Return. Answers with what it lists.
            let palette = controller.testCommandPalette
            if !palette.isShown { controller.showCommandPalette(nil) }
            palette.testType(payload.values["query"] ?? "")
            let names = palette.testShownNames.prefix(5).joined(separator: " | ")
            if payload.value("run") != nil { palette.testRun() }
            ScriptedDialogAnswers.log("[palette] \(names)")

        case "snapshot":
            // Writes the main window's content as a PNG, to look at a
            // change without bringing the test app forward.
            // `window: palette` takes the command palette instead,
            // `window: sidebar` the sidebar alone.
            let content: NSView?
            switch payload.value("window") {
            case "palette": content = controller.testCommandPalette.testContentView
            case "sidebar": content = controller.testSidebar.view
            case "favorites": content = controller.testFavoritesEditor?.window?.contentView
            case "keyboard": content = controller.testShortcutsEditor.view
            case "welcome": content = controller.testWelcome.window?.contentView?.superview
            default: content = controller.window?.contentView
            }
            guard let path = payload.value("path"), let view = content,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            ScriptedDialogAnswers.log("[snapshot] \(path)")

        case "openFromOutside":
            // As Open With ▸ Gubu in Finder; `paths` is separated by "|".
            let urls = (payload.value("paths") ?? "").split(separator: "|").map { URL(fileURLWithPath: String($0)) }
            NSApp.delegate?.application?(NSApp, open: urls)

        case "navigate":
            guard let path = payload.value("path") else { return }
            controller.testNavigate(to: URL(fileURLWithPath: path, isDirectory: true))

        case "theme":
            guard let id = payload.value("id") else { return }
            controller.testSetTheme(id)

        case "newTab":
            guard let path = payload.value("path") else { return }
            controller.testNewTab(at: URL(fileURLWithPath: path, isDirectory: true))

        case "search":
            guard let path = payload.value("root") else { return }
            controller.testOpenAdvancedSearch(
                root: URL(fileURLWithPath: path, isDirectory: true),
                recursive: payload.recursive,
                focusContent: payload.focusContent
            )

        case "selectTab":
            guard let raw = payload.value("index"), let index = Int(raw) else { return }
            controller.testSelectTab(index)

        case "remote":
            guard let protoRaw = payload.value("proto"),
                  let proto = RemoteProtocol(rawValue: protoRaw),
                  let host = payload.value("host") else { return }
            let port = payload.value("port").flatMap(Int.init) ?? proto.defaultPort
            let connection = RemoteConnection(
                proto: proto,
                host: host,
                port: port,
                username: payload.value("user") ?? "",
                password: payload.value("password") ?? "",
                identityFile: payload.value("key"),
                path: payload.value("path") ?? "/"
            )
            controller.testOpenRemote(connection)

        case "select":
            // Replaces the active pane's selection with the items matching
            // a pattern such as `a.txt` or `*.txt; Photos`.
            guard let pattern = payload.value("pattern") else { return }
            controller.testSelect(pattern)

        case "sidebarDrop":
            // Drops `paths` (one per line) on the sidebar row of `folder`,
            // with ⌥ when `option` and ⌘ when `commandKey` is given.
            guard let folder = payload.value("folder"), let paths = payload.value("paths") else { return }
            var modifiers: NSEvent.ModifierFlags = []
            if payload.value("option") != nil { modifiers.insert(.option) }
            if payload.value("commandKey") != nil { modifiers.insert(.command) }
            let urls = paths.split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
            let dropped = controller.testSidebarDrop(urls, onFolder: URL(fileURLWithPath: folder, isDirectory: true), modifiers: modifiers)
            ScriptedDialogAnswers.log("[sidebarDrop] \(dropped)")

        case "sidebar":
            // With `toggle`, opens or closes that section as a click on its
            // title does. Answers with every section's state.
            // With `hide` or `show`, hides or shows that section as its
            // item in the right-click menu does.
            // With `favorite`, whether the row of that title is one.
            if let title = payload.value("favorite") {
                return ScriptedDialogAnswers.log("[sidebar] favorite=\(controller.testSidebar.testIsFavorite(title))")
            }
            if let key = payload.value("toggle") { controller.testSidebar.testToggleSection(key) }
            if let key = payload.value("hide") { controller.testSidebar.testSetSection(key, shown: false) }
            if let key = payload.value("show") { controller.testSidebar.testSetSection(key, shown: true) }
            ScriptedDialogAnswers.log("[sidebar] " + controller.testSidebar.testSectionStates)

        case "menuKeys":
            // Types `keys` into the ⌃D menu, or with `locations` the ⌥F1
            // one; answers with what is lit and chosen.
            controller.testMenuKeys = payload.value("keys")
            if payload.value("locations") != nil { controller.showLocationsMenuLeft(nil) } else { controller.showFavoritesHotlist(nil) }

        case "favoritesEditor":
            // Does in the open Configure Favorites sheet what `do` names,
            // with `value`; answers with its list.
            guard let editor = controller.testFavoritesEditor else { return ScriptedDialogAnswers.log("[favoritesEditor] none") }
            ScriptedDialogAnswers.log("[favoritesEditor] " + editor.testRun(payload.value("do") ?? "", payload.value("value") ?? ""))

        case "recents":
            // Clicks Recents in the sidebar; "[recents] n" follows once the
            // list is there.
            if !controller.testSidebar.testSelectRecents() { ScriptedDialogAnswers.log("[recents] hidden") }

        case "activatePane":
            guard let raw = payload.value("index"), let index = Int(raw), index == 0 || index == 1 else { return }
            controller.testActivatePane(index)

        case "answers":
            // Answers for the next questions of file operations, in order,
            // comma-separated (see ScriptedDialogAnswers).
            ScriptedDialogAnswers.pending = (payload.values["list"] ?? "")
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }

        case "sort":
            // Sorts the active pane: key is name, kind, size, modified, created or added.
            guard let key = payload.value("key").flatMap(SortKey.init(rawValue:)) else { return }
            controller.activePane.model.applySort(key, ascending: payload.value("ascending").map { $0 == "true" })

        case "filter":
            controller.activePane.model.searchQuery = payload.values["query"] ?? ""

        case "report":
            // What both panes show, as one line of JSON; `id` comes back so
            // the test knows which question this answers.
            func pane(_ pane: BrowserPaneViewController) -> [String: Any] {
                let shown = pane.model.displayItems
                return [
                    "directory": pane.model.directory.path,
                    "loading": pane.model.isLoading,
                    "count": shown.count,
                    "total": pane.model.items.count,
                    "first": shown.prefix(40).map(\.name),
                    "last": shown.suffix(3).map(\.name),
                    "selected": pane.selectedItems.prefix(200).map(\.name),
                    "cursor": pane.testCursorName,
                    "sort": pane.model.settings.sort.key.rawValue,
                    "ascending": pane.model.settings.sort.ascending,
                    "filter": pane.model.searchQuery
                ]
            }
            let report: [String: Any] = [
                "id": payload.value("id") ?? "",
                "active": pane(controller.activePane),
                "other": pane(controller.otherPane),
                "tabs": controller.activeTabs.tabStates().count,
                "openTabs": controller.activeTabs.panes.count,
                "otherOpenTabs": controller.testOtherTabCount
            ]
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]) {
                ScriptedDialogAnswers.log("[report] " + String(decoding: data, as: UTF8.self))
            }

        case "previewColor":
            // The color of the first character the active side's preview
            // shows, to see the syntax colors follow the theme.
            ScriptedDialogAnswers.log("[previewColor] \(controller.activeTabs.testPreviewTextColor())")

        case "previewTabButton":
            // What a click on Open in Window in the Preview tab lands on.
            ScriptedDialogAnswers.log("[previewTabButton] \(controller.activeTabs.testPreviewTabButtonHit())")

        case "junctionHits":
            // What a press on the line between the panes lands on.
            ScriptedDialogAnswers.log("[junctionHits] \(controller.testJunctionHits())")

        case "terminalType":
            controller.activeTabs.terminals.last?.testType(payload.values["text"] ?? "")

        case "closeTerminals":
            controller.activeTabs.testCloseTerminals()

        case "previewState":
            // What the active side's preview area shows (Quick Look or not)
            // and whether the keyboard stayed in the list.
            ScriptedDialogAnswers.log("[previewState] \(controller.activeTabs.testPreviewState())")

        case "middleDrag":
            // Drags with the middle mouse button in the active pane, `by`
            // points up the screen; answers with that distance if the view
            // scrolled as far as the pointer went.
            let distance = payload.value("by").flatMap(Double.init) ?? 0
            controller.activePane.testMiddleDrag(by: CGFloat(distance)) { moved, dragged in
                if dragged != 0, abs(moved - dragged) < 1 {
                    ScriptedDialogAnswers.log(String(format: "[middleDrag] %.0f", distance))
                } else {
                    ScriptedDialogAnswers.log(String(format: "[middleDrag] scrolled %.1f, dragged %.1f", moved, dragged))
                }
            }

        case "iconSize":
            // Shows the active pane as icons (`mode: list` back as a list),
            // sets the global icon size if `size` is given, and answers with
            // the size, the laid-out tile and whether the selection is in view.
            let pane = controller.activePane
            if let mode = payload.value("mode") { pane.model.settings.mode = mode == "list" ? .list : .icon }
            if let size = payload.value("size").flatMap(Double.init) { IconSizeStore.shared.set(size) }
            let layout = pane.testIconLayout
            ScriptedDialogAnswers.log(String(format: "[iconSize] size=%.0f tile=%.0fx%.0f selectionVisible=%@",
                                             IconSizeStore.shared.current, layout.tile.width, layout.tile.height,
                                             layout.selectionVisible ? "yes" : "no"))

        case "renameColor":
            // Renames the active pane's selected item in place, ends it as
            // `end` says (escape, return, click), and answers whether the
            // name is then drawn in the color of an unselected row.
            guard let result = controller.activePane.testRenameColor(end: payload.value("end") ?? "click") else {
                ScriptedDialogAnswers.log("[renameColor] none")
                return
            }
            // Compared as drawn in the light appearance, where white text on
            // an unselected row cannot be seen.
            func light(_ color: NSColor?) -> [CGFloat]? {
                var components: [CGFloat]?
                NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
                    guard let rgb = color?.usingColorSpace(.sRGB) else { return }
                    components = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent]
                        .map { ($0 * 255).rounded() }
                }
                return components
            }
            let shown = light(result.shown)
            let verdict = shown != nil && shown == light(result.expected) ? "ok" : "wrong"
            ScriptedDialogAnswers.log("[renameColor] \(verdict) \(result.shown.map { String(describing: $0) } ?? "none") \(shown ?? [])")

        case "searchBar":
            // `click: magnifier` or `click: advanced` clicks that control of
            // the active pane; `width` fits the link to a pane that wide;
            // `closeAdvanced` closes the Advanced Search window. Answers with
            // the bar's state and whether Advanced Search is open.
            let pane = controller.activePane
            switch payload.value("click") {
            case "magnifier": pane.testClickMagnifier()
            case "advanced": pane.testClickAdvancedSearchLink()
            default: break
            }
            if payload.value("closeAdvanced") != nil { controller.testCloseAdvancedSearch() }
            let width = payload.value("width").flatMap(Double.init).map { CGFloat($0) }
            let advanced = controller.testAdvancedSearchShown ? "yes" : "no"
            ScriptedDialogAnswers.log("[searchBar] \(pane.testSearchBarState(paneWidth: width)) advanced=\(advanced)")

        case "openWithKeys":
            // Opens with keys held (`keys`: command, option or both), the
            // way `place` does it: `doubleClick` on the selected row,
            // `returnKey` for the focused item, `back`, `forward`, `up`,
            // `crumb` or `sidebar` with `path`.
            let destination = OpenDestination.from(
                command: ["command", "both"].contains(payload.value("keys") ?? ""),
                option: ["option", "both"].contains(payload.value("keys") ?? ""),
                rules: OpenKeyRulesStore.shared.current
            )
            let pane = controller.activePane
            let path = payload.value("path").map { URL(fileURLWithPath: $0, isDirectory: true) }
            switch payload.value("place") {
            case "doubleClick": pane.testDoubleClickSelectedRow(in: destination)
            case "returnKey": pane.testPressReturn(in: destination)
            case "back": pane.goBack(in: destination)
            case "forward": pane.goForward(in: destination)
            case "up": pane.goUp(in: destination)
            case "crumb": if let path { pane.openPathFolder(path, in: destination) }
            case "sidebar": if let path { controller.testSidebar.testClickLocation(path, in: destination) }
            default: break
            }
            ScriptedDialogAnswers.log("[openWithKeys] \(destination.rawValue)")

        case "welcome":
            // Opens the welcome window with `open`, presses the button or
            // card named `press`, and answers with what the page says.
            if payload.value("open") != nil { controller.showWelcome(nil) }
            ScriptedDialogAnswers.log("[welcome] " + controller.testWelcome.testRun(press: payload.value("press")))

        case "selectionStyle":
            SelectionStyle.setCurrent(SelectionStyle(rawValue: payload.value("name") ?? "") ?? .finder)

        case "numberKeysUse":
            NumberKeys.setUse(NumberKeys.Use(rawValue: payload.value("name") ?? "") ?? .functionKeys)

        case "numberKey":
            let with = ShortcutModifiers(rawValue: Int(payload.value("modifiers") ?? "") ?? 0)
            let ran = controller.testNumberKey(code: UInt16(payload.value("code") ?? "") ?? 0, characters: payload.values["characters"] ?? "", modifiers: with)
            ScriptedDialogAnswers.log("[numberKey] \(ran)" + (controller.testEditedText.map { " editing=\($0)" } ?? ""))

        case "editedText":
            ScriptedDialogAnswers.log("[editedText] \(controller.testEditedText ?? "-")")

        case "listKey":
            // `code` is the key code; `modifiers` as for `menuKey`.
            let pressed = ShortcutModifiers(rawValue: Int(payload.value("modifiers") ?? "") ?? 0)
            controller.activePane.testListKey(
                code: UInt16(payload.value("code") ?? "") ?? 0, characters: payload.values["characters"] ?? "",
                modifiers: Self.flags(pressed)
            )

        case "listFrame":
            // Draws a selection frame from below the last file to `name`.
            ScriptedDialogAnswers.log("[listFrame] \(controller.activePane.testDrawFrame(to: payload.value("name") ?? ""))")

        case "listClick":
            // A click on `name`; with `right`, the right button, and with
            // `to`, dragged on to that file.
            let held = ShortcutModifiers(rawValue: Int(payload.value("modifiers") ?? "") ?? 0)
            let clicked = controller.activePane.testListClick(
                payload.value("name") ?? "", right: payload.value("right") != nil, to: payload.value("to"), modifiers: Self.flags(held)
            )
            ScriptedDialogAnswers.log("[listClick] \(clicked)")

        case "contextTargets":
            ScriptedDialogAnswers.log("[contextTargets] " + controller.activePane.testContextMenuTargets(on: payload.value("name")).joined(separator: ","))

        case "contextMenu":
            // The items of the active pane's context menu for its selection.
            ScriptedDialogAnswers.log("[contextMenu] " + controller.activePane.testContextMenuTitles().joined(separator: "|"))

        case "infoTargets":
            // What Get Info and Copy Path would act on in the active pane.
            let names = controller.activePane.selectionOrFolderURLs.map(\.lastPathComponent).joined(separator: ",")
            ScriptedDialogAnswers.log("[infoTargets] \(names)")

        case "openKeyRule":
            // Sets where `key` (command, option or both) opens a folder, as
            // the pop-up in the settings does; `to` is a destination's name.
            if let key = payload.value("key").flatMap(OpenKeyRulesStore.Key.init(rawValue:)),
               let destination = payload.value("to").flatMap(OpenDestination.init(rawValue:)) {
                OpenKeyRulesStore.shared.set(destination, for: key)
            }
            let rules = OpenKeyRulesStore.shared.current
            ScriptedDialogAnswers.log("[openKeyRule] command=\(rules.command.rawValue) option=\(rules.option.rawValue) both=\(rules.both.rawValue)")

        case "merge":
            let side: FileComparison.Side = payload.value("side") == "right" ? .right : .left
            let state = controller.testMerge(payload.value("action") ?? "", left: payload.value("left"), right: payload.value("right"),
                                             index: Int(payload.value("index") ?? "") ?? 0, side: side)
            if let data = try? JSONSerialization.data(withJSONObject: state, options: [.sortedKeys]) {
                ScriptedDialogAnswers.log("[merge] " + String(decoding: data, as: UTF8.self))
            }

        case "quit":
            NSApp.terminate(nil)

        default:
            break
        }
    }
}

#endif
