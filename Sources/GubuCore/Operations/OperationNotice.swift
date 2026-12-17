import Foundation

/// Something a file operation has to tell the user once it has run: what
/// failed, and on which item. The UI turns it into an alert; tests read it.
public enum OperationNotice: Sendable, Equatable {
    /// A copy or move finished, but `count` items failed; the first is named.
    case transferFailed(count: Int, name: String, reason: String)
    /// Undoing a cancelled move could not put everything back.
    case moveBackFailed(name: String, reason: String)
    /// Taking back a cancelled copy could not trash everything.
    case copyTakeBackFailed(name: String, reason: String)
    /// The finished part of a cancelled folder copy could not be kept.
    case unfinishedFolderNotKept(reason: String)
    /// Deleting on a server: `count` items failed; the first is named.
    case deleteFailed(count: Int, name: String, reason: String)
    /// Extracting from an open archive: `count` items failed.
    case extractFailed(count: Int, name: String, reason: String)
    /// Uploading to a server: `count` items failed.
    case uploadFailed(count: Int, name: String, reason: String)
    /// Downloading from a server: `count` items failed.
    case downloadFailed(count: Int, name: String, reason: String)
}

/// The part of every question protocol that reports back.
@MainActor
public protocol OperationNoticing: AnyObject {
    func tell(_ notice: OperationNotice)
}
