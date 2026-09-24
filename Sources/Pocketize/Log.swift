import Foundation

/// Append-only log at ~/Library/Logs/Pocketize.log.
enum Log {
    static let url = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/Pocketize.log")

    private static let queue = DispatchQueue(label: "pocketize.log")
    private static let formatter = ISO8601DateFormatter()

    static func write(_ text: String) {
        let line = "[\(formatter.string(from: Date()))] \(text)\n"
        queue.async {
            guard let data = line.data(using: .utf8) else { return }
            let fm = FileManager.default
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let handle = try? FileHandle(forWritingTo: url) {
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
                try? handle.close()
            } else {
                try? data.write(to: url)
            }
        }
    }
}
