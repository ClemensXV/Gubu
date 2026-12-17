import AppKit
import GubuCore

/// The alerts a pane shows for its file operations. The operations in the
/// core ask through narrow protocols; this class answers them with alerts.
@MainActor
final class PaneDialogs {
    /// Shows a warning with a title and a message (a sheet when possible).
    private let presentMessage: (_ title: String, _ message: String) -> Void

    init(presentMessage: @escaping (_ title: String, _ message: String) -> Void) {
        self.presentMessage = presentMessage
    }
}

// MARK: - Reporting

extension PaneDialogs: OperationNoticing {
    func tell(_ notice: OperationNotice) {
        switch notice {
        case .transferFailed(let count, let name, let reason):
            presentMessage(
                count == 1
                    ? NSLocalizedString("An item could not be transferred", comment: "Alert title")
                    : String(format: NSLocalizedString("%ld items could not be transferred", comment: "Alert title"), count),
                "\(name): \(reason)"
            )
        case .moveBackFailed(let name, let reason):
            presentMessage(NSLocalizedString("Not everything could be moved back", comment: "Alert title"), "\(name): \(reason)")
        case .copyTakeBackFailed(let name, let reason):
            presentMessage(NSLocalizedString("Not everything could be moved to the Trash", comment: "Alert title"), "\(name): \(reason)")
        case .unfinishedFolderNotKept(let reason):
            presentMessage(NSLocalizedString("The unfinished folder could not be kept", comment: "Alert title"), reason)
        }
    }
}

// MARK: - Copy and move

extension PaneDialogs: TransferQuestions {
    /// One conflict at a time; Merge comes first for two folders.
    func resolve(_ conflict: TransferConflictQuestion) -> TransferConflictAnswer? {
        let alert = NSAlert()
        alert.messageText = String(
            format: NSLocalizedString("An item named “%1$@” already exists in “%2$@”.", comment: "Conflict alert; item name and destination folder"),
            conflict.source.lastPathComponent,
            conflict.destination.lastPathComponent
        )
        alert.informativeText = conflict.count == 1
            ? NSLocalizedString("Choose how to handle the existing item.", comment: "Conflict alert text")
            : String(format: NSLocalizedString("Conflict %1$ld of %2$ld.", comment: "Conflict alert text"), conflict.index + 1, conflict.count)
        // Two folders can also be merged; that is then the first choice.
        if conflict.canMerge {
            alert.informativeText += " " + NSLocalizedString("Merge puts the contents of both folders together, at every depth.", comment: "Conflict alert text for folders")
            alert.addButton(withTitle: NSLocalizedString("Merge", comment: "Conflict alert button"))
        }
        alert.addButton(withTitle: NSLocalizedString("Keep Both", comment: "Conflict alert button"))
        alert.addButton(withTitle: NSLocalizedString("Replace", comment: "Conflict alert button"))
        alert.addButton(withTitle: NSLocalizedString("Skip", comment: "Conflict alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        let choices: [TransferConflictPolicy] = (conflict.canMerge ? [.merge] : []) + [.keepBoth, .replace, .skip]

        if conflict.count > 1 {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = NSLocalizedString("Apply to all remaining conflicts", comment: "Conflict alert checkbox")
        }

        let response = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard response >= 0, response < choices.count else { return nil }
        return TransferConflictAnswer(choices[response], applyToAll: alert.suppressionButton?.state == .on)
    }

    /// Asked once per merge: what to do with files that exist in both folders.
    func mergeFilePolicy(forFilesInBoth shared: [URL]) -> MergeFilePolicy? {
        let alert = NSAlert()
        alert.messageText = shared.count == 1
            ? String(format: NSLocalizedString("“%@” exists in both folders.", comment: "Merge alert title; file name"), shared[0].lastPathComponent)
            : String(format: NSLocalizedString("%ld files exist in both folders.", comment: "Merge alert title; count"), shared.count)
        let names = shared.prefix(5).map { "• " + $0.lastPathComponent }.joined(separator: "\n")
        alert.informativeText = names + (shared.count > 5 ? "\n…" : "") + "\n\n"
            + NSLocalizedString("Keep Newer keeps whichever version was changed last.", comment: "Merge alert text")
        let choices: [(String, MergeFilePolicy)] = [
            (NSLocalizedString("Keep Newer", comment: "Merge alert button"), .keepNewer),
            (NSLocalizedString("Replace All", comment: "Merge alert button"), .replace),
            (NSLocalizedString("Keep Both", comment: "Conflict alert button"), .keepBoth),
            (NSLocalizedString("Skip", comment: "Conflict alert button"), .skip)
        ]
        for (title, _) in choices { alert.addButton(withTitle: title) }
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        let response = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard response >= 0, response < choices.count else { return nil }
        return choices[response].1
    }

    /// After Esc during a move: true to undo the part that already moved.
    func undoCancelledMove(_ outcome: TransferOutcome, total: Int) -> Bool {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Moving was cancelled", comment: "Alert title")
        var text: String
        if let last = outcome.pairs.last {
            text = String(
                format: NSLocalizedString("%1$ld of %2$ld items were moved. The last one was “%3$@”, now in “%4$@”.", comment: "Cancelled move; counts, file name, folder name"),
                outcome.pairs.count, total, last.source.lastPathComponent, last.target.deletingLastPathComponent().lastPathComponent
            )
        } else {
            text = String(format: NSLocalizedString("0 of %ld items were moved.", comment: "Cancelled move; total count"), total)
        }
        if let partial = outcome.partial {
            text += " " + partialText(partial)
        }
        text += "\n\n" + NSLocalizedString("The item that was moving when you cancelled is still in its old place. Undo puts everything back as it was, including files that were replaced.", comment: "Cancelled move explanation")
        alert.informativeText = text
        alert.addButton(withTitle: NSLocalizedString("Undo the Move", comment: "Cancelled move button"))
        alert.addButton(withTitle: NSLocalizedString("Keep What Was Moved", comment: "Cancelled move button"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// After a cancelled copy: keep the items already copied, or move them to
    /// the Trash. Returns true for the Trash.
    func undoCancelledCopy(_ outcome: TransferOutcome, total: Int, folderName: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("Copying was cancelled", comment: "Alert title")
        var text = String(
            format: NSLocalizedString("%1$ld of %2$ld items were already copied to “%3$@”.", comment: "Cancelled copy; counts and folder name"),
            outcome.pairs.count, total, folderName
        )
        if let partial = outcome.partial {
            text += " " + partialText(partial)
        }
        text += "\n\n" + NSLocalizedString("Move to Trash takes back everything copied and brings back files it replaced.", comment: "Cancelled copy explanation")
        alert.informativeText = text
        alert.addButton(withTitle: NSLocalizedString("Keep What Was Copied", comment: "Cancelled copy button"))
        alert.addButton(withTitle: NSLocalizedString("Move to Trash", comment: "Cancelled copy button"))
        return alert.runModal() == .alertSecondButtonReturn
    }

    /// "“Photos” is half done (812 of 1,200 files); kept, it is named “Photos (incomplete)”."
    private func partialText(_ partial: PartialTransfer) -> String {
        let name = partial.target.lastPathComponent
        return String(
            format: NSLocalizedString("“%1$@” was half done (%2$ld of %3$ld files). If you keep it, it is named “%4$@”.", comment: "Cancelled transfer; folder name, files done, files total, new name"),
            name, partial.filesCopied, partial.filesTotal,
            String(format: NSLocalizedString("%@ (incomplete)", comment: "Name of a folder whose copy was cancelled halfway; %@ is the folder name"), name)
        )
    }
}
