import AppKit

enum JobState: Equatable {
    case waiting
    case working
    case done
    case skipped
    case failed(String)
    case cancelled

    var isFinished: Bool {
        switch self {
        case .waiting, .working: false
        default: true
        }
    }

    var isFailure: Bool {
        if case .failed = self { true } else { false }
    }
}

@MainActor
final class MediaJob: ObservableObject, Identifiable {
    let id = UUID()
    let src: URL
    let kind: MediaKind
    let settings: EncodeSettings
    let out: URL
    let srcBytes: Int64

    /// Video probe; filled in shortly after the job is queued.
    @Published var info: VideoInfo?
    @Published var state: JobState = .waiting
    @Published var progress: Double = 0
    @Published var speed: Double = 0
    @Published var outBytes: Int64 = 0
    @Published var thumbnail: NSImage?

    var probeTask: Task<VideoInfo?, Never>?

    init(src: URL, kind: MediaKind, settings: EncodeSettings) {
        self.src = src
        self.kind = kind
        self.settings = settings
        out = settings.outputURL(for: src, kind: kind)
        srcBytes = FileMeta.size(src)
    }

    /// Hidden temp file next to the output; renamed into place only on success,
    /// so an interrupted run never leaves a broken file that looks finished.
    var partialURL: URL {
        out.deletingLastPathComponent()
            .appendingPathComponent(".\(out.deletingPathExtension().lastPathComponent).partial.\(out.pathExtension)")
    }

    /// Relative cost used for overall progress and ETA: seconds of video, ~1 per photo.
    var weight: Double {
        switch kind {
        case .video: max(info?.duration ?? 30, 1)
        case .photo: 1
        }
    }
}

@MainActor
final class EncodeQueue: ObservableObject {
    enum Phase {
        case idle, running, finished
    }

    @Published private(set) var jobs: [MediaJob] = []
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var overall: Double = 0
    @Published private(set) var etaSeconds: Double?
    @Published private(set) var currentJobID: UUID?
    @Published private(set) var logLines: [String] = []
    @Published private(set) var ffmpegMissing = false
    @Published private(set) var wasCancelled = false
    @Published private(set) var hasOutputs = false
    @Published var showLog = false

    /// Called when the queue drains: (failure count, whether the user cancelled).
    var onBatchFinished: ((Int, Bool) -> Void)?

    private var tools: FFmpegTools?
    private var worker: Task<Void, Never>?
    private var current: EncodeProcess?
    private var stopRequested = false
    private var cancelCurrent = false
    private var batchStart: Date?
    private var batchDoneWeight = 0.0

    var failureCount: Int { jobs.filter { $0.state.isFailure }.count }
    var currentPosition: Int? {
        guard let id = currentJobID, let i = jobs.firstIndex(where: { $0.id == id }) else { return nil }
        return i + 1
    }

    // MARK: Adding

    /// Queues any media found in `urls`; returns how many new files were added.
    @discardableResult
    func add(_ urls: [URL]) -> Int {
        let settings = EncodeSettings.current
        let known = Set(jobs.filter { !$0.state.isFinished }.map(\.src))
        let found = MediaScanner.media(from: urls, settings: settings).filter { !known.contains($0) }
        guard !found.isEmpty else { return 0 }

        if tools == nil { tools = FFmpegTools.locate() }

        let newJobs = found.compactMap { url in
            MediaKind(url: url).map { MediaJob(src: url, kind: $0, settings: settings) }
        }
        jobs += newJobs
        for job in newJobs { prepare(job) }

        let needsFFmpeg = newJobs.contains { $0.kind == .video }
        ffmpegMissing = needsFFmpeg && tools == nil
        wasCancelled = false
        startIfNeeded()
        return newJobs.count
    }

    /// Re-checks for ffmpeg after the user installs it.
    func retryFFmpeg() {
        tools = FFmpegTools.locate()
        ffmpegMissing = tools == nil && jobs.contains { $0.kind == .video && $0.state == .waiting }
        guard tools != nil else { return }
        for job in jobs where job.kind == .video && job.info == nil { prepare(job) }
        startIfNeeded()
    }

    private func prepare(_ job: MediaJob) {
        Thumbnails.load(for: job)
        guard job.kind == .video, let tools else { return }
        let src = job.src
        let task = Task.detached(priority: .utility) { tools.probe(src) }
        job.probeTask = task
        Task {
            job.info = await task.value
            recomputeOverall()
        }
    }

    // MARK: Control

    func cancel(_ job: MediaJob) {
        switch job.state {
        case .waiting:
            job.state = .cancelled
            recomputeOverall()
        case .working:
            cancelCurrent = true
            current?.cancel()
        default:
            break
        }
    }

    func cancelAll() {
        stopRequested = true
        wasCancelled = true
        for job in jobs where job.state == .waiting { job.state = .cancelled }
        cancelCurrent = true
        current?.cancel()
        recomputeOverall()
    }

    func retry(_ job: MediaJob) {
        guard job.state.isFailure || job.state == .cancelled else { return }
        job.state = .waiting
        job.progress = 0
        job.speed = 0
        if job.kind == .video, job.info == nil { prepare(job) }
        wasCancelled = false
        startIfNeeded()
    }

    func clearFinished() {
        guard phase != .running else { return }
        jobs.removeAll { $0.state.isFinished }
        hasOutputs = false
        overall = 0
        phase = jobs.isEmpty ? .idle : phase
    }

    func revealOutputs() {
        let urls = jobs
            .filter { $0.state == .done || $0.state == .skipped }
            .map(\.out)
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    /// Stops ffmpeg and removes the partial file; used when the app quits.
    func shutdown() {
        stopRequested = true
        guard let current, let job = jobs.first(where: { $0.id == currentJobID }) else { return }
        current.cancelAndWait()
        discardPartial(job)
    }

    /// Removes a job's temp file, and the output folder too if that leaves it empty.
    private func discardPartial(_ job: MediaJob) {
        try? FileManager.default.removeItem(at: job.partialURL)
        rmdir(job.out.deletingLastPathComponent().path) // only succeeds when empty
    }

    // MARK: Work loop

    private func startIfNeeded() {
        guard worker == nil, jobs.contains(where: { runnable($0) }) else { return }
        if phase != .running {
            batchStart = nil
            batchDoneWeight = 0
        }
        stopRequested = false
        phase = .running
        worker = Task { await runLoop() }
    }

    private func runnable(_ job: MediaJob) -> Bool {
        job.state == .waiting && (job.kind == .photo || tools != nil)
    }

    private func runLoop() async {
        while !stopRequested, let job = jobs.first(where: { runnable($0) }) {
            await process(job)
        }
        worker = nil
        currentJobID = nil
        etaSeconds = nil
        phase = .finished
        recomputeOverall()
        NSApp.dockTile.badgeLabel = nil
        onBatchFinished?(failureCount, wasCancelled)
    }

    private func process(_ job: MediaJob) async {
        currentJobID = job.id
        cancelCurrent = false
        job.state = .working
        job.progress = 0
        if batchStart == nil { batchStart = Date() }

        switch job.kind {
        case .video: await processVideo(job)
        case .photo: await processPhoto(job)
        }

        if job.state == .done || job.state == .skipped { hasOutputs = true }
        if job.state.isFailure { showLog = true }
        // Skips are instant; counting them would make the ETA wildly optimistic.
        if job.state != .skipped { batchDoneWeight += job.weight }
        recomputeOverall()
    }

    private func processVideo(_ job: MediaJob) async {
        guard let tools else { return fail(job, "ffmpeg not found") }
        let info: VideoInfo?
        if let probed = job.info {
            info = probed
        } else {
            info = await job.probeTask?.value ?? nil
            job.info = info
        }
        guard let info else { return fail(job, "Couldn't read video info") }

        let out = job.out
        let usable = await Task.detached(priority: .utility) {
            // Only reuse outputs that exist, aren't empty and kept the audio
            // (early versions of this tool dropped it).
            FileMeta.size(out) > 0 && (!info.hasAudio || tools.audioStreamCount(out) > 0)
        }.value
        if usable { return skip(job) }
        if FileManager.default.fileExists(atPath: out.path) {
            log("Redo (existing output is empty or has no audio): \(out.lastPathComponent)")
        }

        guard makeOutputFolder(for: job) else { return }
        log("Encode: \(job.src.lastPathComponent)")

        let process = EncodeProcess(
            executable: tools.ffmpeg,
            arguments: FFmpegTools.encodeArguments(src: job.src, out: job.partialURL, info: info, settings: job.settings)
        )
        current = process
        let result = await process.run(duration: info.duration) { [weak self] fraction, speed in
            MainActor.assumeIsolated {
                guard job.state == .working else { return }
                job.progress = fraction
                if speed > 0 { job.speed = speed }
                self?.recomputeOverall()
            }
        }
        current = nil

        switch result {
        case .ok:
            finish(job)
        case .failed(let message):
            let details = process.errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            if !details.isEmpty { log(details) }
            discardPartial(job)
            fail(job, message)
        case .cancelled:
            discardPartial(job)
            log("Cancelled: \(job.src.lastPathComponent)")
            job.state = .cancelled
        }
    }

    private func processPhoto(_ job: MediaJob) async {
        if FileMeta.size(job.out) > 0 { return skip(job) }
        guard makeOutputFolder(for: job) else { return }
        log("Convert: \(job.src.lastPathComponent)")

        let (src, partial, settings) = (job.src, job.partialURL, job.settings)
        let error = await Task.detached(priority: .userInitiated) { () -> String? in
            do {
                try PhotoEncoder.encode(src: src, out: partial, settings: settings)
                return nil
            } catch {
                return error.localizedDescription
            }
        }.value

        if cancelCurrent {
            discardPartial(job)
            job.state = .cancelled
        } else if let error {
            discardPartial(job)
            fail(job, error)
        } else {
            finish(job)
        }
    }

    private func makeOutputFolder(for job: MediaJob) -> Bool {
        do {
            try FileManager.default.createDirectory(at: job.out.deletingLastPathComponent(), withIntermediateDirectories: true)
            return true
        } catch {
            fail(job, "Can't create output folder: \(error.localizedDescription)")
            return false
        }
    }

    private func finish(_ job: MediaJob) {
        let fm = FileManager.default
        do {
            if fm.fileExists(atPath: job.out.path) {
                _ = try fm.replaceItemAt(job.out, withItemAt: job.partialURL)
            } else {
                try fm.moveItem(at: job.partialURL, to: job.out)
            }
        } catch {
            try? fm.removeItem(at: job.partialURL)
            return fail(job, "Couldn't save output: \(error.localizedDescription)")
        }
        FileMeta.copy(from: job.src, to: job.out)
        job.outBytes = FileMeta.size(job.out)
        job.progress = 1
        job.state = .done
        log("Done: \(job.out.lastPathComponent)")
    }

    private func skip(_ job: MediaJob) {
        FileMeta.copy(from: job.src, to: job.out)
        job.outBytes = FileMeta.size(job.out)
        job.progress = 1
        job.state = .skipped
        log("Skip existing: \(job.out.lastPathComponent)")
    }

    private func fail(_ job: MediaJob, _ message: String) {
        job.state = .failed(message)
        log("Failed: \(job.src.lastPathComponent) — \(message)")
    }

    private func log(_ text: String) {
        Log.write(text)
        logLines.append(text)
    }

    // MARK: Progress

    private func recomputeOverall() {
        let active = jobs.filter { $0.state != .cancelled || $0.progress > 0 }
        let total = active.reduce(0) { $0 + $1.weight }
        let done = active.reduce(0) { sum, job in
            sum + job.weight * (job.state.isFinished ? 1 : job.progress)
        }
        overall = total > 0 ? min(1, done / total) : 0

        if phase == .running, let start = batchStart {
            let elapsed = Date().timeIntervalSince(start)
            let currentDone = jobs.first { $0.id == currentJobID }.map { $0.weight * $0.progress } ?? 0
            let processed = batchDoneWeight + currentDone
            let remaining = jobs.reduce(0) { sum, job in
                switch job.state {
                case .waiting: sum + job.weight
                case .working: sum + job.weight * (1 - job.progress)
                default: sum
                }
            }
            etaSeconds = elapsed > 3 && processed > 0 ? remaining / (processed / elapsed) : nil
            let pct = "\(Int(overall * 100))%"
            if NSApp.dockTile.badgeLabel != pct { NSApp.dockTile.badgeLabel = pct }
        }
    }
}
