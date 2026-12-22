import AppKit
import GubuCore
import GubuUI

/// Builds the application menu bar.
///
/// The menu mirrors the command set the browser exposes; every item routes to
/// the same selectors the toolbar and keyboard use.
@MainActor
public enum MenuBuilder {

    public static func build(target: AnyObject) -> NSMenu {
        let mainMenu = NSMenu()

        mainMenu.addItem(applicationMenuItem(target: target))
        mainMenu.addItem(fileMenuItem(target: target))
        mainMenu.addItem(editMenuItem(target: target))
        mainMenu.addItem(viewMenuItem(target: target))
        mainMenu.addItem(goMenuItem(target: target))
        mainMenu.addItem(gitMenuItem(target: target))
        mainMenu.addItem(windowMenuItem(target: target))
        mainMenu.addItem(helpMenuItem(target: target))

        return mainMenu
    }

    // MARK: - Menus

    private static func applicationMenuItem(target: AnyObject) -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "Gubu")

        menu.addItem(makeItem(NSLocalizedString("About Gubu", comment: "App menu item"), #selector(MainWindowController.showAbout(_:)), "", [], target))
        menu.addItem(.separator())
        menu.addItem(makeItem(NSLocalizedString("Settings…", comment: "App menu item"), #selector(MainWindowController.showSettings(_:)), ",", [.command], target))
        let nextLayout = makeItem(NSLocalizedString("Next Shortcut Layout", comment: "App menu item"), #selector(MainWindowController.useNextShortcutLayout(_:)), "l", [.command, .option, .control], target)
        nextLayout.toolTip = NSLocalizedString("Switch to the next keyboard shortcut layout, for example when another keyboard is plugged in. Its own key is the same in every layout.", comment: "App menu item tooltip")
        menu.addItem(nextLayout)
        menu.addItem(.separator())

        let servicesItem = NSMenuItem(title: NSLocalizedString("Services", comment: "App menu item"), action: nil, keyEquivalent: "")
        let services = NSMenu(title: NSLocalizedString("Services", comment: "App submenu title"))
        servicesItem.submenu = services
        menu.addItem(servicesItem)
        NSApp.servicesMenu = services

        menu.addItem(.separator())
        menu.addItem(withTitle: NSLocalizedString("Hide Gubu", comment: "App menu item"), action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = menu.addItem(withTitle: NSLocalizedString("Hide Others", comment: "App menu item"), action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(withTitle: NSLocalizedString("Show All", comment: "App menu item"), action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: NSLocalizedString("Quit Gubu", comment: "App menu item"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        item.submenu = menu
        return item
    }

    private static func fileMenuItem(target: AnyObject) -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: NSLocalizedString("File", comment: "Menu bar title"))

        menu.addItem(makeItem(NSLocalizedString("New Tab", comment: "File menu item"), #selector(MainWindowController.newTab(_:)), "t", [.command], target))
        menu.addItem(makeItem(NSLocalizedString("Open in New Tab in Other Pane", comment: "File menu item"), #selector(MainWindowController.openInNewTabInOtherPane(_:)), "t", [.command, .option], target))
        menu.addItem(makeItem(NSLocalizedString("Close Tab", comment: "File menu item"), #selector(MainWindowController.closeTab(_:)), "w", [.command], target))
        menu.addItem(.separator())
        menu.addItem(makeItem(NSLocalizedString("New Folder", comment: "File menu item"), #selector(MainWindowController.newFolder(_:)), "n", [.command, .shift], target))
        menu.addItem(makeItem(NSLocalizedString("New File", comment: "File menu item"), #selector(MainWindowController.newFile(_:)), "n", [.command, .option], target))
        menu.addItem(makeItem(NSLocalizedString("Rename…", comment: "File menu item"), #selector(MainWindowController.renameSelection(_:)), "\r", [], target))
        menu.addItem(makeItem(NSLocalizedString("New Folder with Selection", comment: "File menu item"), #selector(MainWindowController.newFolderWithSelection(_:)), "n", [.command, .control], target))
        menu.addItem(makeItem(NSLocalizedString("Make Alias", comment: "File menu item"), #selector(MainWindowController.makeAlias(_:)), "a", [.command, .control], target))
        menu.addItem(makeItem(NSLocalizedString("Duplicate", comment: "File menu item"), #selector(MainWindowController.duplicateSelection(_:)), "d", [.command], target))
        menu.addItem(makeItem(NSLocalizedString("Batch Rename…", comment: "File menu item"), #selector(MainWindowController.batchRenameSelection(_:)), "r", [.command, .option], target))
        menu.addItem(makeItem(NSLocalizedString("Compress", comment: "File menu item"), #selector(MainWindowController.compressSelection(_:)), "", [], target))
        menu.addItem(.separator())
        menu.addItem(makeItem(NSLocalizedString("Open", comment: "File menu item"), #selector(MainWindowController.openSelection(_:)), "o", [.command], target))
        menu.addItem(makeItem(NSLocalizedString("Edit", comment: "File menu item"), #selector(MainWindowController.editSelection(_:)), "e", [.command], target))
        menu.addItem(makeItem(NSLocalizedString("Open Archive…", comment: "File menu item"), #selector(MainWindowController.openArchive(_:)), "o", [.command, .option], target))
        let openWithItem = NSMenuItem(title: NSLocalizedString("Open With", comment: "File menu item"), action: nil, keyEquivalent: "")
        let openWithMenu = NSMenu(title: NSLocalizedString("Open With", comment: "File submenu title"))
        openWithMenu.identifier = NSUserInterfaceItemIdentifier("openWith")
        openWithMenu.delegate = target as? NSMenuDelegate
        openWithItem.submenu = openWithMenu
        menu.addItem(openWithItem)
        let shareItem = makeItem(NSLocalizedString("Share…", comment: "File menu item"), #selector(MainWindowController.shareSelection(_:)), "", [], target)
        shareItem.toolTip = NSLocalizedString("Send the selected files with AirDrop, Mail, Messages and the other services of this Mac", comment: "File menu item tooltip")
        menu.addItem(shareItem)
        menu.addItem(makeItem(NSLocalizedString("Get Info", comment: "File menu item"), #selector(MainWindowController.showInfo(_:)), "i", [.command], target))
        menu.addItem(makeItem(NSLocalizedString("Calculate Folder Size", comment: "File menu item"), #selector(MainWindowController.calculateFolderSizes(_:)), "s", [.command, .shift], target))
        menu.addItem(makeItem(NSLocalizedString("Quick Look", comment: "File menu item"), #selector(MainWindowController.quickLook(_:)), "y", [.command], target))
        let viewFileItem = makeItem(NSLocalizedString("View as Text", comment: "File menu item"), #selector(MainWindowController.viewFile(_:)), "y", [.command, .option], target)
        viewFileItem.toolTip = NSLocalizedString("Open the selected file in the text viewer, with line numbers and a formatted Markdown view", comment: "File menu item tooltip")
        menu.addItem(viewFileItem)
        menu.addItem(.separator())
        menu.addItem(makeItem(NSLocalizedString("Copy to Other Pane", comment: "File menu item"), #selector(MainWindowController.copyToOtherPane(_:)), "c", [.command, .control], target))
        menu.addItem(makeItem(NSLocalizedString("Move to Other Pane", comment: "File menu item"), #selector(MainWindowController.moveToOtherPane(_:)), "m", [.command, .control], target))
        let queueItem = makeItem(NSLocalizedString("Copy and Move One After Another", comment: "File menu item; a checkmark shows it is on"), #selector(MainWindowController.toggleTransferQueue(_:)), "", [], target)
        queueItem.toolTip = NSLocalizedString("Off: every copy or move starts at once. On: they wait in one queue for both panes and run one at a time.", comment: "Settings tooltip")
        menu.addItem(queueItem)
        menu.addItem(makeItem(NSLocalizedString("Compare Folders…", comment: "File menu item"), #selector(MainWindowController.compareFolders(_:)), "b", [.command, .shift], target))
        let compareFilesItem = makeItem(NSLocalizedString("Compare Files…", comment: "File menu item"), #selector(MainWindowController.compareFiles(_:)), "c", [.command, .option, .shift], target)
        compareFilesItem.toolTip = NSLocalizedString("Compare two selected files line by line: two files in one pane, or one file in each pane", comment: "File menu item tooltip")
        menu.addItem(compareFilesItem)
        let saveComparisonItem = makeItem(NSLocalizedString("Save Compared File", comment: "File menu item"), #selector(MainWindowController.saveComparison(_:)), "s", [.command], target)
        saveComparisonItem.toolTip = NSLocalizedString("Save the blocks copied into the compared file that has the keyboard", comment: "File menu item tooltip")
        menu.addItem(saveComparisonItem)
        menu.addItem(TagsMenu.makeItem())
        let extractMenu = NSMenu(title: NSLocalizedString("Extract", comment: "File menu item"))
        extractMenu.addItem(makeItem(NSLocalizedString("Extract Here", comment: "File menu item"), #selector(MainWindowController.extractHere(_:)), "", [], target))
        extractMenu.addItem(makeItem(NSLocalizedString("Extract To…", comment: "File menu item"), #selector(MainWindowController.extractTo(_:)), "", [], target))
        extractMenu.addItem(makeItem(NSLocalizedString("Extract to Other Pane", comment: "File menu item"), #selector(MainWindowController.extractToOtherPane(_:)), "e", [.command, .option], target))
        extractMenu.addItem(makeItem(NSLocalizedString("Extract to Other Pane As…", comment: "File menu item"), #selector(MainWindowController.extractToOtherPaneAs(_:)), "", [], target))
        let extractItem = NSMenuItem(title: NSLocalizedString("Extract", comment: "File menu item"), action: nil, keyEquivalent: "")
        extractItem.submenu = extractMenu
        menu.addItem(extractItem)
        menu.addItem(.separator())
        menu.addItem(makeItem(NSLocalizedString("Move to Trash", comment: "File menu item"), #selector(MainWindowController.moveToTrash(_:)), String(UnicodeScalar(NSBackspaceCharacter)!), [.command], target))
        let deleteNow = makeItem(NSLocalizedString("Delete Immediately…", comment: "File menu item"), #selector(MainWindowController.deleteImmediately(_:)), String(UnicodeScalar(NSBackspaceCharacter)!), [.command, .option], target)
        deleteNow.toolTip = NSLocalizedString("Delete the selected items for good, without the Trash", comment: "File menu item tooltip")
        menu.addItem(deleteNow)
        menu.addItem(makeItem(NSLocalizedString("Empty Trash…", comment: "File menu item"), #selector(MainWindowController.emptyTrash(_:)), String(UnicodeScalar(NSBackspaceCharacter)!), [.command, .shift], target))
        menu.addItem(.separator())
        menu.addItem(makeItem(NSLocalizedString("Reveal in Finder", comment: "File menu item"), #selector(MainWindowController.revealInFinder(_:)), "r", [.command, .shift], target))
        menu.addItem(makeItem(NSLocalizedString("Open in Terminal", comment: "File menu item"), #selector(MainWindowController.openInTerminal(_:)), "t", [.command, .control], target))
        let runItem = makeItem(NSLocalizedString("Run in Terminal", comment: "File menu item"), #selector(MainWindowController.runInTerminal(_:)), "", [], target)
        runItem.toolTip = NSLocalizedString("Run the selected script in the terminal chosen in Settings", comment: "File menu tooltip")
        menu.addItem(runItem)
        menu.addItem(.separator())
        let download = makeItem(NSLocalizedString("Download Now", comment: "File menu item for cloud files"), #selector(MainWindowController.downloadCloudItems(_:)), "", [], target)
        download.toolTip = NSLocalizedString("Download the selected iCloud or OneDrive items to this Mac", comment: "File menu tooltip")
        menu.addItem(download)
        let evict = makeItem(NSLocalizedString("Remove Download", comment: "File menu item for cloud files"), #selector(MainWindowController.removeCloudDownloads(_:)), "", [], target)
        evict.toolTip = NSLocalizedString("Free space on this Mac: the items stay in the cloud and download again when opened", comment: "File menu tooltip")
        menu.addItem(evict)

        item.submenu = menu
        return item
    }

    private static func editMenuItem(target: AnyObject) -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: NSLocalizedString("Edit", comment: "Menu bar title"))
        menu.addItem(makeItem(NSLocalizedString("Undo", comment: "Edit menu item"), #selector(MainWindowController.undo(_:)), "z", [.command], target))
        let redo = makeItem(NSLocalizedString("Redo", comment: "Edit menu item"), #selector(MainWindowController.redo(_:)), "z", [.command, .shift], target)
        menu.addItem(redo)
        menu.addItem(.separator())

        // File operations are targeted at the window controller so they always
        // act on the active pane, whichever view holds focus. Text editing only
        // happens inside modal sheets, where the menu bar is disabled.
        menu.addItem(makeItem(NSLocalizedString("Cut", comment: "Edit menu item"), #selector(MainWindowController.cut(_:)), "x", [.command], target))
        menu.addItem(makeItem(NSLocalizedString("Copy", comment: "Edit menu item"), #selector(MainWindowController.copy(_:)), "c", [.command], target))
        menu.addItem(makeItem(NSLocalizedString("Paste", comment: "Edit menu item"), #selector(MainWindowController.paste(_:)), "v", [.command], target))
        let moveHere = makeItem(NSLocalizedString("Move Item Here", comment: "Edit menu item"), #selector(MainWindowController.moveItemsHere(_:)), "v", [.command, .option], target)
        moveHere.toolTip = NSLocalizedString("Move the copied items into this folder instead of copying them", comment: "Edit menu tooltip")
        menu.addItem(moveHere)
        menu.addItem(.separator())
        menu.addItem(makeItem(NSLocalizedString("Find in Folder…", comment: "Edit menu item"), #selector(MainWindowController.find(_:)), "f", [.command], target))
        menu.addItem(makeItem(NSLocalizedString("Advanced Search…", comment: "Edit menu item"), #selector(MainWindowController.showAdvancedSearch(_:)), "f", [.command, .shift], target))
        menu.addItem(withTitle: NSLocalizedString("Select All", comment: "Edit menu item"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let invert = makeItem(NSLocalizedString("Invert Selection", comment: "Edit menu item"), #selector(MainWindowController.invertSelection(_:)), "i", [.command, .control], target)
        invert.toolTip = NSLocalizedString("Select what is not selected, and the other way round. In the file list, * does this too.", comment: "Edit menu tooltip")
        menu.addItem(invert)
        let selectPattern = makeItem(NSLocalizedString("Select by Pattern…", comment: "Edit menu item"), #selector(MainWindowController.selectByPattern(_:)), "", [], target)
        selectPattern.toolTip = NSLocalizedString("Select files by name, such as *.jpg. In the file list, + opens this too.", comment: "Edit menu tooltip")
        menu.addItem(selectPattern)
        let deselectPattern = makeItem(NSLocalizedString("Deselect by Pattern…", comment: "Edit menu item"), #selector(MainWindowController.deselectByPattern(_:)), "", [], target)
        deselectPattern.toolTip = NSLocalizedString("Take files out of the selection by name. In the file list, − opens this too.", comment: "Edit menu tooltip")
        menu.addItem(deselectPattern)
        item.submenu = menu
        return item
    }

    private static func viewMenuItem(target: AnyObject) -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: NSLocalizedString("View", comment: "Menu bar title"))

        let paletteItem = makeItem(NSLocalizedString("Command Palette…", comment: "View menu item"), #selector(MainWindowController.showCommandPalette(_:)), "p", [.command], target)
        paletteItem.toolTip = NSLocalizedString("Find any menu command by typing part of its name, and run it with Return", comment: "View menu item tooltip")
        menu.addItem(paletteItem)
        menu.addItem(.separator())
        menu.addItem(makeItem(NSLocalizedString("as List", comment: "View menu item"), #selector(MainWindowController.setViewMode(_:)), "1", [.command], target, represented: ViewSettings.Mode.list.rawValue))
        menu.addItem(makeItem(NSLocalizedString("as Icons", comment: "View menu item"), #selector(MainWindowController.setViewMode(_:)), "2", [.command], target, represented: ViewSettings.Mode.icon.rawValue))
        menu.addItem(.separator())

        let sortItem = NSMenuItem(title: NSLocalizedString("Sort By", comment: "View menu item"), action: nil, keyEquivalent: "")
        let sortMenu = NSMenu(title: NSLocalizedString("Sort By", comment: "View submenu title"))
        // Finder's keys: ⌃⌥⌘1 name, 2 kind, 5 date modified, 6 size.
        let sortKeys: [SortKey: String] = [.name: "1", .kind: "2", .modified: "5", .size: "6"]
        for key in SortKey.allCases {
            let keyEquivalent = sortKeys[key] ?? ""
            sortMenu.addItem(makeItem(key.title, #selector(MainWindowController.sortBy(_:)), keyEquivalent, keyEquivalent.isEmpty ? [] : [.control, .option, .command], target, represented: key.rawValue))
        }
        sortItem.submenu = sortMenu
        menu.addItem(sortItem)

        let groupItem = NSMenuItem(title: NSLocalizedString("Group by", comment: "View menu item"), action: nil, keyEquivalent: "")
        let groupMenu = NSMenu(title: NSLocalizedString("Group by", comment: "View submenu title"))
        for key in GroupKey.allCases {
            groupMenu.addItem(makeItem(key.title, #selector(MainWindowController.groupBy(_:)), "", [], target, represented: key.rawValue))
        }
        groupItem.submenu = groupMenu
        menu.addItem(groupItem)

        let themeItem = NSMenuItem(title: NSLocalizedString("Theme", comment: "View menu item"), action: nil, keyEquivalent: "")
        let themeMenu = NSMenu(title: NSLocalizedString("Theme", comment: "View submenu title"))
        for theme in Theme.builtIn {
            themeMenu.addItem(
                makeItem(theme.localizedName, #selector(MainWindowController.setTheme(_:)), "", [], target, represented: theme.id)
            )
        }
        themeItem.submenu = themeMenu
        menu.addItem(themeItem)

        menu.addItem(.separator())
        menu.addItem(makeItem(NSLocalizedString("Bigger Text", comment: "View menu item: larger list text"), #selector(MainWindowController.makeListTextBigger(_:)), "+", [.command], target))
        // Command-= is Command-Plus without Shift on US keyboards; the hidden
        // twin keeps that working.
        let biggerTwin = makeItem(NSLocalizedString("Bigger Text", comment: "View menu item: larger list text"), #selector(MainWindowController.makeListTextBigger(_:)), "=", [.command], target)
        biggerTwin.isHidden = true
        biggerTwin.allowsKeyEquivalentWhenHidden = true
        menu.addItem(biggerTwin)
        menu.addItem(makeItem(NSLocalizedString("Smaller Text", comment: "View menu item: smaller list text"), #selector(MainWindowController.makeListTextSmaller(_:)), "-", [.command], target))
        menu.addItem(makeItem(NSLocalizedString("Actual Size", comment: "View menu item: reset list text size"), #selector(MainWindowController.resetListTextSize(_:)), "0", [.command], target))
        menu.addItem(.separator())
        menu.addItem(makeItem(NSLocalizedString("Show Hidden Files", comment: "View menu item"), #selector(MainWindowController.toggleHiddenFiles(_:)), ".", [.command, .shift], target))
        let autoSizesItem = makeItem(NSLocalizedString("Show Folder Sizes", comment: "View menu item"), #selector(MainWindowController.toggleAutomaticFolderSizes(_:)), "", [], target)
        autoSizesItem.toolTip = NSLocalizedString("Calculate the size of every folder in the background when a folder opens", comment: "View menu item tooltip")
        menu.addItem(autoSizesItem)
        let remoteSizesItem = makeItem(NSLocalizedString("Also in Network and Cloud Folders", comment: "View menu item"), #selector(MainWindowController.toggleRemoteFolderSizes(_:)), "", [], target)
        remoteSizesItem.indentationLevel = 1
        remoteSizesItem.toolTip = NSLocalizedString("Calculate folder sizes on network drives and in iCloud Drive, OneDrive and other cloud folders too. This can be slow and may download files.", comment: "View menu item tooltip")
        menu.addItem(remoteSizesItem)
        let previewItem = makeItem(NSLocalizedString("Show Preview Area", comment: "View menu item"), #selector(MainWindowController.togglePreviewArea(_:)), "p", [.command, .shift], target)
        previewItem.toolTip = NSLocalizedString("Show the selected file as text at the bottom of the active pane", comment: "View menu item tooltip")
        menu.addItem(previewItem)
        let terminalItem = makeItem(NSLocalizedString("Add Terminal", comment: "View menu item"), #selector(MainWindowController.addTerminal(_:)), "t", [.command, .shift], target)
        terminalItem.toolTip = NSLocalizedString("Open a terminal in the active folder, as a tab at the bottom of the active pane", comment: "View menu item tooltip")
        menu.addItem(terminalItem)
        menu.addItem(makeItem(NSLocalizedString("Refresh", comment: "View menu item"), #selector(MainWindowController.refresh(_:)), "r", [.command], target))
        menu.addItem(.separator())
        menu.addItem(makeItem(NSLocalizedString("Show Sidebar", comment: "View menu item"), #selector(MainWindowController.toggleSidebar(_:)), "s", [.command, .option], target))
        menu.addItem(makeItem(NSLocalizedString("Single Pane", comment: "View menu item"), #selector(MainWindowController.toggleSinglePane(_:)), "\\", [.command], target))
        menu.addItem(makeItem(NSLocalizedString("Swap Panes", comment: "View menu item"), #selector(MainWindowController.swapPanes(_:)), "x", [.command, .shift], target))
        menu.addItem(.separator())
        menu.addItem(withTitle: NSLocalizedString("Enter Full Screen", comment: "View menu item"), action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
            .keyEquivalentModifierMask = [.command, .control]

        item.submenu = menu
        return item
    }

    private static func goMenuItem(target: AnyObject) -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: NSLocalizedString("Go", comment: "Menu bar title"))
        menu.addItem(makeItem(NSLocalizedString("Back", comment: "Go menu item"), #selector(MainWindowController.goBack(_:)), "[", [.command], target))
        menu.addItem(makeItem(NSLocalizedString("Forward", comment: "Go menu item"), #selector(MainWindowController.goForward(_:)), "]", [.command], target))
        menu.addItem(makeItem(NSLocalizedString("Enclosing Folder", comment: "Go menu item"), #selector(MainWindowController.goUp(_:)), String(UnicodeScalar(NSUpArrowFunctionKey)!), [.command], target))
        menu.addItem(makeItem(NSLocalizedString("Home", comment: "Go menu item"), #selector(MainWindowController.goHome(_:)), "h", [.command, .shift], target))
        menu.addItem(makeItem(NSLocalizedString("Top of Disk", comment: "Go menu item: the top folder of the disk, share or server shown"), #selector(MainWindowController.goToVolumeRoot(_:)), "\\", [.control], target))
        menu.addItem(makeItem(NSLocalizedString("Folder History…", comment: "Go menu item: the folders before this one, as a menu"), #selector(MainWindowController.showFolderHistory(_:)), String(UnicodeScalar(NSDownArrowFunctionKey)!), [.option], target))
        menu.addItem(.separator())
        for (title, key, keyEquivalent, modifiers) in [
            (NSLocalizedString("Desktop", comment: "Go menu item"), "desktop", "d", NSEvent.ModifierFlags([.command, .shift])),
            (NSLocalizedString("Documents", comment: "Go menu item"), "documents", "o", [.command, .shift]),
            (NSLocalizedString("Downloads", comment: "Go menu item"), "downloads", "l", [.command, .option]),
            (NSLocalizedString("Applications", comment: "Go menu item"), "applications", "a", [.command, .shift]),
            (NSLocalizedString("Utilities", comment: "Go menu item"), "utilities", "u", [.command, .shift]),
            (NSLocalizedString("iCloud Drive", comment: "Go menu item"), "icloud", "i", [.command, .shift])
        ] {
            menu.addItem(makeItem(title, #selector(MainWindowController.goToStandardFolder(_:)), keyEquivalent, modifiers, target, represented: key))
        }
        menu.addItem(.separator())
        let recentItem = NSMenuItem(title: NSLocalizedString("Recent Folders", comment: "Go menu item"), action: nil, keyEquivalent: "")
        let recentMenu = NSMenu(title: NSLocalizedString("Recent Folders", comment: "Go submenu title"))
        recentMenu.identifier = NSUserInterfaceItemIdentifier("recentFolders")
        recentMenu.delegate = target as? NSMenuDelegate
        recentItem.submenu = recentMenu
        menu.addItem(recentItem)
        menu.addItem(makeItem(NSLocalizedString("Go to Folder…", comment: "Go menu item"), #selector(MainWindowController.goToFolder(_:)), "g", [.command, .shift], target))
        // Total Commander's directory hotlist: ⌃D, then a favorite's letter.
        menu.addItem(makeItem(NSLocalizedString("Favorites…", comment: "Go menu item: a menu of the sidebar favorites, each with a letter"), #selector(MainWindowController.showFavoritesHotlist(_:)), "d", [.control], target))
        // Total Commander's drive lists for the left and right side.
        menu.addItem(makeItem(NSLocalizedString("Locations for Left Side…", comment: "Go menu item: a menu of disks and servers for the left side"), #selector(MainWindowController.showLocationsMenuLeft(_:)), String(UnicodeScalar(NSF1FunctionKey)!), [.option], target))
        menu.addItem(makeItem(NSLocalizedString("Locations for Right Side…", comment: "Go menu item: a menu of disks and servers for the right side"), #selector(MainWindowController.showLocationsMenuRight(_:)), String(UnicodeScalar(NSF2FunctionKey)!), [.option], target))
        menu.addItem(.separator())
        menu.addItem(makeItem(NSLocalizedString("Open in Left Side", comment: "Go menu item: the selected folder opens in the left side"), #selector(MainWindowController.openInLeftSide(_:)), String(UnicodeScalar(NSLeftArrowFunctionKey)!), [.control, .shift], target))
        menu.addItem(makeItem(NSLocalizedString("Open in Right Side", comment: "Go menu item: the selected folder opens in the right side"), #selector(MainWindowController.openInRightSide(_:)), String(UnicodeScalar(NSRightArrowFunctionKey)!), [.control, .shift], target))
        menu.addItem(.separator())
        menu.addItem(makeItem(NSLocalizedString("Connect to Server…", comment: "Go menu item"), #selector(MainWindowController.connectToServer(_:)), "k", [.command], target))
        menu.addItem(makeItem(NSLocalizedString("Disconnect", comment: "Go menu item: disconnect the server or share the active side shows"), #selector(MainWindowController.disconnectActivePane(_:)), "f", [.control, .shift], target))
        let serversItem = NSMenuItem(title: NSLocalizedString("Servers", comment: "Go menu item"), action: nil, keyEquivalent: "")
        let serversMenu = NSMenu(title: NSLocalizedString("Servers", comment: "Go submenu title"))
        serversMenu.identifier = NSUserInterfaceItemIdentifier("servers")
        serversMenu.delegate = target as? NSMenuDelegate
        serversItem.submenu = serversMenu
        menu.addItem(serversItem)
        item.submenu = menu
        return item
    }

    private static func gitMenuItem(target: AnyObject) -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: NSLocalizedString("Git", comment: "Menu bar title"))

        menu.addItem(makeItem(NSLocalizedString("Commit…", comment: "Git menu item"), #selector(MainWindowController.commitGitChanges(_:)), "k", [.command, .option], target))
        menu.addItem(.separator())
        menu.addItem(makeItem(NSLocalizedString("Stage Selection", comment: "Git menu item"), #selector(MainWindowController.stageGitSelection(_:)), "s", [.command, .control], target))
        let unstage = makeItem(NSLocalizedString("Unstage Selection", comment: "Git menu item"), #selector(MainWindowController.unstageGitSelection(_:)), "s", [.command, .control, .shift], target)
        menu.addItem(unstage)
        menu.addItem(makeItem(NSLocalizedString("Discard Changes…", comment: "Git menu item"), #selector(MainWindowController.discardGitChanges(_:)), "", [], target))
        menu.addItem(.separator())
        menu.addItem(makeItem(NSLocalizedString("Refresh Status", comment: "Git menu item"), #selector(MainWindowController.refreshGitStatus(_:)), "", [], target))

        item.submenu = menu
        return item
    }

    private static func windowMenuItem(target: AnyObject) -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: NSLocalizedString("Window", comment: "Menu bar title"))
        menu.addItem(makeItem(NSLocalizedString("Activity", comment: "Window menu item"), #selector(MainWindowController.showActivity(_:)), "a", [.command, .option], target))
        menu.addItem(withTitle: NSLocalizedString("Minimize", comment: "Window menu item"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        menu.addItem(withTitle: NSLocalizedString("Zoom", comment: "Window menu item"), action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(makeItem(NSLocalizedString("Show Next Tab", comment: "Window menu item"), #selector(MainWindowController.showNextTab(_:)), "\t", [.control], target))
        menu.addItem(makeItem(NSLocalizedString("Show Previous Tab", comment: "Window menu item"), #selector(MainWindowController.showPreviousTab(_:)), "\t", [.control, .shift], target))
        menu.addItem(.separator())
        menu.addItem(makeItem(NSLocalizedString("Save Tabs as Workspace…", comment: "Window menu item"), #selector(MainWindowController.saveTabsAsWorkspace(_:)), "", [], target))
        let workspacesItem = NSMenuItem(title: NSLocalizedString("Workspaces", comment: "Window menu item"), action: nil, keyEquivalent: "")
        let workspacesMenu = NSMenu(title: NSLocalizedString("Workspaces", comment: "Window submenu title"))
        workspacesMenu.identifier = NSUserInterfaceItemIdentifier("workspaces")
        workspacesMenu.delegate = target as? NSMenuDelegate
        workspacesItem.submenu = workspacesMenu
        menu.addItem(workspacesItem)
        menu.addItem(.separator())
        menu.addItem(withTitle: NSLocalizedString("Bring All to Front", comment: "Window menu item"), action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
        NSApp.windowsMenu = menu
        item.submenu = menu
        return item
    }

    private static func helpMenuItem(target: AnyObject) -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: NSLocalizedString("Help", comment: "Menu bar title"))
        menu.addItem(withTitle: NSLocalizedString("Gubu Help", comment: "Help menu item"), action: nil, keyEquivalent: "?")
        menu.addItem(makeItem(NSLocalizedString("Welcome to Gubu", comment: "Help menu item"), #selector(MainWindowController.showWelcome(_:)), "", [], target))
        item.submenu = menu
        NSApp.helpMenu = menu
        return item
    }

    // MARK: - Helpers

    private static func makeItem(
        _ title: String,
        _ action: Selector,
        _ key: String,
        _ modifiers: NSEvent.ModifierFlags,
        _ target: AnyObject,
        represented: String? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = target
        item.representedObject = represented
        return item
    }
}
