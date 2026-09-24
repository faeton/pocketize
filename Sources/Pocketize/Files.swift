import AppKit
import QuickLookThumbnailing

enum MediaKind: CaseIterable {
    case video, photo

    static let videoExtensions: Set<String> = ["mp4", "mov", "m4v", "mkv", "avi", "mts", "m2ts", "3gp", "webm"]
    static let photoExtensions: Set<String> = [
        "jpg", "jpeg", "png", "tif", "tiff", "heic", "heif", "webp",
        // Camera RAW formats ImageIO can decode.
        "dng", "cr2", "cr3", "crw", "nef", "nrw", "arw", "srf", "sr2", "raf", "orf", "rw2", "pef", "srw", "x3f", "3fr", "iiq", "erf", "mef", "mos"
    ]

    init?(url: URL) {
        let ext = url.pathExtension.lowercased()
        if Self.videoExtensions.contains(ext) { self = .video }
        else if Self.photoExtensions.contains(ext) { self = .photo }
        else { return nil }
    }

    var outputExtension: String {
        switch self {
        case .video: "mp4"
        case .photo: "heic"
        }
    }
}

enum MediaScanner {
    /// Expands dropped/selected items into media files. Folders are searched
    /// recursively, skipping this app's own output folders and files.
    static func media(from urls: [URL], settings: EncodeSettings) -> [URL] {
        var result: [URL] = []
        let fm = FileManager.default
        for url in urls {
            let url = url.standardizedFileURL
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }

            if !isDir.boolValue {
                if isMedia(url), !settings.isOutput(url) { result.append(url) }
                continue
            }

            guard let walker = fm.enumerator(
                at: url,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else { continue }

            var found: [URL] = []
            for case let file as URL in walker {
                let isDirectory = (try? file.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
                if isDirectory {
                    if file.lastPathComponent == settings.subfolderName { walker.skipDescendants() }
                    continue
                }
                if isMedia(file), !settings.isOutput(file) { found.append(file.standardizedFileURL) }
            }
            result += found.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }
        return result
    }

    static func isMedia(_ url: URL) -> Bool {
        MediaKind(url: url) != nil
    }
}

enum FileMeta {
    static func size(_ url: URL) -> Int64 {
        Int64((try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
    }

    /// Carries Finder tags and the original's dates over, so the copy sorts
    /// next to the original and imports into Photos at the right point in time.
    static func copy(from src: URL, to out: URL) {
        if let tags = (try? src.resourceValues(forKeys: [.tagNamesKey]))?.tagNames, !tags.isEmpty {
            try? (out as NSURL).setResourceValue(tags, forKey: .tagNamesKey)
        }
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: src.path) {
            var dates: [FileAttributeKey: Any] = [:]
            dates[.creationDate] = attrs[.creationDate]
            dates[.modificationDate] = attrs[.modificationDate]
            try? fm.setAttributes(dates, ofItemAtPath: out.path)
        }
    }
}

enum Thumbnails {
    @MainActor
    static func load(for job: MediaJob) {
        let request = QLThumbnailGenerator.Request(
            fileAt: job.src,
            size: CGSize(width: 128, height: 80),
            scale: NSScreen.main?.backingScaleFactor ?? 2,
            representationTypes: .thumbnail
        )
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { rep, _ in
            guard let image = rep?.nsImage else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { job.thumbnail = image }
            }
        }
    }
}
