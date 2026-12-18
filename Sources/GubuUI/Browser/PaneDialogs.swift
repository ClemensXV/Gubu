import AppKit
import GubuCore

/// The alerts a pane shows for its file operations. The operations in the
/// core ask through narrow protocols; this class answers them with alerts.
@MainActor
final class PaneDialogs {
    /// Shows a warning with a title and a message (a sheet when possible).
    private let presentMessage: (_ title: String, _ message: String) -> Void
    /// Shows a failed operation's error (a sheet when possible).
    private let presentError: (Error) -> Void

    init(
        presentMessage: @escaping (_ title: String, _ message: String) -> Void,
        presentError: @escaping (Error) -> Void
    ) {
        self.presentMessage = presentMessage
        self.presentError = presentError
    }
}

#if DEBUG
/// Debug builds driven by the test bridge (`GUBU_TESTING=1`): answers for
/// the next questions of file operations, consumed in order instead of
/// showing an alert. Each question and its answer is printed. Conflicts:
/// `merge`, `keepBoth`, `replace`, `skip`, `cancel`, with a trailing `!`
/// for "apply to all"; merge files (asked one by one): `keepNewer`,
/// `replace`, `keepBoth`, `skip`, `cancel`, also with `!`; yes/no questions: `yes`, `no`.
@MainActor
public enum ScriptedDialogAnswers {
    public static var pending: [String] = []

    static func next(_ question: String) -> String? {
        guard TestWindowPlacement.isActive, !pending.isEmpty else { return nil }
        let answer = pending.removeFirst()
        log("[dialog] \(question) -> \(answer)")
        return answer
    }

    /// Unbuffered, so a test reading the output sees it at once.
    public static func log(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    static func conflictPolicy(_ word: String) -> TransferConflictPolicy? {
        switch word {
        case "merge": return .merge
        case "keepBoth": return .keepBoth
        case "replace": return .replace
        case "skip": return .skip
        default: return nil
        }
    }
}
#endif

// MARK: - Reporting

extension PaneDialogs: OperationNoticing {
    func tell(_ notice: OperationNotice) {
        #if DEBUG
        if TestWindowPlacement.isActive { ScriptedDialogAnswers.log("[notice] \(notice)") }
        #endif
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
        case .deleteFailed(let count, let name, let reason):
            presentMessage(
                count == 1
                    ? NSLocalizedString("An item could not be deleted", comment: "Alert title")
                    : String(format: NSLocalizedString("%ld items could not be deleted", comment: "Alert title"), count),
                "\(name): \(reason)"
            )
        case .extractFailed(let count, let name, let reason):
            presentMessage(
                count == 1
                    ? NSLocalizedString("An item could not be extracted", comment: "Alert title")
                    : String(format: NSLocalizedString("%ld items failed", comment: "Alert title"), count),
                "\(name): \(reason)"
            )
        case .uploadFailed(let count, let name, let reason):
            presentMessage(
                count == 1
                    ? NSLocalizedString("An item could not be uploaded", comment: "Alert title")
                    : String(format: NSLocalizedString("%ld items failed", comment: "Alert title"), count),
                "\(name): \(reason)"
            )
        case .downloadFailed(let count, let name, let reason):
            presentMessage(
                count == 1
                    ? NSLocalizedString("An item could not be downloaded", comment: "Alert title")
                    : String(format: NSLocalizedString("%ld items failed", comment: "Alert title"), count),
                "\(name): \(reason)"
            )
        }
    }
}

// MARK: - Copy and move

extension PaneDialogs: TransferQuestions {
    /// One conflict at a time; Merge comes first for two folders.
    func resolve(_ conflict: TransferConflictQuestion) -> TransferConflictAnswer? {
        #if DEBUG
        if let word = ScriptedDialogAnswers.next("conflict \(conflict.source.lastPathComponent) \(conflict.index + 1)/\(conflict.count) canMerge=\(conflict.canMerge)") {
            let all = word.hasSuffix("!")
            return ScriptedDialogAnswers.conflictPolicy(all ? String(word.dropLast()) : word).map { TransferConflictAnswer($0, applyToAll: all) }
        }
        #endif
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

    /// Merging folders: what to do with one file that exists in both, asked
    /// for each such file, with a checkbox to answer all remaining ones.
    func mergeFileAnswer(for file: URL, existing: URL, index: Int, count: Int) -> MergeFileAnswer? {
        #if DEBUG
        if let word = ScriptedDialogAnswers.next("merge file \(file.lastPathComponent)") {
            let all = word.hasSuffix("!")
            let key = all ? String(word.dropLast()) : word
            guard let policy = ["keepNewer": MergeFilePolicy.keepNewer, "replace": .replace, "keepBoth": .keepBoth, "skip": .skip][key] else { return nil }
            return MergeFileAnswer(policy, applyToAll: all)
        }
        #endif
        let alert = NSAlert()
        alert.messageText = String(
            format: NSLocalizedString("“%@” exists in both folders.", comment: "Merge alert title; file name"),
            file.lastPathComponent
        )
        func dated(_ url: URL) -> String {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            var parts: [String] = []
            if let date = values?.contentModificationDate {
                parts.append(DateFormatter.localizedString(from: date, dateStyle: .medium, timeStyle: .short))
            }
            if let size = values?.fileSize {
                parts.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
            }
            return parts.joined(separator: ", ")
        }
        var text = String(
            format: NSLocalizedString("Being copied: %1$@\nAlready there: %2$@", comment: "Merge alert text; date and size of each version"),
            dated(file), dated(existing)
        )
        let folder = existing.deletingLastPathComponent().lastPathComponent
        text = String(format: NSLocalizedString("In “%@”.", comment: "Merge alert text; folder name"), folder) + "\n" + text
        if count > 1 {
            text += "\n\n" + String(
                format: NSLocalizedString("File %1$ld of %2$ld found in both folders.", comment: "Merge alert text; index and count"),
                index + 1, count
            )
        }
        text += "\n\n" + NSLocalizedString("Keep Newer keeps whichever version was changed last.", comment: "Merge alert text")
        alert.informativeText = text
        let choices: [(String, MergeFilePolicy)] = [
            (NSLocalizedString("Keep Newer", comment: "Merge alert button"), .keepNewer),
            (NSLocalizedString("Replace", comment: "Conflict alert button"), .replace),
            (NSLocalizedString("Keep Both", comment: "Conflict alert button"), .keepBoth),
            (NSLocalizedString("Skip", comment: "Conflict alert button"), .skip)
        ]
        for (title, _) in choices { alert.addButton(withTitle: title) }
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        if count - index > 1 {
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = NSLocalizedString("Apply to all remaining files", comment: "Merge alert checkbox")
        }
        let response = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        guard response >= 0, response < choices.count else { return nil }
        return MergeFileAnswer(choices[response].1, applyToAll: alert.suppressionButton?.state == .on)
    }

    /// After Esc during a move: true to undo the part that already moved.
    func undoCancelledMove(_ outcome: TransferOutcome, total: Int) -> Bool {
        #if DEBUG
        if let word = ScriptedDialogAnswers.next("undo cancelled move") { return word == "yes" }
        #endif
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
        #if DEBUG
        if let word = ScriptedDialogAnswers.next("undo cancelled copy") { return word == "yes" }
        #endif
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

// MARK: - Trash, delete, rename, new folder, duplicate

extension PaneDialogs: ItemOperationQuestions {
    func show(_ error: Error) {
        #if DEBUG
        if TestWindowPlacement.isActive { ScriptedDialogAnswers.log("[error] \(error.localizedDescription)") }
        #endif
        presentError(error)
    }

    /// Trashing requires explicit confirmation: from a two-pane manager it is
    /// easy to trigger by accident.
    func confirmTrash(_ items: [FileItem]) -> Bool {
        #if DEBUG
        if let word = ScriptedDialogAnswers.next("move to Trash \(items.map(\.name))") { return word == "yes" }
        #endif
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = items.count == 1
            ? String(format: NSLocalizedString("Move “%@” to the Trash?", comment: "Confirmation title; %@ is the item name"), items[0].name)
            : String(format: NSLocalizedString("Move %ld items to the Trash?", comment: "Confirmation title"), items.count)
        alert.informativeText = NSLocalizedString("You can restore deleted items from the Trash.", comment: "Trash confirmation text")
        alert.addButton(withTitle: NSLocalizedString("Move to Trash", comment: "Alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// The same question with a third answer, set apart from the other
    /// two and red: delete at once, past the Trash.
    func trashChoice(_ items: [FileItem]) -> TrashChoice {
        #if DEBUG
        if let word = ScriptedDialogAnswers.next("move to Trash \(items.map(\.name))") {
            return word == "yes" ? .trash : (word == "delete" ? .deleteImmediately : .cancel)
        }
        #endif
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = items.count == 1
            ? String(format: NSLocalizedString("Move “%@” to the Trash?", comment: "Confirmation title; %@ is the item name"), items[0].name)
            : String(format: NSLocalizedString("Move %ld items to the Trash?", comment: "Confirmation title"), items.count)
        alert.informativeText = NSLocalizedString("You can restore deleted items from the Trash. Delete Immediately is final and cannot be undone.", comment: "Trash confirmation text")
        alert.addButton(withTitle: NSLocalizedString("Move to Trash", comment: "Alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        let delete = alert.addButton(withTitle: NSLocalizedString("Delete Immediately", comment: "Alert button: delete past the Trash"))
        delete.hasDestructiveAction = true
        delete.toolTip = NSLocalizedString("Delete for good, without the Trash. This cannot be undone.", comment: "Alert button tooltip")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .trash
        case .alertThirdButtonReturn: return .deleteImmediately
        default: return .cancel
        }
    }

    /// For the command Delete Immediately.
    func confirmDeleteImmediately(_ items: [FileItem]) -> Bool {
        #if DEBUG
        if let word = ScriptedDialogAnswers.next("delete immediately \(items.map(\.name))") { return word == "yes" }
        #endif
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = items.count == 1
            ? String(format: NSLocalizedString("Delete “%@” immediately?", comment: "Confirmation title; %@ is the item name"), items[0].name)
            : String(format: NSLocalizedString("Delete %ld items immediately?", comment: "Confirmation title"), items.count)
        alert.informativeText = NSLocalizedString("They do not go to the Trash. This cannot be undone.", comment: "Delete immediately confirmation text")
        alert.addButton(withTitle: NSLocalizedString("Delete", comment: "Alert button")).hasDestructiveAction = true
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// For volumes without a Trash: deleting is final and has to be confirmed.
    func confirmPermanentDelete(_ items: [FileItem]) -> Bool {
        #if DEBUG
        if let word = ScriptedDialogAnswers.next("delete permanently \(items.map(\.name))") { return word == "yes" }
        #endif
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = items.count == 1
            ? String(format: NSLocalizedString("Delete “%@” permanently?", comment: "Confirmation title; %@ is the item name"), items[0].name)
            : String(format: NSLocalizedString("Delete %ld items permanently?", comment: "Confirmation title"), items.count)
        alert.informativeText = NSLocalizedString("This volume has no Trash. Deleting here is final and cannot be undone.", comment: "Permanent delete confirmation text")
        alert.addButton(withTitle: NSLocalizedString("Delete Permanently", comment: "Alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        alert.buttons.last?.keyEquivalent = "\u{1b}"
        return alert.runModal() == .alertFirstButtonReturn
    }

    func confirmRemoteDelete(_ items: [FileItem]) -> Bool {
        #if DEBUG
        if let word = ScriptedDialogAnswers.next("delete on server \(items.map(\.name))") { return word == "yes" }
        #endif
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = items.count == 1
            ? String(format: NSLocalizedString("Delete “%@” permanently?", comment: "Confirmation title; %@ is the item name"), items[0].name)
            : String(format: NSLocalizedString("Delete %ld items permanently?", comment: "Confirmation title"), items.count)
        alert.informativeText = NSLocalizedString("Remote items do not use the local Trash and cannot be restored.", comment: "Remote delete confirmation text")
        alert.addButton(withTitle: NSLocalizedString("Delete", comment: "Alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    func newFolderName() -> String? {
        #if DEBUG
        if let word = ScriptedDialogAnswers.next("new folder name") { return word == "cancel" ? nil : word }
        #endif
        let alert = NSAlert()
        alert.messageText = NSLocalizedString("New Folder", comment: "Alert title")
        alert.informativeText = NSLocalizedString("Enter a name for the new folder.", comment: "New folder alert text")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = NSLocalizedString("untitled folder", comment: "Default name for a new folder")
        alert.accessoryView = field
        alert.addButton(withTitle: NSLocalizedString("Create", comment: "Alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    func newName(for item: FileItem) -> String? {
        #if DEBUG
        if let word = ScriptedDialogAnswers.next("rename \(item.name)") { return word == "cancel" ? nil : word }
        #endif
        let alert = NSAlert()
        alert.messageText = String(format: NSLocalizedString("Rename “%@”", comment: "Rename alert title; %@ is the item name"), item.name)
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = item.name
        alert.accessoryView = field
        alert.addButton(withTitle: NSLocalizedString("Rename", comment: "Alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }
}
