import Foundation

enum Resolution: String, CaseIterable, Identifiable {
    case hd720, hd1080, uhd4k

    var id: String { rawValue }

    var label: String {
        switch self {
        case .hd720: "720p"
        case .hd1080: "1080p (Full HD)"
        case .uhd4k: "4K"
        }
    }

    /// Bounding box as (long edge, short edge); videos are never upscaled.
    var box: (long: Int, short: Int) {
        switch self {
        case .hd720: (1280, 720)
        case .hd1080: (1920, 1080)
        case .uhd4k: (3840, 2160)
        }
    }
}

enum Codec: String, CaseIterable, Identifiable {
    case h264, hevc

    var id: String { rawValue }

    var label: String {
        switch self {
        case .h264: "H.264 — plays everywhere"
        case .hevc: "HEVC — smaller files"
        }
    }
}

enum Quality: String, CaseIterable, Identifiable {
    case high, balanced, small

    var id: String { rawValue }

    var label: String {
        switch self {
        case .high: "Best"
        case .balanced: "Balanced"
        case .small: "Smallest"
        }
    }
}

enum PhotoSize: String, CaseIterable, Identifiable {
    case full, px4032, px2048

    var id: String { rawValue }

    var label: String {
        switch self {
        case .full: "Full resolution"
        case .px4032: "4032 px (iPhone camera size)"
        case .px2048: "2048 px (sharing size)"
        }
    }

    /// Longest edge in pixels; nil keeps the original size. Photos are never upscaled.
    var maxEdge: Int? {
        switch self {
        case .full: nil
        case .px4032: 4032
        case .px2048: 2048
        }
    }
}

enum OutputMode: String, CaseIterable, Identifiable {
    case automatic, subfolder, sameFolder

    var id: String { rawValue }

    var label: String {
        switch self {
        case .automatic: "Automatic"
        case .subfolder: "In a subfolder"
        case .sameFolder: "Next to the original"
        }
    }
}

enum SettingsKey {
    static let resolution = "resolution"
    static let codec = "codec"
    static let quality = "quality"
    static let hardware = "hardwareEncoding"
    static let photoSize = "photoSize"
    static let outputMode = "outputMode"
    static let subfolderName = "subfolderName"
    static let suffix = "suffix"
    static let quitWhenDone = "quitWhenDone"
}

/// Snapshot of the encode settings, taken when a file is queued.
struct EncodeSettings: Equatable {
    static let defaultSubfolder = "+iphone"
    static let defaultSuffix = "_iphone"
    /// In Automatic mode, a folder with at least this many photos and videos gets a subfolder.
    static let automaticSubfolderThreshold = 5

    // Defaults: HEVC plays on every iPhone since the 7 and is ~40% smaller; the Apple
    // media engine encodes it several times faster than x265. 2048 px is plenty for a
    // phone screen and keeps photos well under 1 MB.
    var resolution: Resolution = .hd1080
    var codec: Codec = .hevc
    var quality: Quality = .balanced
    var hardware = FFmpegTools.isAppleSilicon
    var photoSize: PhotoSize = .px2048
    var outputMode: OutputMode = .automatic
    var subfolderName = EncodeSettings.defaultSubfolder
    /// As typed; may be empty, which only applies inside the subfolder (see `suffix(inSubfolder:)`).
    var suffix = EncodeSettings.defaultSuffix

    static var current: EncodeSettings {
        let d = UserDefaults.standard
        var s = EncodeSettings()
        if let v = d.string(forKey: SettingsKey.resolution).flatMap(Resolution.init) { s.resolution = v }
        if let v = d.string(forKey: SettingsKey.codec).flatMap(Codec.init) { s.codec = v }
        if let v = d.string(forKey: SettingsKey.quality).flatMap(Quality.init) { s.quality = v }
        if let v = d.string(forKey: SettingsKey.photoSize).flatMap(PhotoSize.init) { s.photoSize = v }
        if let v = d.string(forKey: SettingsKey.outputMode).flatMap(OutputMode.init) { s.outputMode = v }
        if let v = d.object(forKey: SettingsKey.hardware) as? Bool { s.hardware = v }
        if let v = sanitizedName(d.string(forKey: SettingsKey.subfolderName)) { s.subfolderName = v }
        if let raw = d.string(forKey: SettingsKey.suffix) { s.suffix = sanitizedName(raw) ?? "" }
        return s
    }

    static var quitWhenDone: Bool {
        UserDefaults.standard.object(forKey: SettingsKey.quitWhenDone) as? Bool ?? true
    }

    private static func sanitizedName(_ raw: String?) -> String? {
        let trimmed = (raw ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        return trimmed.isEmpty || trimmed == "." || trimmed == ".." ? nil : trimmed
    }

    /// The suffix actually used. Inside the subfolder it may be empty (`+iphone/GX010042.mp4`);
    /// next to the original it never is, or `clip.mp4` would be converted onto its own name.
    func suffix(inSubfolder: Bool) -> String {
        inSubfolder || !suffix.isEmpty ? suffix : Self.defaultSuffix
    }

    /// Whether `src`'s output goes into the subfolder. In Automatic mode that depends on
    /// how many originals its folder holds, not on how many were selected, so re-running
    /// one file from a big folder still finds the copy in the subfolder.
    func usesSubfolder(for src: URL, originalsInFolder: (URL) -> Int) -> Bool {
        switch outputMode {
        case .subfolder: true
        case .sameFolder: false
        case .automatic: originalsInFolder(src.deletingLastPathComponent()) >= Self.automaticSubfolderThreshold
        }
    }

    func outputURL(for src: URL, kind: MediaKind, inSubfolder: Bool) -> URL {
        var dir = src.deletingLastPathComponent()
        if inSubfolder {
            dir.appendPathComponent(subfolderName, isDirectory: true)
        }
        return dir.appendingPathComponent(src.deletingPathExtension().lastPathComponent + suffix(inSubfolder: inSubfolder) + "." + kind.outputExtension)
    }

    /// Whether an untagged file's name looks like an output (`x_iphone.mp4`, `x_iphone-2.mp4`),
    /// and if so, the original's name stem it points to. Only outputs of versions before
    /// provenance tags lack a tag, and those always had a suffix.
    func legacyOutputStem(_ url: URL) -> String? {
        guard MediaKind.allCases.map(\.outputExtension).contains(url.pathExtension.lowercased()) else { return nil }
        let stem = url.deletingPathExtension().lastPathComponent
        let suffix = suffix(inSubfolder: false)
        // Ranges on the original string, so case folding can't shift the cut.
        if let range = stem.range(of: suffix, options: [.caseInsensitive, .backwards, .anchored]) {
            return String(stem[..<range.lowerBound])
        }
        // The "-2", "-3"… names used to avoid collisions.
        if let dash = stem.lastIndex(of: "-"),
           !stem[stem.index(after: dash)...].isEmpty,
           stem[stem.index(after: dash)...].allSatisfy(\.isASCII),
           stem[stem.index(after: dash)...].allSatisfy(\.isNumber),
           let range = stem[..<dash].range(of: suffix, options: [.caseInsensitive, .backwards, .anchored]) {
            return String(stem[..<range.lowerBound])
        }
        return nil
    }

    /// Identifies the settings that affect a given output, stored in its provenance
    /// so changing them re-encodes instead of reusing a stale copy.
    func fingerprint(for kind: MediaKind) -> String {
        switch kind {
        case .video: "video/1/\(resolution.rawValue)/\(codec.rawValue)/\(quality.rawValue)/hw=\(hardware)"
        case .photo: "photo/1/\(photoSize.rawValue)/\(quality.rawValue)"
        }
    }
}
