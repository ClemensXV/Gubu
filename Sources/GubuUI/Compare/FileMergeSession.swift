import AppKit
import GubuCore

/// Two compared files whose blocks can be copied across, for the Compare
/// Files window and the comparison in the preview areas. Holds the changes
/// in memory until a side is saved. Each copied block and each save is a
/// step in Gubu's one undo history, next to the file operations.
@MainActor
public final class FileMergeSession {
    public typealias Side = FileComparison.Side

    public let leftURL: URL
    public let rightURL: URL
    public private(set) var merge: FileMerge
    private var modificationDates: [Side: Date] = [:]
    /// Why a side can't take blocks (read-only), or nil when it can.
    private var blockedReasons: [Side: String] = [:]
    /// Called after every change: a copied block, undo, redo, a save.
    public var onChange: (() -> Void)?
    /// Where copied blocks and saves are recorded for undo.
    public weak var history: OperationHistory?
    /// The comparison was closed: its unsaved blocks are gone.
    private var isClosed = false

    /// Reads both files; nil when either is not text or too large.
    public static func load(left: URL, right: URL) throws -> FileMergeSession? {
        guard let leftFile = try FileComparison.loadText(left),
              let rightFile = try FileComparison.loadText(right) else { return nil }
        return FileMergeSession(left: left, right: right, merge: FileMerge(left: leftFile, right: rightFile))
    }

    public init(left: URL, right: URL, merge: FileMerge) {
        leftURL = left
        rightURL = right
        self.merge = merge
        for side in [Side.left, .right] {
            let url = self.url(side)
            modificationDates[side] = FileComparison.modificationDate(of: url)
            if !FileComparison.isWritable(url) {
                blockedReasons[side] = String(
                    format: NSLocalizedString("“%@” is read-only, so no blocks can be copied into it.", comment: "Compare merge tooltip; file name"),
                    url.lastPathComponent
                )
            }
        }
    }

    public func url(_ side: Side) -> URL {
        side == .left ? leftURL : rightURL
    }

    public func blockedReason(into side: Side) -> String? {
        blockedReasons[side]
    }

    public func isModified(_ side: Side) -> Bool { merge.isModified(side) }
    public var hasChanges: Bool { merge.hasChanges }

    /// Copies block `index` into `target`, from the other file.
    public func copyHunk(at index: Int, to target: Side) {
        guard blockedReasons[target] == nil else { NSSound.beep(); return }
        guard merge.copyHunk(at: index, to: target) else { return }
        // Undone through the history, in turn with everything else; the
        // merge's own stack holds the text before and after.
        history?.record(HistoryStep(
            title: NSLocalizedString("Copy Block", comment: "Undo step name: a block copied in Compare Files"),
            owner: ObjectIdentifier(self),
            undo: { [weak self] in
                guard let self, !self.isClosed else { throw CancellationError() }
                if self.merge.undo() != nil { self.onChange?() }
            },
            redo: { [weak self] in
                guard let self, !self.isClosed else { throw CancellationError() }
                if self.merge.redo() != nil { self.onChange?() }
            }
        ))
        onChange?()
    }

    /// The comparison ends (closed, replaced, or its changes dropped): the
    /// unsaved blocks no longer exist, so their undo steps go. Saves stay
    /// undoable.
    public func close() {
        guard !isClosed else { return }
        isClosed = true
        onChange = nil
        history?.removeSteps(of: ObjectIdentifier(self))
    }

    /// Writes one side if it has unsaved changes. False when it could not
    /// be saved (an error, or the user kept a file another app changed).
    @discardableResult
    public func save(_ side: Side, window: NSWindow?) -> Bool {
        guard merge.isModified(side) else { return true }
        let url = url(side)
        var expected = modificationDates[side]
        // What the file held before, so the save can be undone. Compared
        // files are at most `FileComparison.maximumTextSize` (8 MB), so this
        // stays in memory.
        let previousData = try? Data(contentsOf: url.resolvingSymlinksInPath())
        let previousSaved = merge.savedFile(side)
        var written = Data()
        do {
            // Each question asked once: a file changed by another app, then
            // text its encoding can't store.
            while true {
                var file = merge.file(side)
                if let encoding = savingEncodings[side] { file = file.converted(to: encoding) }
                do {
                    written = try file.data()
                    try FileComparison.write(written, to: url, expectedModificationDate: expected)
                    break
                } catch FileComparison.SaveError.changedOnDisk where expected != nil {
                    guard Self.askToOverwrite(url) else { return false }
                    expected = nil
                } catch FileComparison.SaveError.notEncodable where savingEncodings[side] == nil {
                    guard askToSaveAsUTF8(url) else { return false }
                    savingEncodings[side] = .utf8
                }
            }
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(
                format: NSLocalizedString("“%@” could not be saved", comment: "Compare save error title; file name"),
                url.lastPathComponent
            )
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: NSLocalizedString("OK", comment: "Alert button"))
            alert.runModal()
            return false
        }
        modificationDates[side] = FileComparison.modificationDate(of: url)
        merge.markSaved(side)
        if let previousData {
            recordSave(side, url: url, before: (previousData, previousSaved), after: (written, merge.file(side)))
        }
        onChange?()
        return true
    }

    /// Undo of a save writes the earlier bytes back, redo the saved ones,
    /// both atomically; a file another app changed in between is only
    /// overwritten after asking. While the comparison is open, the side
    /// shows again whether its text differs from the file.
    private func recordSave(_ side: Side, url: URL, before: (data: Data, text: TextFile), after: (data: Data, text: TextFile)) {
        var expected = FileComparison.modificationDate(of: url)
        func put(_ version: (data: Data, text: TextFile), session: FileMergeSession?) throws {
            do {
                try FileComparison.write(version.data, to: url, expectedModificationDate: expected)
            } catch FileComparison.SaveError.changedOnDisk {
                guard Self.askToOverwrite(url) else { throw CancellationError() }
                try FileComparison.write(version.data, to: url)
            }
            expected = FileComparison.modificationDate(of: url)
            guard let session, !session.isClosed else { return }
            session.merge.setSaved(version.text, on: side)
            session.modificationDates[side] = expected
            session.onChange?()
        }
        history?.record(HistoryStep(
            title: String(format: NSLocalizedString("Save “%@”", comment: "Undo step name: a compared file saved; file name"), url.lastPathComponent),
            undo: { [weak self] in try put(before, session: self) },
            redo: { [weak self] in try put(after, session: self) }
        ))
    }

    /// Sides whose text is saved in another encoding than the file had.
    private var savingEncodings: [Side: String.Encoding] = [:]

    private func askToSaveAsUTF8(_ url: URL) -> Bool {
        #if DEBUG
        if let answer = ScriptedDialogAnswers.next("save as UTF-8") { return answer == "utf8" }
        #endif
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(
            format: NSLocalizedString("“%@” can’t keep its encoding", comment: "Compare save encoding title; file name"),
            url.lastPathComponent
        )
        alert.informativeText = NSLocalizedString("The copied text has characters that Latin-1 can’t store. Save the file as UTF-8 instead?", comment: "Compare save encoding text")
        alert.addButton(withTitle: NSLocalizedString("Save as UTF-8", comment: "Compare save encoding button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    private static func askToOverwrite(_ url: URL) -> Bool {
        #if DEBUG
        if let answer = ScriptedDialogAnswers.next("overwrite changed file") { return answer == "overwrite" }
        #endif
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(
            format: NSLocalizedString("“%@” was changed by another app", comment: "Compare save conflict title; file name"),
            url.lastPathComponent
        )
        alert.informativeText = NSLocalizedString("Saving replaces those changes with the merged text.", comment: "Compare save conflict text")
        alert.addButton(withTitle: NSLocalizedString("Save Anyway", comment: "Compare save conflict button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Before the comparison closes or shows other files: asks what to do
    /// with unsaved changes. True when it may go on (saved or discarded).
    public func confirmDiscard(window: NSWindow?) -> Bool {
        guard hasChanges else { return true }
        let modified = [Side.left, .right].filter { merge.isModified($0) }
        #if DEBUG
        // Test runs answer with save, dontSave or cancel.
        if let answer = ScriptedDialogAnswers.next("unsaved comparison") {
            switch answer {
            case "save": return modified.allSatisfy { save($0, window: window) }
            case "dontSave": return true
            default: return false
            }
        }
        #endif
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = modified.count == 1
            ? String(
                format: NSLocalizedString("Save the changes to “%@”?", comment: "Compare unsaved alert title; file name"),
                url(modified[0]).lastPathComponent
            )
            : NSLocalizedString("Save the changes to both compared files?", comment: "Compare unsaved alert title")
        alert.informativeText = NSLocalizedString("Blocks were copied in this comparison. Your changes are lost if you don’t save them.", comment: "Compare unsaved alert text")
        alert.addButton(withTitle: NSLocalizedString("Save", comment: "Compare unsaved alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Alert button"))
        let dontSave = alert.addButton(withTitle: NSLocalizedString("Don’t Save", comment: "Compare unsaved alert button"))
        dontSave.keyEquivalent = "d"
        dontSave.keyEquivalentModifierMask = [.command]
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            return modified.allSatisfy { save($0, window: window) }
        case .alertThirdButtonReturn:
            return true
        default:
            return false
        }
    }
}
