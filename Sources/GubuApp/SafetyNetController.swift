import AppKit
import GubuCore
import GubuUI

/// Safety Net for the main window: before each command typed into any Gubu
/// terminal (each Return), the folder of every tab with Safety Net on is
/// kept as an APFS clone. A command that changes the folder becomes a step
/// in the undo history, named after the command; Undo puts the whole folder
/// back, Redo brings the command's result back.
///
/// When is a command over? Its step waits, watching the folder, until the
/// same terminal gets its next Return (or closes). The first change seen in
/// that time puts the step into the history right away, so ⌘Z works while
/// a long command is still running. A step that saw no change by then was
/// empty: its snapshot is deleted and it never shows up.
///
/// Snapshots belong to the terminal session the Return was typed in: when
/// it ends, they and their steps go.
@MainActor
final class SafetyNetController {
    private let history: OperationHistory
    /// Every folder tab of the window.
    private let models: () -> [BrowserModel]
    /// Shows a short note in the status bars; nil takes it away.
    var onNote: ((String?) -> Void)?

    /// The snapshot taken for one Return and one folder.
    @MainActor
    private final class Step {
        let folder: URL
        let session: ObjectIdentifier
        let command: String
        let before: SafetyNetSnapshot
        /// The folder as it was before Undo, for Redo.
        var after: SafetyNetSnapshot?
        var watcher: SafetyNetChangeWatcher?
        var isComparing = false
        var compareAgain = false

        init(folder: URL, session: ObjectIdentifier, command: String, before: SafetyNetSnapshot) {
            self.folder = folder
            self.session = session
            self.command = command
            self.before = before
        }

        var snapshots: [SafetyNetSnapshot] { [before] + (after.map { [$0] } ?? []) }
    }

    /// Steps still waiting for a change.
    private var pending: [Step] = []
    /// Steps in the history, oldest first.
    private var recorded: [Step] = []
    /// The folder each protected tab showed when last looked at.
    private var protectedFolders: [ObjectIdentifier: URL] = [:]
    private var noteWork: DispatchWorkItem?
    private var spaceTimer: Timer?
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []

    /// How long Return may wait for the snapshots before it goes on anyway.
    static let longestHold: Duration = .seconds(2)

    init(history: OperationHistory, models: @escaping () -> [BrowserModel]) {
        self.history = history
        self.models = models
        let leftovers = SafetyNetSnapshot.claimLeftovers()
        Task.detached(priority: .utility) {
            for path in leftovers { try? FileManager.default.removeItem(atPath: path) }
        }
        TerminalSession.beforeCommand = { [weak self] session, command, done in
            guard let self else { return done() }
            self.beforeCommand(in: session, command: command, done: done)
        }
        observers.append(NotificationCenter.default.addObserver(forName: TerminalSession.didEndNotification, object: nil, queue: .main) { [weak self] note in
            let session = (note.object as AnyObject?).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                guard let session else { return }
                self?.sessionEnded(session)
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: .gubuBrowserModelDidChange, object: nil, queue: .main) { [weak self] note in
            let model = note.object as? BrowserModel
            MainActor.assumeIsolated {
                guard let model else { return }
                self?.modelChanged(model)
            }
        })
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    // MARK: - Switching on and off

    /// Switches Safety Net on or off for a tab. A folder it cannot protect
    /// is explained in a sheet.
    func toggle(_ model: BrowserModel, in window: NSWindow?) {
        if model.isSafetyNetOn {
            model.isSafetyNetOn = false
            protectedFolders[ObjectIdentifier(model)] = nil
            return
        }
        let refusal: SafetyNet.Refusal? = Self.isLocal(model)
            ? SafetyNet.refusal(for: model.directory)
            : .notLocal
        if let refusal {
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = String(format: NSLocalizedString("Safety Net can’t be switched on for “%@”", comment: "Alert title; %@ is a folder name"), model.displayName)
            alert.informativeText = refusal.errorDescription ?? ""
            if let window { alert.beginSheetModal(for: window) } else { alert.runModal() }
            return
        }
        guard UserDefaults.standard.bool(forKey: Self.warningAcceptedKey) else {
            confirmFirstUse(model, in: window)
            return
        }
        switchOn(model)
    }

    private static let warningAcceptedKey = "Gubu.safetyNetWarningAccepted"

    private func switchOn(_ model: BrowserModel) {
        protectedFolders[ObjectIdentifier(model)] = model.directory.standardizedFileURL
        model.isSafetyNetOn = true
    }

    /// The first time Safety Net is switched on, it says what Undo does and
    /// that the feature is experimental; it switches on only when confirmed.
    private func confirmFirstUse(_ model: BrowserModel, in window: NSWindow?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = NSLocalizedString("Safety Net is experimental", comment: "First-use alert title")
        alert.informativeText = NSLocalizedString("Safety Net is a first idea, still being tested.\n\nUndo puts the whole folder back to the moment you pressed Return. Anything changed there in the meantime from somewhere else (Gubu itself, another terminal, Finder or another app) is lost with it.", comment: "First-use alert text")
        alert.addButton(withTitle: NSLocalizedString("Switch On", comment: "First-use alert button"))
        alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "Button"))
        let handle: (NSApplication.ModalResponse) -> Void = { [weak self, weak model] response in
            guard response == .alertFirstButtonReturn, let self, let model else { return }
            UserDefaults.standard.set(true, forKey: Self.warningAcceptedKey)
            self.switchOn(model)
        }
        if let window { alert.beginSheetModal(for: window, completionHandler: handle) } else { handle(alert.runModal()) }
    }

    static func isLocal(_ model: BrowserModel) -> Bool {
        !model.isRemote && !model.isArchive && !model.isSearchResults && model.directory.isFileURL
    }

    /// A protected tab went to another folder: protection follows it if it
    /// can, and goes off with a note if not.
    private func modelChanged(_ model: BrowserModel) {
        guard model.isSafetyNetOn else { return }
        let key = ObjectIdentifier(model)
        let folder = model.directory.standardizedFileURL
        guard protectedFolders[key] != folder else { return }
        protectedFolders[key] = folder
        let refusal = Self.isLocal(model) ? SafetyNet.volumeRefusal(for: folder) : .notLocal
        guard let refusal else { return }
        model.isSafetyNetOn = false
        protectedFolders[key] = nil
        showNote(String(format: NSLocalizedString("Safety Net is off for “%1$@”: %2$@", comment: "Status bar note; folder name, then the reason"), model.displayName, Self.shortReason(refusal)))
    }

    private static func shortReason(_ refusal: SafetyNet.Refusal) -> String {
        switch refusal {
        case .notLocal: return NSLocalizedString("not a folder on this Mac", comment: "Short Safety Net refusal")
        case .cloud: return NSLocalizedString("synced by a cloud service", comment: "Short Safety Net refusal")
        case .notAPFS: return NSLocalizedString("the volume is not APFS", comment: "Short Safety Net refusal")
        case .tooManyItems(let limit):
            return String(format: NSLocalizedString("more than %@ items", comment: "Short Safety Net refusal; %@ is a formatted number"), NumberFormatter.localizedString(from: NSNumber(value: limit), number: .decimal))
        case .notAFolder, .noSnapshotPlace: return NSLocalizedString("no snapshots possible there", comment: "Short Safety Net refusal")
        }
    }

    // MARK: - Before a command

    /// What one snapshot attempt gave, off the main thread.
    private struct Outcome: Sendable {
        let folder: URL
        var snapshot: SafetyNetSnapshot?
        var eventID: UInt64 = 0
        var refusal: SafetyNet.Refusal?
    }

    private func beforeCommand(in session: TerminalSession, command: String, done: @escaping @MainActor @Sendable () -> Void) {
        let sessionID = ObjectIdentifier(session)
        // The previous command of this terminal changed nothing.
        for step in pending where step.session == sessionID { discard(step) }

        var folders: [URL] = []
        for model in models() where model.isSafetyNetOn && Self.isLocal(model) {
            let folder = model.directory.standardizedFileURL
            if !folders.contains(folder) { folders.append(folder) }
        }
        guard !folders.isEmpty else { return done() }
        makeRoom(onVolumesOf: folders)
        let targets = folders

        Task { @MainActor in
            try? await Task.sleep(for: Self.longestHold)
            done()
        }
        Task { @MainActor [weak self] in
            let outcomes = await Task.detached(priority: .userInitiated) { Self.takeSnapshots(of: targets) }.value
            self?.started(outcomes, session: sessionID, command: command)
            done()
        }
    }

    private nonisolated static func takeSnapshots(of folders: [URL]) -> [Outcome] {
        folders.map { folder in
            var outcome = Outcome(folder: folder)
            // The folder may have grown since Safety Net was switched on.
            if SafetyNet.itemCount(of: folder, upTo: SafetyNet.itemLimit) > SafetyNet.itemLimit {
                outcome.refusal = .tooManyItems(SafetyNet.itemLimit)
                return outcome
            }
            // Taken before the clone: a change made in between is compared
            // against the clone, which may already hold it.
            outcome.eventID = SafetyNet.currentEventID
            do {
                outcome.snapshot = try SafetyNetSnapshot.take(of: folder)
            } catch let refusal as SafetyNet.Refusal {
                outcome.refusal = refusal
            } catch {
                outcome.refusal = .noSnapshotPlace
            }
            return outcome
        }
    }

    private func started(_ outcomes: [Outcome], session: ObjectIdentifier, command: String) {
        for outcome in outcomes {
            if let refusal = outcome.refusal {
                for model in models() where model.isSafetyNetOn && model.directory.standardizedFileURL == outcome.folder {
                    model.isSafetyNetOn = false
                    protectedFolders[ObjectIdentifier(model)] = nil
                    showNote(String(format: NSLocalizedString("Safety Net is off for “%1$@”: %2$@", comment: "Status bar note; folder name, then the reason"), model.displayName, Self.shortReason(refusal)))
                }
                continue
            }
            guard let snapshot = outcome.snapshot else { continue }
            let step = Step(folder: outcome.folder, session: session, command: command, before: snapshot)
            pending.append(step)
            step.watcher = SafetyNetChangeWatcher(folder: outcome.folder, since: outcome.eventID) { [weak self, weak step] in
                Task { @MainActor in
                    guard let step else { return }
                    self?.folderMayHaveChanged(step)
                }
            }
        }
    }

    // MARK: - After a command

    /// FSEvents saw something below the folder: compare it with the snapshot.
    private func folderMayHaveChanged(_ step: Step) {
        guard pending.contains(where: { $0 === step }) else { return }
        if step.isComparing {
            step.compareAgain = true
            return
        }
        step.isComparing = true
        let folder = step.folder
        let tree = step.before.tree
        Task { @MainActor [weak self] in
            let changed = await Task.detached(priority: .utility) { SafetyNet.differs(folder, from: tree) }.value
            step.isComparing = false
            guard let self, self.pending.contains(where: { $0 === step }) else { return }
            if changed {
                self.record(step)
            } else if step.compareAgain {
                step.compareAgain = false
                self.folderMayHaveChanged(step)
            }
        }
    }

    private func record(_ step: Step) {
        pending.removeAll { $0 === step }
        step.watcher?.stop()
        step.watcher = nil
        recorded.append(step)

        let historyStep = HistoryStep(
            title: Self.title(command: step.command, folder: step.folder),
            owner: ObjectIdentifier(step),
            undo: { [weak self, weak step] in
                guard let self, let step else { return }
                try self.undo(step)
            },
            redo: { [weak self, weak step] in
                guard let self, let step else { return }
                try self.redo(step)
            }
        )
        historyStep.onDiscard = { [weak self, weak step] in
            guard let self, let step else { return }
            self.forget(step)
        }
        history.record(historyStep)
        startSpaceTimer()
    }

    /// "“mv *.jpg Sorted” in Photos", or "Terminal Step in Photos" when the
    /// command is not known.
    static func title(command: String, folder: URL) -> String {
        let name = folder.lastPathComponent.isEmpty ? "/" : folder.lastPathComponent
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return String(format: NSLocalizedString("Terminal Step in %@", comment: "Undo step of a terminal command whose text is not known; %@ is a folder name"), name)
        }
        let short = trimmed.count > 40 ? String(trimmed.prefix(39)) + "…" : trimmed
        return String(format: NSLocalizedString("“%1$@” in %2$@", comment: "Undo step of a terminal command; the command, then the folder name"), short, name)
    }

    private func undo(_ step: Step) throws {
        discardPending(on: step.folder)
        // The state now, for Redo. A folder the command deleted comes back
        // empty on Redo.
        if !FileManager.default.fileExists(atPath: step.folder.path) {
            try FileManager.default.createDirectory(at: step.folder, withIntermediateDirectories: true)
        }
        let current = try SafetyNetSnapshot.take(of: step.folder)
        if let old = step.after { Self.delete([old]) }
        step.after = current
        try SafetyNet.restore(step.folder, from: step.before.tree)
    }

    private func redo(_ step: Step) throws {
        guard let after = step.after else { return }
        discardPending(on: step.folder)
        try SafetyNet.restore(step.folder, from: after.tree)
    }

    /// Undo and Redo change the folder themselves: steps still waiting on it
    /// would take that for their command's change.
    private func discardPending(on folder: URL) {
        for step in pending where step.folder == folder { discard(step) }
    }

    /// A waiting step that stays empty.
    private func discard(_ step: Step) {
        step.watcher?.stop()
        step.watcher = nil
        pending.removeAll { $0 === step }
        Self.delete(step.snapshots)
    }

    /// The history let go of a step.
    private func forget(_ step: Step, now: Bool = false) {
        recorded.removeAll { $0 === step }
        if now {
            step.snapshots.forEach { $0.delete() }
        } else {
            Self.delete(step.snapshots)
        }
        if recorded.isEmpty { spaceTimer?.invalidate(); spaceTimer = nil }
    }

    private static func delete(_ snapshots: [SafetyNetSnapshot]) {
        Task.detached(priority: .utility) { snapshots.forEach { $0.delete() } }
    }

    // MARK: - Terminals ending

    private func sessionEnded(_ session: ObjectIdentifier) {
        for step in pending where step.session == session { discard(step) }
        for step in recorded where step.session == session {
            history.removeSteps(of: ObjectIdentifier(step))
        }
    }

    /// The app quits: every snapshot goes now.
    func deleteAll() {
        for step in pending { discard(step) }
        for step in recorded {
            step.snapshots.forEach { $0.delete() }
        }
        recorded.removeAll()
        SafetyNetSnapshot.deleteLeftovers()
    }

    /// Whether the step Undo (or Redo) would take next is a Safety Net step;
    /// those are taken back even while a terminal has the keyboard.
    func ownsNext(undo: Bool) -> Bool {
        guard let owner = undo ? history.undoOwner : history.redoOwner else { return false }
        return recorded.contains { ObjectIdentifier($0) == owner }
    }

    // MARK: - Disk space

    /// While space is low on a volume, its oldest snapshots are deleted, and
    /// a note says so.
    private func makeRoom(onVolumesOf folders: [URL]) {
        var replaced = false
        var checked: [NSObject] = []
        for folder in folders {
            guard let volume = Self.volume(of: folder), !checked.contains(volume) else { continue }
            checked.append(volume)
            while let free = SafetyNet.availableSpace(at: folder), free < SafetyNet.lowSpaceThreshold,
                  let oldest = recorded.first(where: { Self.volume(of: $0.folder) == volume }) {
                // Deleted at once, so the free space can be measured again.
                recorded.removeAll { $0 === oldest }
                oldest.snapshots.forEach { $0.delete() }
                history.removeSteps(of: ObjectIdentifier(oldest))
                replaced = true
            }
        }
        if replaced {
            showNote(NSLocalizedString("Safety Net: older snapshots are being replaced, disk space is low", comment: "Status bar note"))
        }
    }

    private static func volume(of url: URL) -> NSObject? {
        (try? url.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
    }

    /// While there are snapshots, space is also checked now and then: a long
    /// command can fill the disk without a new Return.
    private func startSpaceTimer() {
        guard spaceTimer == nil else { return }
        spaceTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.makeRoom(onVolumesOf: self.recorded.map(\.folder))
            }
        }
    }

    // MARK: - Note

    private func showNote(_ text: String) {
        onNote?(text)
        noteWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.onNote?(nil) }
        }
        noteWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
    }

    // MARK: - Tests

    /// The number of steps waiting and in the history, for tests.
    var testCounts: (pending: Int, recorded: Int) { (pending.count, recorded.count) }
}
