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
    case subfolder, sameFolder

    var id: String { rawValue }

    var label: String {
        switch self {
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

    var resolution: Resolution = .hd1080
    var codec: Codec = .h264
    var quality: Quality = .balanced
    var hardware = false
    var photoSize: PhotoSize = .px4032
    var outputMode: OutputMode = .subfolder
    var subfolderName = EncodeSettings.defaultSubfolder
    var suffix = EncodeSettings.defaultSuffix

    static var current: EncodeSettings {
        let d = UserDefaults.standard
        var s = EncodeSettings()
        if let v = d.string(forKey: SettingsKey.resolution).flatMap(Resolution.init) { s.resolution = v }
        if let v = d.string(forKey: SettingsKey.codec).flatMap(Codec.init) { s.codec = v }
        if let v = d.string(forKey: SettingsKey.quality).flatMap(Quality.init) { s.quality = v }
        if let v = d.string(forKey: SettingsKey.photoSize).flatMap(PhotoSize.init) { s.photoSize = v }
        if let v = d.string(forKey: SettingsKey.outputMode).flatMap(OutputMode.init) { s.outputMode = v }
        s.hardware = d.bool(forKey: SettingsKey.hardware)
        if let v = sanitizedName(d.string(forKey: SettingsKey.subfolderName)) { s.subfolderName = v }
        // An empty suffix would make the output overwrite (or collide with) the original.
        if let v = sanitizedName(d.string(forKey: SettingsKey.suffix)) { s.suffix = v }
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

    func outputURL(for src: URL, kind: MediaKind) -> URL {
        var dir = src.deletingLastPathComponent()
        if outputMode == .subfolder {
            dir.appendPathComponent(subfolderName, isDirectory: true)
        }
        return dir.appendingPathComponent(src.deletingPathExtension().lastPathComponent + suffix + "." + kind.outputExtension)
    }

    /// True for files this app produced, so re-running on a folder doesn't re-encode outputs.
    /// Tagged files always count; the name check catches outputs from older versions.
    func isOutput(_ url: URL) -> Bool {
        if Provenance.read(url) != nil { return true }
        guard MediaKind.allCases.map(\.outputExtension).contains(url.pathExtension.lowercased()) else { return false }
        let stem = url.deletingPathExtension().lastPathComponent.lowercased()
        let suffix = suffix.lowercased()
        // Also matches the "-2", "-3"… names used to avoid collisions.
        return stem.hasSuffix(suffix) || stem.range(of: suffix + "-", options: .backwards).map {
            stem[$0.upperBound...].allSatisfy(\.isNumber)
        } ?? false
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
