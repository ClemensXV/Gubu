import AppKit
import GubuCore
import GubuUI

// Which menu commands and toolbar buttons of the main window are enabled.

// MARK: - Menu validation

extension MainWindowController: OtherPaneAvailability {
    public var hasOtherPane: Bool { !isSinglePane }

    /// Commands that act on, or send something to, the second pane.
    fileprivate static let otherPaneActions: Set<Selector> = [
        #selector(openInNewTabInOtherPane(_:)),
        #selector(copyToOtherPane(_:)),
        #selector(moveToOtherPane(_:)),
        #selector(extractToOtherPane(_:)),
        #selector(extractToOtherPaneAs(_:)),
        #selector(swapPanes(_:))
    ]
}

extension MainWindowController {
    /// Bigger / Smaller / Actual Size act on the icons while the active pane
    /// shows them (unless a PDF preview has the keyboard), on the list text
    /// otherwise; title and tooltip say which.
    fileprivate func validateSizeItem(_ menuItem: NSMenuItem) -> Bool {
        let icons = activePane.showsIcons && !PreviewKeyZoom.hasFocus(in: window)
        let icon = IconSizeStore.shared.current
        let text = listTextSizeStore.current
        switch menuItem.action {
        case #selector(makeListTextBigger(_:)):
            menuItem.title = icons
                ? NSLocalizedString("Bigger Icons", comment: "View menu item: larger icons in the icon view")
                : NSLocalizedString("Bigger Text", comment: "View menu item: larger list text")
            menuItem.toolTip = icons
                ? NSLocalizedString("Make the icons bigger in every icon view; ⌥ with the scroll wheel or pinching zooms them too", comment: "View menu item tooltip")
                : nil
            return icons ? icon < IconSize.maximum : text < ListTextSize.maximum
        case #selector(makeListTextSmaller(_:)):
            menuItem.title = icons
                ? NSLocalizedString("Smaller Icons", comment: "View menu item: smaller icons in the icon view")
                : NSLocalizedString("Smaller Text", comment: "View menu item: smaller list text")
            menuItem.toolTip = icons
                ? NSLocalizedString("Make the icons smaller in every icon view; ⌥ with the scroll wheel or pinching zooms them too", comment: "View menu item tooltip")
                : nil
            return icons ? icon > IconSize.minimum : text > ListTextSize.minimum
        default:
            menuItem.toolTip = icons
                ? NSLocalizedString("Back to the standard icon size", comment: "View menu item tooltip")
                : nil
            if PreviewKeyZoom.hasFocus(in: window) { return true }
            return icons ? icon != IconSize.standard : text != ListTextSize.standard
        }
    }
}

extension MainWindowController: NSMenuItemValidation {
    /// True while a field editor has focus. Menu key equivalents are disabled
    /// then, so plain Return/Backspace reach the text field instead of opening
    /// a folder or navigating up.
    private var isEditingText: Bool {
        window?.firstResponder is NSTextView
    }

    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        // A key without ⌘ (F2, ⌦, ⌃R, ⌥← …) belongs to the text field or
        // terminal being typed into, whatever command a layout gave it.
        // ⌃⇥ still switches tabs.
        if terminalHasFocus || editingTextView?.isEditable == true,
           let event = NSApp.currentEvent, event.type == .keyDown,
           !event.modifierFlags.contains(.command), event.keyCode != 48 {
            return false
        }
        // Single Pane: everything that needs the second pane is off.
        if isSinglePane, let action = menuItem.action, Self.otherPaneActions.contains(action) {
            return false
        }
        switch menuItem.action {
        case #selector(toggleTransferQueue(_:)):
            menuItem.state = TransferQueue.shared.isSequential ? .on : .off
            return true
        case #selector(makeListTextBigger(_:)), #selector(makeListTextSmaller(_:)), #selector(resetListTextSize(_:)):
            return validateSizeItem(menuItem)
        case #selector(openSelection(_:)):
            return !isEditingText && !activePane.selectedItems.isEmpty
        case #selector(runInTerminal(_:)):
            return !isEditingText && activePane.canRunInTerminal
        case #selector(downloadCloudItems(_:)):
            return !isEditingText && activePane.canDownloadCloudSelection
        case #selector(removeCloudDownloads(_:)):
            return !isEditingText && activePane.canRemoveCloudDownload
        case #selector(goUp(_:)):
            return !isEditingText && !activePane.model.isSearchResults && activePane.model.canGoUp
        // The shell has no undo, and file operations are not undone from it.
        case #selector(undo(_:)) where terminalHasFocus,
             #selector(redo(_:)) where terminalHasFocus:
            return false
        case #selector(undo(_:)):
            if let text = editingTextView, text.isEditable {
                menuItem.title = NSLocalizedString("Undo", comment: "Edit menu item")
                return text.undoManager?.canUndo ?? false
            }
            if let merge = mergeForUndo {
                menuItem.title = NSLocalizedString("Undo Copy Block", comment: "Edit menu item while comparing files")
                return merge.canUndo
            }
            menuItem.title = history.undoTitle
            return history.canUndo
        case #selector(redo(_:)):
            if let text = editingTextView, text.isEditable {
                menuItem.title = NSLocalizedString("Redo", comment: "Edit menu item")
                return text.undoManager?.canRedo ?? false
            }
            if let merge = mergeForUndo {
                menuItem.title = NSLocalizedString("Redo Copy Block", comment: "Edit menu item while comparing files")
                return merge.canRedo
            }
            menuItem.title = history.redoTitle
            return history.canRedo
        // `where` binds only to the last pattern of a case, so each clipboard
        // action gets its own guarded case.
        case #selector(cut(_:)) where editingTextView != nil,
             #selector(copy(_:)) where editingTextView != nil,
             #selector(paste(_:)) where editingTextView != nil:
            return editingTextView?.validateUserInterfaceItem(menuItem) ?? false
        // A terminal with the keyboard gets the clipboard, not the files.
        case #selector(copy(_:)) where terminalHasFocus:
            return true
        case #selector(paste(_:)) where terminalHasFocus:
            return TerminalSession.canPaste
        case #selector(cut(_:)) where terminalHasFocus,
             #selector(renameSelection(_:)) where terminalHasFocus,
             #selector(moveToTrash(_:)) where terminalHasFocus:
            return false
        case #selector(copy(_:)):
            // Copying out of an archive unpacks the items for the clipboard.
            return !activePane.selectedItems.isEmpty
        case #selector(cut(_:)):
            return !activePane.model.isArchive
                && !activePane.selectedItems.isEmpty
        case #selector(paste(_:)):
            if activePane.canPasteFromServer { return true }
            return !activePane.model.isSearchResults
                && !activePane.model.isArchive
                && !FileClipboard.shared.urls.isEmpty
        case #selector(newFolder(_:)):
            return !activePane.model.isSearchResults && !activePane.model.isArchive
        case #selector(newFile(_:)):
            return !activePane.model.isSearchResults && !activePane.model.isArchive
                && !activePane.model.isRemote && activePane.model.directory.isFileURL
        case #selector(renameSelection(_:)), #selector(moveToTrash(_:)):
            // Not while typing: ⌘⌫ in a text field deletes text, not files.
            return editingTextView?.isEditable != true
                && !activePane.model.isArchive && !activePane.selectedItems.isEmpty
        case #selector(editSelection(_:)):
            return !activePane.model.isRemote
                && !activePane.model.isArchive
                && activePane.selectedItems.contains { !$0.isDirectory }
        case #selector(calculateFolderSizes(_:)):
            return !activePane.model.isRemote
                && !activePane.model.isArchive
                && !activePane.model.isSearchResults
                && (activePane.selectedItems.contains(where: \.isDirectory)
                    || activePane.model.displayItems.contains(where: \.isDirectory))
        case #selector(showAdvancedSearch(_:)):
            return !activePane.model.isRemote
                && !activePane.model.isArchive
                && !activePane.model.isSearchResults
        case #selector(batchRenameSelection(_:)), #selector(compressSelection(_:)),
             #selector(duplicateSelection(_:)):
            return !activePane.model.isRemote
                && !activePane.model.isArchive
                && !activePane.selectedItems.isEmpty
        case #selector(deleteImmediately(_:)):
            return editingTextView?.isEditable != true && !terminalHasFocus
                && !activePane.model.isRemote && !activePane.model.isArchive && !activePane.selectedItems.isEmpty
        case #selector(shareSelection(_:)):
            return activePane.canShareSelection
        case #selector(invertSelection(_:)):
            return editingTextView?.isEditable != true && !terminalHasFocus
        case #selector(toggleRemoteFolderSizes(_:)):
            menuItem.state = FolderSizer.isAutomaticForRemote ? .on : .off
            return FolderSizer.isAutomatic
        case #selector(toggleAutomaticFolderSizes(_:)):
            menuItem.state = FolderSizer.isAutomatic ? .on : .off
            return true
        case #selector(toggleHiddenFiles(_:)):
            menuItem.state = activePane.model.settings.showHidden ? .on : .off
            return true
        case #selector(viewFile(_:)):
            return ViewerPlacement.current() == .pane || !filesToView.isEmpty
        case #selector(togglePreviewArea(_:)):
            menuItem.title = activeTabs.isPreviewVisible
                ? NSLocalizedString("Hide Preview Area", comment: "View menu item")
                : NSLocalizedString("Show Preview Area", comment: "View menu item")
            return true
        case #selector(saveComparison(_:)):
            return canSaveComparison
        case #selector(compareFiles(_:)):
            return filesToCompare != nil
        case #selector(compareFolders(_:)):
            return foldersToCompare != nil
                || !isSinglePane
                && !activePane.model.isRemote
                && !otherPane.model.isRemote
                && !activePane.model.isArchive
                && !otherPane.model.isArchive
                && !activePane.model.isSearchResults
                && !otherPane.model.isSearchResults
        case #selector(toggleTag(_:)):
            let urls = itemsToTag
            guard !urls.isEmpty, let raw = menuItem.representedObject as? String else { return false }
            let tag = FileTags.parse(raw)
            // From the listing, not from the disk: this runs for every tag
            // item each time the menu opens.
            let having = itemsToTagTags.filter { tags in tags.contains { $0.name.caseInsensitiveCompare(tag.name) == .orderedSame } }.count
            menuItem.state = having == 0 ? .off : (having == urls.count ? .on : .mixed)
            return true
        case #selector(removeAllTags(_:)):
            return !itemsToTag.isEmpty && itemsToTagTags.contains { !$0.isEmpty }
        case #selector(addCustomTag(_:)):
            return !itemsToTag.isEmpty
        case #selector(extractHere(_:)):
            return !archivesToExtract.isEmpty
        case #selector(extractTo(_:)):
            return archivesToExtract.count == 1
        case #selector(extractToOtherPaneAs(_:)):
            return archivesToExtract.count == 1 && otherPaneTakesExtraction
        case #selector(extractToOtherPane(_:)):
            if !archivesToExtract.isEmpty {
                return otherPane.model.directory.isFileURL && !otherPane.model.isRemote
                    && !otherPane.model.isArchive && !otherPane.model.isSearchResults
            }
            return activePane.model.isArchive
                && !otherPane.model.isRemote
                && !otherPane.model.isArchive
                && !otherPane.model.isSearchResults
                && !activePane.selectedItems.isEmpty
        case #selector(stageGitSelection(_:)),
             #selector(unstageGitSelection(_:)),
             #selector(discardGitChanges(_:)):
            return activePane.currentGitSnapshot != nil
                && !activePane.repositoryRelativePaths(for: activePane.selectedItems).isEmpty
        case #selector(commitGitChanges(_:)):
            return activePane.currentGitSnapshot != nil
        case #selector(setTheme(_:)):
            if let id = menuItem.representedObject as? String {
                menuItem.state = currentTheme.id == id ? .on : .off
            }
            return true
        case #selector(refreshGitStatus(_:)):
            return activePane.model.directory.isFileURL
                && !activePane.model.isRemote
                && !activePane.model.isArchive
                && !activePane.model.isSearchResults
        case #selector(goBack(_:)):
            return !activePane.model.isSearchResults && activePane.model.canGoBack
        case #selector(goForward(_:)):
            return !activePane.model.isSearchResults && activePane.model.canGoForward
        case #selector(goUp(_:)), #selector(goHome(_:)):
            return !activePane.model.isSearchResults
        case #selector(quickLook(_:)):
            return !activePane.selectedItems.isEmpty
        case #selector(showInfo(_:)):
            // With nothing selected, Get Info is about the folder shown.
            return !activePane.selectionOrFolderURLs.isEmpty
        default:
            return true
        }
    }
}

// MARK: - Toolbar validation

extension MainWindowController: NSToolbarItemValidation {
    public func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        let results = activePane.model.isSearchResults
        switch item.itemIdentifier.rawValue {
        case "undo":
            // The tooltip names what would be undone, as the Edit menu does;
            // a comparison with the keyboard takes undo, as ⌘Z does.
            if terminalHasFocus { return false }
            if let merge = mergeForUndo {
                item.toolTip = NSLocalizedString("Undo Copy Block", comment: "Edit menu item while comparing files")
                return merge.canUndo
            }
            item.toolTip = history.undoTitle
            return history.canUndo
        case "redo":
            if terminalHasFocus { return false }
            if let merge = mergeForUndo {
                item.toolTip = NSLocalizedString("Redo Copy Block", comment: "Edit menu item while comparing files")
                return merge.canRedo
            }
            item.toolTip = history.redoTitle
            return history.canRedo
        case "newFolder":
            return !results && !activePane.model.isArchive
        case "trash":
            return !activePane.model.isArchive
        default:
            return true
        }
    }
}
