import Foundation

struct VideoInfo {
    let displayWidth: Int
    let displayHeight: Int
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
            "-show_entries", "stream=codec_type,width,height:stream_side_data=rotation:format=duration",
            "-of", "json",
            url.path
        ])
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streams = json["streams"] as? [[String: Any]],
              let video = streams.first(where: { $0["codec_type"] as? String == "video" }),
              let width = video["width"] as? Int,
              let height = video["height"] as? Int
        else { return nil }

        let sideData = video["side_data_list"] as? [[String: Any]] ?? []
        let rotation = sideData.compactMap { ($0["rotation"] as? NSNumber)?.intValue }.first ?? 0
        let rotated = abs(rotation) % 180 == 90

        let format = json["format"] as? [String: Any]
        let duration = (format?["duration"] as? String).flatMap(Double.init) ?? 0

        return VideoInfo(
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
            "-y", "-hide_banner", "-nostats", "-loglevel", "error",
            "-i", src.path,
            "-map", "0:v:0",
            "-map", "0:a:0?",
            "-vf", scale
        ]
        args += videoCodecArguments(settings)
        args += [
            "-c:a", "aac",
            "-b:a", "192k",
            "-movflags", "+faststart",
            "-map_metadata", "0",
            "-progress", "pipe:1",
            "-f", "mp4",
            out.path
        ]
        return args
    }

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
            let q = [Quality.high: 75, .balanced: 65, .small: 55][s.quality]!
            return ["-c:v", "h264_videotoolbox", "-q:v", "\(q)", "-profile:v", "high"]
        case (.hevc, true):
            let q = [Quality.high: 75, .balanced: 65, .small: 55][s.quality]!
            return ["-c:v", "hevc_videotoolbox", "-q:v", "\(q)", "-tag:v", "hvc1"]
        }
    }

    /// Runs a short-lived tool and returns its stdout.
    static func run(_ executable: URL, _ arguments: [String]) -> Data {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return Data()
        }
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data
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
            guard !data.isEmpty else { return }
            for (fraction, speed) in parser.feed(data) {
                DispatchQueue.main.async { onProgress(fraction, speed) }
            }
        }
        // Drain stderr continuously so a chatty failure can't fill the pipe and stall ffmpeg.
        stderr.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty else { return }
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
                guard let self else {
                    continuation.resume(returning: .cancelled)
                    return
                }
                continuation.resume(returning: self.result(for: process))
            }

            do {
                try lock.withLock {
                    if cancelled { throw CancellationError() }
                    try process.run()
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

    /// Synchronous variant for app termination, where there's no later turn to clean up in.
    func cancelAndWait() {
        cancel()
        if process.isRunning { process.waitUntilExit() }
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
