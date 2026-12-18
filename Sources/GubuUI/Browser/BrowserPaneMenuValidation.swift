import AppKit
import GubuCore

// MARK: - Context menu validation

/// The window tells its panes whether a second pane is showing, so commands
/// that need one can be switched off in Single Pane mode.
@MainActor
public protocol OtherPaneAvailability: AnyObject {
    var hasOtherPane: Bool { get }
}

extension BrowserPaneViewController: NSMenuItemValidation {
    public func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(openInOtherPane) || menuItem.action == #selector(openInNewTabInOtherPane),
           (view.window?.windowController as? OtherPaneAvailability)?.hasOtherPane == false {
            return false
        }
        if menuItem.action == #selector(editSelectionAction) {
            return !model.isRemote
                && !model.isArchive
                && selectedItems.contains { !$0.isDirectory }
        }
        if menuItem.action == #selector(runInTerminalAction) {
            return runnableSelection != nil
        }
        if menuItem.action == #selector(downloadCloudAction) {
            return canDownloadCloudSelection
        }
        if menuItem.action == #selector(removeCloudDownloadAction) {
            return canRemoveCloudDownload
        }
        if menuItem.action == #selector(shareAction) {
            return canShareSelection
        }
        if menuItem.action == #selector(deleteImmediatelyAction) {
            return !model.isRemote && !model.isArchive && !selectedItems.isEmpty
        }
        if menuItem.action == #selector(showTreemapAction) {
            return !model.isRemote && !model.isArchive && selectedItems.count == 1 && selectedItems[0].isDirectory
        }
        if menuItem.action == #selector(copyPathAction) {
            return !model.isArchive && !selectionOrFolderURLs.isEmpty
        }
        if menuItem.action == #selector(getInfoAction) {
            return !selectionOrFolderURLs.isEmpty
        }
        guard model.isRemote || model.isArchive else { return true }
        if model.isArchive, menuItem.action == #selector(copy(_:)) {
            return !selectedItems.isEmpty
        }
        switch menuItem.action {
        case #selector(cut(_:)), #selector(copy(_:)), #selector(paste(_:)),
             #selector(duplicateAction), #selector(batchRenameAction),
             #selector(compressAction),
             #selector(revealInFinderAction), #selector(openInTerminalAction),
             #selector(openInOtherPane), #selector(chooseOpenWithApplication):
            return false
        default:
            return true
        }
    }
}
