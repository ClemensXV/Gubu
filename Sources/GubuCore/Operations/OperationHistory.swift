import Foundation

/// A step in the undo history that is not a file operation, such as a
/// block copied in Compare Files or a compared file saved. It is undone and
/// redone at once, on the main thread; a thrown error leaves it where it was.
@MainActor
public final class HistoryStep {
    public let title: String
    /// Who made the step, so its steps can be dropped together when they no
    /// longer exist (a comparison closed without saving). Nil for steps that
    /// stay.
    public let owner: ObjectIdentifier?
    /// Called when the history forgets the step (too many steps, a new step
    /// after an undo, its owner gone), to free what it keeps.
    public var onDiscard: (@MainActor () -> Void)?
    private let undoAction: @MainActor () throws -> Void
    private let redoAction: @MainActor () throws -> Void

    public init(title: String, owner: ObjectIdentifier? = nil,
                undo: @escaping @MainActor () throws -> Void,
                redo: @escaping @MainActor () throws -> Void) {
        self.title = title
        self.owner = owner
        undoAction = undo
        redoAction = redo
    }

    func perform(forward: Bool) throws {
        try (forward ? redoAction : undoAction)()
    }
}

/// Undo and redo stacks for everything Gubu can take back: file operations
/// and other steps (`HistoryStep`), in the order they happened. Undo always
/// takes back the most recent one, whatever kind it is.
///
/// The stacks are managed here rather than through `UndoManager` because
/// undoing a transfer is asynchronous: `UndoManager` only accepts the matching
/// redo registration while its synchronous undo handler is running, which an
/// `await` cannot satisfy. Two plain stacks keep the model obvious.
@MainActor
public final class OperationHistory {
    private enum Entry {
        case operation(FileOperationRecord)
        case step(HistoryStep)

        @MainActor var title: String {
            switch self {
            case .operation(let record): return record.title
            case .step(let step): return step.title
            }
        }

        @MainActor var owner: ObjectIdentifier? {
            if case .step(let step) = self { return step.owner }
            return nil
        }

        @MainActor func discard() {
            if case .step(let step) = self { step.onDiscard?() }
        }
    }
    private var undoStack: [Entry] = []
    private var redoStack: [Entry] = []
    private let performer = OperationUndo()
    private var isBusy = false

    /// How many steps are remembered before the oldest is dropped.
    public var limit = 50

    public var onChange: (() -> Void)?
    public var onError: ((Error) -> Void)?

    public init() {}

    public var canUndo: Bool { !isBusy && !undoStack.isEmpty }
    public var canRedo: Bool { !isBusy && !redoStack.isEmpty }
    public var undoTitle: String {
        undoStack.last.map {
            String(format: NSLocalizedString("Undo %@", comment: "Edit menu item; argument is the operation name"), $0.title)
        } ?? NSLocalizedString("Undo", comment: "Edit menu item")
    }
    public var redoTitle: String {
        redoStack.last.map {
            String(format: NSLocalizedString("Redo %@", comment: "Edit menu item; argument is the operation name"), $0.title)
        } ?? NSLocalizedString("Redo", comment: "Edit menu item")
    }

    /// Remembers a finished operation. Any new operation clears the redo stack.
    public func record(_ record: FileOperationRecord) {
        guard !record.pairs.isEmpty, !isBusy else { return }
        push(.operation(record))
    }

    /// Remembers a step that is not a file operation.
    public func record(_ step: HistoryStep) {
        push(.step(step))
    }

    /// Drops every step of `owner` from both stacks: what it did is gone.
    public func removeSteps(of owner: ObjectIdentifier) {
        let dropped = (undoStack + redoStack).filter { $0.owner == owner }
        guard !dropped.isEmpty else { return }
        undoStack.removeAll { $0.owner == owner }
        redoStack.removeAll { $0.owner == owner }
        dropped.forEach { $0.discard() }
        onChange?()
    }

    /// Who made the step Undo would take back next (nil for a file operation).
    public var undoOwner: ObjectIdentifier? { undoStack.last?.owner }
    /// Who made the step Redo would bring back next.
    public var redoOwner: ObjectIdentifier? { redoStack.last?.owner }

    /// The titles of the steps, oldest first, for tests.
    public var undoTitles: [String] { undoStack.map(\.title) }

    private func push(_ entry: Entry) {
        undoStack.append(entry)
        var dropped: [Entry] = []
        if undoStack.count > limit {
            dropped += undoStack.prefix(undoStack.count - limit)
            undoStack.removeFirst(undoStack.count - limit)
        }
        dropped += redoStack
        redoStack.removeAll()
        dropped.forEach { $0.discard() }
        onChange?()
    }

    public func undo() { step(forward: false) }

    public func redo() { step(forward: true) }

    public func clear() {
        let dropped = undoStack + redoStack
        undoStack.removeAll()
        redoStack.removeAll()
        dropped.forEach { $0.discard() }
        onChange?()
    }

    private func step(forward: Bool) {
        guard !isBusy else { return }
        let entry: Entry?
        if forward {
            entry = redoStack.popLast()
        } else {
            entry = undoStack.popLast()
        }
        guard let entry else { return }

        let record: FileOperationRecord
        switch entry {
        case .step(let step):
            do {
                try step.perform(forward: forward)
                if forward { undoStack.append(entry) } else { redoStack.append(entry) }
            } catch {
                if forward { redoStack.append(entry) } else { undoStack.append(entry) }
                // Cancelled by the user (a question answered with Cancel).
                if !(error is CancellationError) { onError?(error) }
            }
            onChange?()
            return
        case .operation(let operation):
            record = operation
        }

        isBusy = true
        onChange?()

        Task {
            do {
                // Every record is stored in the direction opposite to the one
                // it will be applied in: it is either an inverse produced by a
                // previous undo, or the operation itself. Applying it backwards
                // therefore always moves one step in the direction the user
                // asked for, and the result is the inverse for the other stack.
                let result = try await performer.perform(record, forward: false)
                if forward {
                    undoStack.append(.operation(result))
                } else {
                    redoStack.append(.operation(result))
                }
            } catch {
                // The step did not complete: put it back where it came from.
                if forward {
                    redoStack.append(.operation(record))
                } else {
                    undoStack.append(.operation(record))
                }
                onError?(error)
            }
            isBusy = false
            onChange?()
        }
    }
}
