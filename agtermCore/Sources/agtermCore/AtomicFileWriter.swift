import Foundation

/// AtomicFileWriter puts whole files in place for the stores that persist state as JSON (`PersistenceStore`,
/// `RecentClosedStore`). The default writes at once on the caller's thread; agterm-server installs one that writes on
/// a queue of its own, so a disk that takes a second to sync never holds its main actor.
public protocol AtomicFileWriter: AnyObject, Sendable {
    /// write puts `data` at `url` atomically, or queues it to be. A queued write throws nothing: its failure is
    /// reported where it happens and read through `failed`.
    func write(_ data: Data, to url: URL) throws
    /// pending is the newest content queued for `url` and not yet on disk, which a read must prefer to the file.
    func pending(_ url: URL) -> Data?
    /// flush waits until every write queued so far is done and reports whether the last one of `url` landed.
    func flush(_ url: URL) -> Bool
    /// failed reports whether the last finished write of `url` failed.
    func failed(_ url: URL) -> Bool
}

/// DirectFileWriter writes on the caller's thread, as the stores always did.
public final class DirectFileWriter: AtomicFileWriter {
    public static let shared = DirectFileWriter()

    public func write(_ data: Data, to url: URL) throws {
        try data.writeAtomically(to: url)
    }

    public func pending(_ url: URL) -> Data? { nil }

    public func flush(_ url: URL) -> Bool { true }

    public func failed(_ url: URL) -> Bool { false }
}
