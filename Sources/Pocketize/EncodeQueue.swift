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
    let srcBytes: Int64

    /// Where the output goes. Starts as the preferred name; the queue may pick
    /// another one (…-2) to avoid a file Pocketize doesn't own.
    @Published var out: URL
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

    var provenance: Provenance {
        Provenance(source: src, settings: settings.fingerprint(for: kind))
    }

    /// Whether the encode reports real progress (videos with a known length).
    var hasDeterminateProgress: Bool {
        kind == .video && (info?.duration ?? 0) > 0
    }

    /// Relative cost used for overall progress and ETA: seconds of video, ~1 per photo.
    var weight: Double {
        switch kind {
        case .video:
            let duration = info?.duration ?? 0
            return duration > 0 ? duration : 30
        case .photo:
            return 1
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

    /// Called when the queue stops: (failures, cancelled by user, jobs still blocked on ffmpeg).
    var onBatchFinished: ((Int, Bool, Int) -> Void)?
    /// Called whenever files are added or retried, before work starts.
    var onWorkAdded: (() -> Void)?

    private var tools: FFmpegTools?
    private var worker: Task<Void, Never>?
    private var current: EncodeProcess?
    private var stopRequested = false
    private var cancelCurrent = false
    private var quitCompletion: (() -> Void)?
    /// Lowercased output paths claimed this session, so two inputs never share one.
    private var reserved: Set<String> = []
    /// Probes run one at a time, off the main thread.
    private let probeQueue = DispatchQueue(label: "pocketize.probe", qos: .utility)
    private var batchStart: Date?
    private var batchDoneWeight = 0.0

    var failureCount: Int { jobs.filter { $0.state.isFailure }.count }
    var blockedCount: Int { jobs.filter { $0.state == .waiting && !runnable($0) }.count }
    var isBusy: Bool { worker != nil }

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
        onWorkAdded?()
        jobs += newJobs
        for job in newJobs { prepare(job) }
        resume()
        return newJobs.count
    }

    /// Re-checks for ffmpeg after the user installs it.
    func retryFFmpeg() {
        tools = FFmpegTools.locate()
        guard tools != nil else { return updateFFmpegMissing() }
        onWorkAdded?()
        for job in jobs where job.kind == .video && job.info == nil && job.state == .waiting { prepare(job) }
        resume()
    }

    private func prepare(_ job: MediaJob) {
        Thumbnails.load(for: job)
        guard job.kind == .video, let tools else { return }
        let src = job.src
        let queue = probeQueue
        let task = Task {
            await withCheckedContinuation { continuation in
                queue.async { continuation.resume(returning: tools.probe(src)) }
            }
        }
        job.probeTask = task
        Task {
            let info = await task.value
            if job.info == nil { job.info = info }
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
        onWorkAdded?()
        job.state = .waiting
        job.progress = 0
        job.speed = 0
        if job.kind == .video, job.info == nil { prepare(job) }
        resume()
    }

    func revealOutputs() {
        let urls = jobs
            .filter { $0.state == .done || $0.state == .skipped }
            .map(\.out)
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    /// Stops after cleaning up the current item (ffmpeg stopped, temp file removed),
    /// then calls `completion`. Used when the app quits.
    func stopForQuit(_ completion: @escaping () -> Void) {
        ChildProcesses.shared.terminateAll() // probes too
        guard isBusy else { return completion() }
        quitCompletion = completion
        stopRequested = true
        cancelCurrent = true
        current?.cancel()
    }

    // MARK: Work loop

    /// New or retried work: clears a pending stop and starts the loop if it isn't running.
    private func resume() {
        stopRequested = false
        wasCancelled = false
        updateFFmpegMissing()
        guard worker == nil, jobs.contains(where: { runnable($0) }) else { return }
        if phase != .running {
            batchStart = nil
            batchDoneWeight = 0
        }
        phase = .running
        worker = Task { await runLoop() }
    }

    private func runnable(_ job: MediaJob) -> Bool {
        job.state == .waiting && (job.kind == .photo || tools != nil)
    }

    private func updateFFmpegMissing() {
        ffmpegMissing = tools == nil && jobs.contains { $0.kind == .video && $0.state == .waiting }
    }

    private func runLoop() async {
        // Re-checks stopRequested each time, so work added during a stop still runs.
        while !stopRequested, let job = jobs.first(where: { runnable($0) }) {
            await process(job)
        }
        worker = nil
        currentJobID = nil
        etaSeconds = nil
        phase = .finished
        updateFFmpegMissing()
        recomputeOverall()
        NSApp.dockTile.badgeLabel = nil

        if let quitCompletion {
            self.quitCompletion = nil
            return quitCompletion()
        }
        onBatchFinished?(failureCount, wasCancelled, blockedCount)
    }

    private func process(_ job: MediaJob) async {
        currentJobID = job.id
        cancelCurrent = false
        job.state = .working
        job.progress = 0
        job.speed = 0
        if batchStart == nil { batchStart = Date() }

        switch job.kind {
        case .video: await processVideo(job)
        case .photo: await processPhoto(job)
        }

        if job.state == .done || job.state == .skipped { hasOutputs = true }
        if job.state.isFailure { showLog = true }
        // Throughput for the ETA comes only from work actually encoded: skips are
        // instant, and failed or cancelled items count only the part they got through.
        switch job.state {
        case .done: batchDoneWeight += job.weight
        case .failed, .cancelled: batchDoneWeight += job.weight * job.progress
        default: break
        }
        recomputeOverall()
    }

    /// True when the user cancelled this item (or everything) while it was being prepared.
    private func checkCancelled(_ job: MediaJob) -> Bool {
        guard cancelCurrent || stopRequested else { return false }
        job.state = .cancelled
        log("Cancelled: \(job.src.lastPathComponent)")
        return true
    }

    private func processVideo(_ job: MediaJob) async {
        guard let tools else { return fail(job, "ffmpeg not found") }
        let info: VideoInfo?
        if let probed = job.info {
            info = probed
        } else {
            if job.probeTask == nil { prepare(job) }
            info = await job.probeTask?.value ?? nil
            job.info = info
        }
        if checkCancelled(job) { return }
        guard let info else { return fail(job, "Couldn't read video info") }

        let decision = await resolveDestination(for: job) { url in
            // An untagged file from an older version: reuse only if it isn't empty and
            // kept the audio (early versions of this tool dropped it).
            FileMeta.size(url) > 0 && (!info.hasAudio || tools.audioStreamCount(url) > 0)
        }
        if checkCancelled(job) { return }
        guard let (out, replacing) = handle(decision, for: job) else { return }

        guard makeOutputFolder(for: out, job: job) else { return }
        let partial = Destination.partialURL(for: out)
        log("Encode: \(job.src.lastPathComponent)")

        let process = EncodeProcess(
            executable: tools.ffmpeg,
            arguments: FFmpegTools.encodeArguments(src: job.src, out: partial, info: info, settings: job.settings)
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
        case .ok where !cancelCurrent:
            publish(job, partial: partial, out: out, replacing: replacing)
        case .ok, .cancelled:
            discard(partial)
            job.state = .cancelled
            log("Cancelled: \(job.src.lastPathComponent)")
        case .failed(let message):
            let details = process.errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            if !details.isEmpty { log(details) }
            discard(partial)
            fail(job, message)
        }
    }

    private func processPhoto(_ job: MediaJob) async {
        let decision = await resolveDestination(for: job) { FileMeta.size($0) > 0 }
        if checkCancelled(job) { return }
        guard let (out, replacing) = handle(decision, for: job) else { return }

        guard makeOutputFolder(for: out, job: job) else { return }
        let partial = Destination.partialURL(for: out)
        log("Convert: \(job.src.lastPathComponent)")

        // ImageIO can't be interrupted; a cancel takes effect once this photo is written.
        let (src, settings) = (job.src, job.settings)
        let error = await Task.detached(priority: .userInitiated) { () -> String? in
            do {
                try PhotoEncoder.encode(src: src, out: partial, settings: settings)
                return nil
            } catch {
                return error.localizedDescription
            }
        }.value

        if cancelCurrent {
            discard(partial)
            job.state = .cancelled
            log("Cancelled: \(job.src.lastPathComponent)")
        } else if let error {
            discard(partial)
            fail(job, error)
        } else {
            publish(job, partial: partial, out: out, replacing: replacing)
        }
    }

    // MARK: Output files

    private func resolveDestination(for job: MediaJob, legacyIsUsable: @escaping (URL) -> Bool) async -> Destination.Decision {
        let (src, preferred, provenance, reserved) = (job.src, job.out, job.provenance, reserved)
        let adoptLegacy = job.settings.outputMode == .subfolder
        return await Task.detached(priority: .utility) {
            Destination.resolve(
                source: src,
                preferred: preferred,
                provenance: provenance,
                reserved: reserved,
                adoptLegacy: adoptLegacy,
                legacyIsUsable: legacyIsUsable
            )
        }.value
    }

    /// Applies a destination decision; returns where to write, or nil if the job is settled.
    private func handle(_ decision: Destination.Decision, for job: MediaJob) -> (URL, Bool)? {
        switch decision {
        case .reuse(let url):
            reserved.insert(url.path.lowercased())
            job.out = url
            skip(job)
            return nil
        case .write(let url, let replacing):
            reserved.insert(url.path.lowercased())
            if url != job.out {
                log("\(job.out.lastPathComponent) belongs to another file; saving as \(url.lastPathComponent)")
            }
            job.out = url
            if replacing { log("Redo (settings or original changed): \(url.lastPathComponent)") }
            return (url, replacing)
        case .none(let message):
            fail(job, message)
            return nil
        }
    }

    private func makeOutputFolder(for out: URL, job: MediaJob) -> Bool {
        do {
            try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
            return true
        } catch {
            fail(job, "Can't create output folder: \(error.localizedDescription)")
            return false
        }
    }

    /// Removes a temp file, and its folder too if that leaves it empty.
    private func discard(_ partial: URL) {
        try? FileManager.default.removeItem(at: partial)
        rmdir(partial.deletingLastPathComponent().path) // only succeeds when empty
    }

    private func publish(_ job: MediaJob, partial: URL, out: URL, replacing: Bool) {
        do {
            try Destination.publish(partial, to: out, replacing: replacing, provenance: job.provenance)
        } catch {
            discard(partial)
            return fail(job, "Couldn't save: \(error.localizedDescription)")
        }
        FileMeta.copy(from: job.src, to: out)
        job.outBytes = FileMeta.size(out)
        job.progress = 1
        job.state = .done
        log("Done: \(out.lastPathComponent)")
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

        guard phase == .running, let start = batchStart else { return }
        let elapsed = Date().timeIntervalSince(start)
        let working = jobs.first { $0.id == currentJobID && $0.state == .working }
        let processed = batchDoneWeight + (working.map { $0.weight * $0.progress } ?? 0)
        let remaining = jobs.reduce(0) { sum, job in
            switch job.state {
            case .waiting: sum + job.weight
            case .working: sum + job.weight * (1 - job.progress)
            default: sum
            }
        }
        // No ETA while a video of unknown length is running: there's nothing to measure.
        let measurable = working?.kind != .video || working?.hasDeterminateProgress == true
        etaSeconds = measurable && elapsed > 3 && processed > 0 ? remaining / (processed / elapsed) : nil
        let pct = "\(Int(overall * 100))%"
        if NSApp.dockTile.badgeLabel != pct { NSApp.dockTile.badgeLabel = pct }
    }
}
