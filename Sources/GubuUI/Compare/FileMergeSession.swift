import AppKit
import GubuCore

/// Two compared files whose blocks can be copied across, for the Compare
/// Files window and the comparison in the preview areas. Holds the changes
/// in memory until a side is saved, with undo and redo per copied block.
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
    public var canUndo: Bool { merge.canUndo }
    public var canRedo: Bool { merge.canRedo }

    /// Copies block `index` into `target`, from the other file.
    public func copyHunk(at index: Int, to target: Side) {
        guard blockedReasons[target] == nil else { NSSound.beep(); return }
        if merge.copyHunk(at: index, to: target) { onChange?() }
    }

    public func undo() {
        if merge.undo() != nil { onChange?() }
    }

    public func redo() {
        if merge.redo() != nil { onChange?() }
    }

    /// Writes one side if it has unsaved changes. False when it could not
    /// be saved (an error, or the user kept a file another app changed).
    @discardableResult
    public func save(_ side: Side, window: NSWindow?) -> Bool {
        guard merge.isModified(side) else { return true }
        let url = url(side)
        var expected = modificationDates[side]
        do {
            // Each question asked once: a file changed by another app, then
            // text its encoding can't store.
            while true {
                var file = merge.file(side)
                if let encoding = savingEncodings[side] { file = file.converted(to: encoding) }
                do {
                    try FileComparison.save(file, to: url, expectedModificationDate: expected)
                    break
                } catch FileComparison.SaveError.changedOnDisk where expected != nil {
                    guard askToOverwrite(url) else { return false }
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
        onChange?()
        return true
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

    private func askToOverwrite(_ url: URL) -> Bool {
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
