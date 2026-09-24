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

    init(source: URL, settings: String) {
        let values = try? source.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        self.source = source.resolvingSymlinksInPath().path
        sourceSize = Int64(values?.fileSize ?? 0)
        sourceModified = values?.contentModificationDate?.timeIntervalSince1970.rounded() ?? 0
        self.settings = settings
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
        /// A matching, up-to-date output already exists.
        case reuse(URL)
        /// Write here; `replacing` is true only when the existing file is our own stale output.
        case write(URL, replacing: Bool)
        case none(String)
    }

    /// - Parameters:
    ///   - reserved: lowercased paths already claimed by other jobs this session
    ///     (lowercased because APFS is usually case-insensitive).
    ///   - adoptLegacy: whether an untagged file at the preferred path may be treated
    ///     as an output of an older Pocketize version. Only used for the dedicated
    ///     output subfolder, and only with the exact expected name.
    ///   - legacyIsUsable: validates such a file (non-empty, kept its audio, …).
    static func resolve(
        source: URL,
        preferred: URL,
        provenance: Provenance,
        reserved: Set<String>,
        adoptLegacy: Bool,
        legacyIsUsable: (URL) -> Bool
    ) -> Decision {
        let dir = preferred.deletingLastPathComponent()
        let stem = preferred.deletingPathExtension().lastPathComponent
        let ext = preferred.pathExtension
        let exactNames = Set((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])

        for n in 1...99 {
            let name = n == 1 ? "\(stem).\(ext)" : "\(stem)-\(n).\(ext)"
            let candidate = dir.appendingPathComponent(name)
            if reserved.contains(candidate.path.lowercased()) { continue }

            var info = stat()
            guard lstat(candidate.path, &info) == 0 else {
                return .write(candidate, replacing: false)
            }
            // Never follow or replace symlinks, folders or special files.
            guard info.st_mode & S_IFMT == S_IFREG else { continue }

            if let existing = Provenance.read(candidate) {
                guard existing.source == provenance.source else { continue }
                return existing == provenance ? .reuse(candidate) : .write(candidate, replacing: true)
            }

            if n == 1, adoptLegacy, exactNames.contains(name), legacyIsUsable(candidate) {
                provenance.write(to: candidate)
                return .reuse(candidate)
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
            guard Provenance.read(output)?.source == provenance.source else {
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
