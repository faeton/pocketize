import Foundation

struct VideoInfo {
    /// Absolute index of the stream to encode (skips cover art / thumbnails).
    let videoStream: Int
    let displayWidth: Int
    let displayHeight: Int
    /// Seconds; 0 when neither the container nor the stream reports a length.
    let duration: Double
    let hasAudio: Bool
}

/// Locations of the ffmpeg/ffprobe binaries plus the calls made to them.
struct FFmpegTools {
    let ffmpeg: URL
    let ffprobe: URL

    /// Finder-launched apps get a minimal PATH, so check the usual package-manager
    /// locations before falling back to $PATH.
    static func locate() -> FFmpegTools? {
        var dirs = ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/nix/var/nix/profiles/default/bin"]
        dirs += (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
        let fm = FileManager.default
        for dir in dirs {
            let base = URL(fileURLWithPath: dir, isDirectory: true)
            let ffmpeg = base.appendingPathComponent("ffmpeg")
            let ffprobe = base.appendingPathComponent("ffprobe")
            if fm.isExecutableFile(atPath: ffmpeg.path), fm.isExecutableFile(atPath: ffprobe.path) {
                return FFmpegTools(ffmpeg: ffmpeg, ffprobe: ffprobe)
            }
        }
        return nil
    }

    func probe(_ url: URL) -> VideoInfo? {
        let data = Self.run(ffprobe, [
            "-v", "error",
            "-show_entries",
            "stream=index,codec_type,width,height,duration:stream_disposition=attached_pic:stream_tags=rotate:stream_side_data=rotation:format=duration",
            "-of", "json",
            url.path
        ])
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streams = json["streams"] as? [[String: Any]]
        else { return nil }

        // The first real video track: cover art and thumbnails are "attached pictures".
        let isVideo = { (s: [String: Any]) -> Bool in
            let disposition = s["disposition"] as? [String: Any]
            return s["codec_type"] as? String == "video"
                && (disposition?["attached_pic"] as? Int ?? 0) == 0
                && (s["width"] as? Int ?? 0) > 0
                && (s["height"] as? Int ?? 0) > 0
        }
        guard let video = streams.first(where: isVideo),
              let index = video["index"] as? Int,
              let width = video["width"] as? Int,
              let height = video["height"] as? Int
        else { return nil }

        // Rotation lives in display-matrix side data, or in an older "rotate" tag
        // (common on Android and action cams). Side data wins when both exist.
        let sideData = video["side_data_list"] as? [[String: Any]] ?? []
        let tags = video["tags"] as? [String: Any]
        let rotation = sideData.compactMap { ($0["rotation"] as? NSNumber)?.intValue }.first
            ?? (tags?["rotate"] as? String).flatMap(Int.init)
            ?? 0
        let rotated = abs(rotation) % 180 == 90

        let format = json["format"] as? [String: Any]
        let duration = [format?["duration"], video["duration"]]
            .compactMap { ($0 as? String).flatMap(Double.init) }
            .first { $0 > 0 } ?? 0

        return VideoInfo(
            videoStream: index,
            displayWidth: rotated ? height : width,
            displayHeight: rotated ? width : height,
            duration: duration,
            hasAudio: streams.contains { $0["codec_type"] as? String == "audio" }
        )
    }

    func audioStreamCount(_ url: URL) -> Int {
        let data = Self.run(ffprobe, [
            "-v", "error",
            "-select_streams", "a",
            "-show_entries", "stream=codec_type",
            "-of", "csv=p=0",
            url.path
        ])
        return String(decoding: data, as: UTF8.self)
            .split(separator: "\n")
            .filter { $0.trimmingCharacters(in: .whitespaces) == "audio" }
            .count
    }

    static func encodeArguments(src: URL, out: URL, info: VideoInfo, settings: EncodeSettings) -> [String] {
        let box = settings.resolution.box
        let landscape = info.displayWidth >= info.displayHeight
        let (maxW, maxH) = landscape ? (box.long, box.short) : (box.short, box.long)
        // min() keeps smaller sources at their own size instead of upscaling them.
        let scale = "scale='min(iw,\(maxW))':'min(ih,\(maxH))'"
            + ":force_original_aspect_ratio=decrease:force_divisible_by=2,format=yuv420p"

        var args = [
            // -n: never overwrite; the temp path is fresh, so anything there isn't ours.
            "-n", "-hide_banner", "-nostats", "-loglevel", "error",
            "-i", src.path,
            "-map", "0:\(info.videoStream)",
            "-map", "0:a:0?",
            "-vf", scale
        ]
        args += videoCodecArguments(settings)
        args += [
            // Stereo: surround AAC can play silent on iPhone.
            "-c:a", "aac",
            "-b:a", "192k",
            "-ac", "2",
            "-movflags", "+faststart",
            "-map_metadata", "0",
            // ffmpeg already rotated the pixels upright; don't let a copied tag rotate them again.
            "-metadata:s:v:0", "rotate=0",
            "-progress", "pipe:1",
            "-f", "mp4",
            out.path
        ]
        return args
    }

    /// VideoToolbox's constant-quality mode (-q:v) only exists on Apple silicon.
    static let isAppleSilicon: Bool = {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 && value == 1
    }()

    private static func videoCodecArguments(_ s: EncodeSettings) -> [String] {
        switch (s.codec, s.hardware) {
        case (.h264, false):
            let crf = [Quality.high: 18, .balanced: 20, .small: 24][s.quality]!
            return ["-c:v", "libx264", "-preset", "medium", "-crf", "\(crf)", "-profile:v", "high"]
        case (.hevc, false):
            let crf = [Quality.high: 22, .balanced: 24, .small: 28][s.quality]!
            return ["-c:v", "libx265", "-preset", "medium", "-crf", "\(crf)",
                    "-tag:v", "hvc1", "-x265-params", "log-level=error"]
        case (.h264, true):
            return ["-c:v", "h264_videotoolbox"] + hardwareRate(s) + ["-profile:v", "high"]
        case (.hevc, true):
            return ["-c:v", "hevc_videotoolbox"] + hardwareRate(s) + ["-tag:v", "hvc1"]
        }
    }

    private static func hardwareRate(_ s: EncodeSettings) -> [String] {
        if isAppleSilicon {
            let q = [Quality.high: 75, .balanced: 65, .small: 55][s.quality]!
            return ["-q:v", "\(q)"]
        }
        // Intel: bitrate targets, in Mbit/s for 1080p H.264, scaled by resolution and codec.
        let base = [Quality.high: 10.0, .balanced: 8.0, .small: 5.0][s.quality]!
        let scale = [Resolution.hd720: 0.5, .hd1080: 1.0, .uhd4k: 3.0][s.resolution]!
        let codec = s.codec == .hevc ? 0.6 : 1.0
        let kbps = Int(base * scale * codec * 1000)
        return ["-b:v", "\(kbps)k", "-maxrate", "\(kbps * 3 / 2)k", "-bufsize", "\(kbps * 2)k"]
    }

    /// Runs a short-lived tool and returns its stdout; gives up after `timeout`
    /// seconds (e.g. a probe stuck on an unreachable network volume).
    static func run(_ executable: URL, _ arguments: [String], timeout: TimeInterval = 30) -> Data {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        // Registered before launch, so a fast exit can't remove it before it's added.
        ChildProcesses.shared.add(process)
        defer { ChildProcesses.shared.remove(process) }
        do {
            try process.run()
        } catch {
            return Data()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak process] in
            if let process, process.isRunning { process.terminate() }
        }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? data : Data()
    }
}

/// One running ffmpeg encode, reporting progress parsed from `-progress pipe:1`.
final class EncodeProcess {
    enum Result {
        case ok
        case failed(String)
        case cancelled
    }

    private let process = Process()
    private let lock = NSLock()
    private var cancelled = false
    private var stderrTail = Data()

    init(executable: URL, arguments: [String]) {
        process.executableURL = executable
        process.arguments = arguments
    }

    /// `onProgress(fraction, speed)` is called on the main queue.
    func run(duration: Double, onProgress: @escaping (Double, Double) -> Void) async -> Result {
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        let parser = ProgressParser(duration: duration)
        stdout.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil // EOF; otherwise this fires in a tight loop
                return
            }
            for (fraction, speed) in parser.feed(data) {
                DispatchQueue.main.async { onProgress(fraction, speed) }
            }
        }
        // Drain stderr continuously so a chatty failure can't fill the pipe and stall ffmpeg.
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            guard let self else { return }
            self.lock.withLock {
                self.stderrTail.append(data)
                if self.stderrTail.count > 16_384 {
                    self.stderrTail.removeFirst(self.stderrTail.count - 16_384)
                }
            }
        }

        return await withCheckedContinuation { continuation in
            process.terminationHandler = { [weak self] process in
                stdout.fileHandleForReading.readabilityHandler = nil
                stderr.fileHandleForReading.readabilityHandler = nil
                ChildProcesses.shared.remove(process)
                guard let self else {
                    continuation.resume(returning: .cancelled)
                    return
                }
                // The process has exited, so this reads whatever stderr is left up to EOF,
                // keeping a fast failure's actual error message.
                let rest = stderr.fileHandleForReading.readDataToEndOfFile()
                self.lock.withLock { self.stderrTail.append(rest) }
                continuation.resume(returning: self.result(for: process))
            }

            do {
                try lock.withLock {
                    if cancelled { throw CancellationError() }
                    ChildProcesses.shared.add(process)
                    do {
                        try process.run()
                    } catch {
                        ChildProcesses.shared.remove(process)
                        throw error
                    }
                }
            } catch {
                process.terminationHandler = nil
                stdout.fileHandleForReading.readabilityHandler = nil
                stderr.fileHandleForReading.readabilityHandler = nil
                continuation.resume(returning: error is CancellationError
                    ? .cancelled
                    : .failed("Couldn't start ffmpeg: \(error.localizedDescription)"))
            }
        }
    }

    private func result(for process: Process) -> Result {
        lock.withLock {
            if cancelled { return .cancelled }
            if process.terminationStatus == 0 { return .ok }
            let message = String(decoding: stderrTail, as: UTF8.self)
                .split(separator: "\n")
                .last
                .map { String($0).trimmingCharacters(in: .whitespaces) }
            return .failed(message ?? "ffmpeg exited with status \(process.terminationStatus)")
        }
    }

    var errorOutput: String {
        lock.withLock { String(decoding: stderrTail, as: UTF8.self) }
    }

    func cancel() {
        lock.withLock {
            cancelled = true
            if process.isRunning { process.terminate() }
        }
    }

}

/// Parses ffmpeg `-progress` key=value output. Fed serially from one pipe callback.
final class ProgressParser {
    private let duration: Double
    private var buffer = Data()
    private var fraction = 0.0
    private var speed = 0.0

    init(duration: Double) {
        self.duration = duration
    }

    /// Returns one (fraction, speed) sample per completed progress block.
    func feed(_ data: Data) -> [(Double, Double)] {
        buffer.append(data)
        guard let newline = buffer.lastIndex(of: UInt8(ascii: "\n")) else { return [] }
        let complete = String(decoding: buffer[..<newline], as: UTF8.self)
        buffer.removeSubrange(...newline)

        var samples: [(Double, Double)] = []
        for line in complete.split(separator: "\n") {
            if line.hasPrefix("out_time_us="),
               let us = Double(line.dropFirst("out_time_us=".count)),
               duration > 0 {
                fraction = max(0, min(1, us / 1_000_000 / duration))
            } else if line.hasPrefix("speed=") {
                let raw = line.dropFirst("speed=".count)
                    .trimmingCharacters(in: .whitespaces)
                    .replacingOccurrences(of: "x", with: "")
                speed = Double(raw) ?? speed
            } else if line.hasPrefix("progress=") {
                samples.append((fraction, speed))
            }
        }
        return samples
    }
}
