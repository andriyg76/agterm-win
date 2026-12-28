import Foundation
#if os(macOS)
import CoreServices
#elseif os(Windows)
import WinSDK
#endif

/// OpenerStaging keeps the private copies of files an `open` rule runs on or the user saves when they live on another
/// host: `<root>/<uuid>/<name>`, root and folder 0700, each copy kept an hour so the rule's program can still read it.
public struct OpenerStaging: Sendable {
    public static let retention: TimeInterval = 60 * 60

    public let root: URL
    private let now: @Sendable () -> Date

    /// defaultRoot is `agterm/open` in the user's caches directory.
    public static var defaultRoot: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("agterm", isDirectory: true).appendingPathComponent("open", isDirectory: true)
    }

    public init(root: URL = OpenerStaging.defaultRoot, now: @escaping @Sendable () -> Date = { Date() }) {
        self.root = root
        self.now = now
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case unsafeName
        case tooLarge
        case sizeMismatch
        case system(String)

        public var description: String {
            switch self {
            case .unsafeName: "the offered name is not a plain file name"
            case .tooLarge: "the offered file is over the copy limit for its name"
            case .sizeMismatch: "the file did not arrive at its offered size"
            case .system(let message): message
            }
        }
    }

    /// stage writes `data`, received for a file offered as `name` of `size` bytes, and returns the copy's path. The
    /// name and size are another host's word: a name `LinkPolicy.isSnapshotName` refuses, a size
    /// past `LinkPolicy.snapshotBytes`, or bytes of another length stage nothing. A copy no page shows is quarantined, so
    /// macOS checks a script or an app package from the other host before running it. A copy to `save` may be up to
    /// `LinkPolicy.saveBytes` and is always quarantined.
    public func stage(name: String, data: Data, size: Int, save: Bool = false) throws -> String {
        guard LinkPolicy.isSnapshotName(name) else { throw Failure.unsafeName }
        guard size >= 0, size <= (save ? LinkPolicy.saveBytes : LinkPolicy.snapshotBytes(forFileName: name)) else { throw Failure.tooLarge }
        guard data.count == size else { throw Failure.sizeMismatch }
        do {
            try PasteStaging.prepareRoot(root)
        } catch let failure as PasteStaging.Failure {
            throw Failure.system(failure.description)
        }
        sweep()
        let folder = root.path + "/" + Foundation.UUID().uuidString
        #if os(Windows)
        let made = _mkdir(folder)
        #else
        let made = mkdir(folder, 0o700)
        #endif
        guard made == 0 else { throw Failure.system("cannot create \(folder): \(PasteStaging.errorText())") }
        let path = folder + "/" + name
        do {
            #if os(Windows)
            let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | _O_BINARY, 0o600)
            #else
            let fd = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            #endif
            guard fd >= 0 else { throw Failure.system("cannot create \(path): \(PasteStaging.errorText())") }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            do {
                try handle.write(contentsOf: data)
            } catch {
                throw Failure.system("cannot write \(path): \(error.localizedDescription)")
            }
            if save || LinkPolicy.previewBytes(forFileName: name) == nil { try quarantine(path) }
            return path
        } catch {
            try? FileManager.default.removeItem(atPath: folder)
            throw error
        }
    }

    /// save writes the copy at `path` to `destination`, replacing a file there. The new file is written and quarantined
    /// beside it first, so a failure leaves `destination` as it was.
    public func save(_ path: String, to destination: URL) throws {
        #if os(Windows)
        // rename refuses an existing destination here; MoveFileEx would refuse a folder only after its retries
        var isFolder: ObjCBool = false
        if FileManager.default.fileExists(atPath: destination.path, isDirectory: &isFolder), isFolder.boolValue {
            throw Failure.system("cannot write \(destination.path): it is a folder")
        }
        do {
            try WindowsFileReplace.replace(destination, with: Data(contentsOf: URL(fileURLWithPath: path)))
            try quarantine(destination.path)
        } catch let failure as Failure {
            throw failure
        } catch let failure as WindowsFileReplace.Failure {
            throw Failure.system(failure.message)
        } catch {
            throw Failure.system(error.localizedDescription)
        }
        #else
        let files = FileManager.default
        do {
            let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
            defer { try? files.removeItem(at: folder) }
            let file = folder.appendingPathComponent(destination.lastPathComponent)
            try Data(contentsOf: URL(fileURLWithPath: path)).write(to: file)
            try quarantine(file.path)
            // on Linux `replaceItemAt` loses the file it replaces
            guard rename(file.path, destination.path) == 0 else {
                throw Failure.system("cannot write \(destination.path): \(PasteStaging.errorText())")
            }
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.system(error.localizedDescription)
        }
        #endif
    }

    private func quarantine(_ path: String) throws {
        #if os(macOS)
        var url = URL(fileURLWithPath: path)
        var values = URLResourceValues()
        values.quarantineProperties = [kLSQuarantineAgentNameKey as String: "agterm",
                                       kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String]
        do {
            try url.setResourceValues(values)
        } catch {
            throw Failure.system("cannot quarantine \(path): \(error.localizedDescription)")
        }
        #elseif os(Windows)
        // the Mark of the Web, Internet zone and no host address, so SmartScreen and Office check the file before opening
        // it; a volume without alternate data streams (FAT, a network share) keeps the file unmarked
        // through Win32: Foundation writes a file by replacing it, and a stream cannot be replaced that way
        let stream = (path + ":Zone.Identifier").withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_WRITE), 0, nil, DWORD(CREATE_ALWAYS), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard let stream, stream != INVALID_HANDLE_VALUE else { return }
        defer { CloseHandle(stream) }
        let mark = Array("[ZoneTransfer]\r\nZoneId=3\r\n".utf8)
        var written: DWORD = 0
        _ = mark.withUnsafeBytes { WriteFile(stream, $0.baseAddress, DWORD($0.count), &written, nil) }
        #endif
    }

    /// sweep removes copies older than `retention`, and nothing under a root that is not this user's private folder.
    public func sweep() {
        guard PasteStaging.isPrivateDirectory(root.path) else { return }
        PasteStaging.prune(root, before: now().addingTimeInterval(-Self.retention))
    }

    /// remove deletes the folder holding the copy at `path`, and nothing that is not a copy staged here.
    public func remove(_ path: String) {
        let folder = (path as NSString).deletingLastPathComponent
        guard (folder as NSString).deletingLastPathComponent == root.path, PasteStaging.isPrivateDirectory(root.path),
              Foundation.UUID(uuidString: (folder as NSString).lastPathComponent) != nil else { return }
        try? FileManager.default.removeItem(atPath: folder)
    }
}
