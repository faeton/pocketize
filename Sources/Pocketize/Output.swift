import CryptoKit
import Foundation

/// Marks files Pocketize wrote, so it only ever reuses or replaces its own outputs.
///
/// Stored as an extended attribute on the output: which source it came from, that
/// source's size and modification time, and the settings used. A file without this
/// tag is treated as the user's, and is never overwritten.
struct Provenance: Codable, Equatable {
    static let attribute = "io.github.faeton.pocketize.source"

    let source: String
    let sourceSize: Int64
    let sourceModified: Double
    let settings: String
    /// Hash of the original's first and last 64 KB. Lets a copy be matched to its
    /// original after the folder moves; nil in tags from before it was added.
    let sourceDigest: String?

    /// Reads the original (size, date, 128 KB for the digest): call off the main thread.
    init(source: URL, settings: String) {
        let values = try? source.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        self.source = source.resolvingSymlinksInPath().path
        sourceSize = Int64(values?.fileSize ?? 0)
        sourceModified = values?.contentModificationDate?.timeIntervalSince1970.rounded() ?? 0
        self.settings = settings
        sourceDigest = Self.digest(of: source)
    }

    private static func digest(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let chunk = 65_536
        guard let head = try? handle.read(upToCount: chunk),
              let end = try? handle.seekToEnd()
        else { return nil }
        var hasher = SHA256()
        hasher.update(data: head)
        if end > UInt64(chunk) {
            try? handle.seek(toOffset: max(UInt64(chunk), end - UInt64(chunk)))
            if let tail = try? handle.read(upToCount: chunk) { hasher.update(data: tail) }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func read(_ url: URL) -> Provenance? {
        let size = getxattr(url.path, attribute, nil, 0, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return nil }
        var data = Data(count: size)
        let read = data.withUnsafeMutableBytes {
            getxattr(url.path, attribute, $0.baseAddress, size, 0, XATTR_NOFOLLOW)
        }
        guard read == size else { return nil }
        return try? JSONDecoder().decode(Provenance.self, from: data)
    }

    /// Same original: the same path, or (after the folder was moved or copied, xattrs
    /// and all) a file with the same name, size, date and content digest.
    func isSameSource(as other: Provenance) -> Bool {
        if source == other.source { return true }
        guard let digest = sourceDigest, digest == other.sourceDigest else { return false }
        return sourceSize > 0
            && sourceSize == other.sourceSize
            && sourceModified == other.sourceModified
            && (source as NSString).lastPathComponent == (other.source as NSString).lastPathComponent
    }

    /// An up-to-date output of this original made with these settings.
    func isCurrent(for wanted: Provenance) -> Bool {
        isSameSource(as: wanted)
            && sourceSize == wanted.sourceSize
            && sourceModified == wanted.sourceModified
            && settings == wanted.settings
            && (sourceDigest == nil || wanted.sourceDigest == nil || sourceDigest == wanted.sourceDigest)
    }

    func write(to url: URL) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        _ = data.withUnsafeBytes {
            setxattr(url.path, Self.attribute, $0.baseAddress, data.count, 0, XATTR_NOFOLLOW)
        }
    }
}

/// Picks where a job's output goes without ever clobbering a file Pocketize doesn't own.
enum Destination {
    enum Decision {
        /// A matching, up-to-date output already exists. `retag`: its tag should be
        /// (re)written, applied by the caller once the name is reserved.
        case reuse(URL, retag: Bool)
        /// Write here; `replacing` is true only when the existing file is our own stale output.
        case write(URL, replacing: Bool)
        case none(String)
    }

    /// - Parameters:
    ///   - alternates: where an output of this source may also already be (the other
    ///     placement, after a settings change or an Automatic decision that flipped).
    ///     Only an up-to-date copy there is reused; nothing is written there.
    ///   - reserved: lowercased paths claimed this session (APFS is usually
    ///     case-insensitive), mapped to the source that claimed them.
    ///   - adoptLegacy: whether an untagged file at the preferred path may be treated
    ///     as an output of an older Pocketize version. Only used for the dedicated
    ///     output subfolder with a non-empty suffix (older versions always had one),
    ///     and only with the exact expected name.
    ///   - legacyIsUsable: validates such a file (non-empty, kept its audio, …).
    static func resolve(
        preferred: URL,
        alternates: [URL],
        provenance: Provenance,
        reserved: [String: String],
        adoptLegacy: Bool,
        legacyIsUsable: (URL) -> Bool
    ) -> Decision {
        func names(for url: URL) -> [URL] {
            let dir = url.deletingLastPathComponent()
            let stem = url.deletingPathExtension().lastPathComponent
            let ext = url.pathExtension
            return (1...99).map { dir.appendingPathComponent($0 == 1 ? "\(stem).\(ext)" : "\(stem)-\(Int($0)).\(ext)") }
        }
        func claimedByOther(_ url: URL) -> Bool {
            reserved[url.path.lowercased()].map { $0 != provenance.source } ?? false
        }
        func isRegularFile(_ url: URL) -> Bool? {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return nil }
            return info.st_mode & S_IFMT == S_IFREG
        }
        /// Reuses an up-to-date tagged copy, re-pointing its tag if the original moved.
        /// Nothing is written here: resolving runs in parallel, so the caller applies it.
        func reuse(_ url: URL, _ existing: Provenance) -> Decision {
            .reuse(url, retag: existing != provenance)
        }

        for alternate in alternates {
            let present = Set(((try? FileManager.default.contentsOfDirectory(atPath: alternate.deletingLastPathComponent().path)) ?? []).map { $0.lowercased() })
            guard !present.isEmpty else { continue }
            // Every numbered name, not just up to the first gap: `-2` may outlive the first.
            for candidate in names(for: alternate) where present.contains(candidate.lastPathComponent.lowercased()) {
                guard isRegularFile(candidate) == true, !claimedByOther(candidate),
                      let existing = Provenance.read(candidate) else { continue }
                if existing.isCurrent(for: provenance) { return reuse(candidate, existing) }
            }
        }

        let exactNames = Set((try? FileManager.default.contentsOfDirectory(atPath: preferred.deletingLastPathComponent().path)) ?? [])
        for (i, candidate) in names(for: preferred).enumerated() {
            if claimedByOther(candidate) { continue }
            guard let regular = isRegularFile(candidate) else {
                return .write(candidate, replacing: false)
            }
            // Never follow or replace symlinks, folders or special files.
            guard regular else { continue }

            if let existing = Provenance.read(candidate) {
                guard existing.isSameSource(as: provenance) else { continue }
                return existing.isCurrent(for: provenance) ? reuse(candidate, existing) : .write(candidate, replacing: true)
            }

            if i == 0, adoptLegacy, exactNames.contains(candidate.lastPathComponent), legacyIsUsable(candidate) {
                return .reuse(candidate, retag: true)
            }
        }
        return .none("No free output name next to \(preferred.lastPathComponent)")
    }

    /// Unpredictable hidden temp path next to the output, so nothing can be
    /// pre-planted there and parallel runs never share a file.
    static func partialURL(for output: URL) -> URL {
        let token = UUID().uuidString.prefix(8)
        return output.deletingLastPathComponent()
            .appendingPathComponent(".\(output.deletingPathExtension().lastPathComponent).\(token).partial.\(output.pathExtension)")
    }

    /// Moves a finished temp file into place, re-checking ownership at the last moment.
    static func publish(_ partial: URL, to output: URL, replacing: Bool, provenance: Provenance) throws {
        let fm = FileManager.default
        provenance.write(to: partial)
        if replacing {
            guard Provenance.read(output)?.isSameSource(as: provenance) == true else {
                throw CocoaError(.fileWriteFileExists, userInfo: [NSLocalizedDescriptionKey: "\(output.lastPathComponent) changed while converting"])
            }
            _ = try fm.replaceItemAt(output, withItemAt: partial)
        } else {
            // moveItem fails rather than overwrite if something appeared meanwhile.
            try fm.moveItem(at: partial, to: output)
        }
    }
}

/// Every helper process Pocketize starts, so quitting can stop them all.
final class ChildProcesses {
    static let shared = ChildProcesses()

    private let lock = NSLock()
    private var processes: [ObjectIdentifier: Process] = [:]

    func add(_ process: Process) {
        lock.withLock { processes[ObjectIdentifier(process)] = process }
    }

    func remove(_ process: Process) {
        lock.withLock { _ = processes.removeValue(forKey: ObjectIdentifier(process)) }
    }

    func terminateAll() {
        lock.withLock { processes.values.filter(\.isRunning).forEach { $0.terminate() } }
    }

    func killAll() {
        lock.withLock {
            for process in processes.values where process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
    }
}
