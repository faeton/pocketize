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
    /// Whether the output goes into the subfolder (decided when queued).
    let inSubfolder: Bool
    /// The output name this file asks for; the queue may pick another one (…-2)
    /// to avoid a file Pocketize doesn't own.
    let preferred: URL
    /// The other placement, checked for an existing up-to-date copy.
    let alternate: URL

    /// Where the output actually goes.
    @Published var out: URL
    /// Video probe; filled in shortly after the job is queued.
    @Published var info: VideoInfo?
    @Published var state: JobState = .waiting
    @Published var progress: Double = 0
    @Published var speed: Double = 0
    @Published var outBytes: Int64 = 0
    @Published var thumbnail: NSImage?

    var thumbnailRequested = false
    var probeTask: Task<VideoInfo?, Never>?
    /// Set by Cancel; checked between steps and after a photo finishes.
    var cancelRequested = false
    var process: EncodeProcess?
    /// Which batch this job belongs to, for the header's progress.
    var batch = 0
    /// When ffmpeg started on it, for measuring encode speed.
    var encodeStartedAt: Date?

    init(src: URL, kind: MediaKind, settings: EncodeSettings, inSubfolder: Bool) {
        self.src = src
        self.kind = kind
        self.settings = settings
        self.inSubfolder = inSubfolder
        preferred = settings.outputURL(for: src, kind: kind, inSubfolder: inSubfolder)
        alternate = settings.outputURL(for: src, kind: kind, inSubfolder: !inSubfolder)
        out = preferred
        srcBytes = FileMeta.size(src)
    }

    /// The tag its output will carry. Reads the original, so it's computed off the main thread.
    func makeProvenance() async -> Provenance {
        let (src, fingerprint) = (src, settings.fingerprint(for: kind))
        return await Task.detached(priority: .utility) { Provenance(source: src, settings: fingerprint) }.value
    }

    /// Untagged files are adopted only in the subfolder, and only with a suffix:
    /// with none, `+iphone/photo.heic` could just as well be the user's own file.
    var mayAdoptLegacy: Bool {
        inSubfolder && !settings.suffix(inSubfolder: true).isEmpty
    }

    /// Whether the encode reports real progress (videos with a known length).
    var hasDeterminateProgress: Bool {
        kind == .video && (info?.duration ?? 0) > 0
    }

    /// Seconds of video to encode; a guess until the probe has run.
    var videoSeconds: Double {
        let duration = info?.duration ?? 0
        return duration > 0 ? duration : 30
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
    @Published private(set) var batchCount = 0
    @Published private(set) var batchFinished = 0
    @Published private(set) var logLines: [String] = []
    @Published private(set) var ffmpegMissing = false
    @Published private(set) var wasCancelled = false
    @Published private(set) var hasOutputs = false
    @Published var showLog = false

    /// Called when the queue stops: (failures, cancelled by user, jobs still blocked on ffmpeg).
    var onBatchFinished: ((Int, Bool, Int) -> Void)?
    /// Called whenever files are added or retried, before work starts.
    var onWorkAdded: (() -> Void)?

    /// Photos convert in parallel (ImageIO is single-threaded per image); videos run
    /// alone, since x264/x265 and the media engine already use the whole machine.
    private let photoConcurrency = max(2, min(6, ProcessInfo.processInfo.activeProcessorCount / 2))

    private var tools: FFmpegTools?
    private var worker: Task<Void, Never>?
    private var stopRequested = false
    private var quitCompletion: (() -> Void)?
    /// Lowercased output paths claimed this session, mapped to the source that claimed
    /// them, so two inputs never share one but the same input can come back to its own.
    private var reserved: [String: String] = [:]
    /// Probes run one at a time, off the main thread.
    private let probeQueue = DispatchQueue(label: "pocketize.probe", qos: .utility)
    /// Holds off idle system sleep while converting (the display may still sleep).
    private var activity: NSObjectProtocol?
    /// Output folders this app created, removed at the end if they stayed empty
    /// (not earlier: a parallel photo may be about to write into one).
    private var createdFolders: Set<URL> = []
    private var currentBatch = 0
    private var stats = BatchStats()

    var failureCount: Int { jobs.filter { $0.state.isFailure }.count }
    var blockedCount: Int { jobs.filter { $0.state == .waiting && !runnable($0) }.count }
    var isBusy: Bool { worker != nil }

    // MARK: Adding

    /// Queues any media found in `urls`; returns how many new files were added.
    @discardableResult
    func add(_ urls: [URL]) -> Int {
        let settings = EncodeSettings.current
        let context = ScanContext(settings: settings)
        let known = Set(jobs.filter { !$0.state.isFinished }.map(\.src))
        var seen = known
        let found = MediaScanner.media(from: urls, context: context).filter { seen.insert($0).inserted }
        guard !found.isEmpty else { return 0 }

        if tools == nil { tools = FFmpegTools.locate() }

        let newJobs = found.compactMap { url in
            MediaKind(url: url).map {
                MediaJob(src: url, kind: $0, settings: settings, inSubfolder: context.usesSubfolder(for: url))
            }
        }
        onWorkAdded?()
        for job in newJobs { job.batch = currentBatch }
        jobs += newJobs
        for job in newJobs { prepare(job) }
        workAdded()
        resume()
        return newJobs.count
    }

    /// Re-checks for ffmpeg after the user installs it.
    func retryFFmpeg() {
        tools = FFmpegTools.locate()
        guard tools != nil else { return updateFFmpegMissing() }
        onWorkAdded?()
        for job in jobs where job.kind == .video && job.info == nil && job.state == .waiting { prepare(job) }
        workAdded()
        resume()
    }

    private func prepare(_ job: MediaJob) {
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
            job.cancelRequested = true
            job.process?.cancel()
        default:
            break
        }
    }

    func cancelAll() {
        stopRequested = true
        wasCancelled = true
        for job in jobs where job.state == .waiting { job.state = .cancelled }
        cancelWorking()
        recomputeOverall()
    }

    func retry(_ job: MediaJob) {
        guard job.state.isFailure || job.state == .cancelled else { return }
        // The same file may have been dropped again meanwhile; never run it twice at once.
        guard !jobs.contains(where: { $0 !== job && $0.src == job.src && !$0.state.isFinished }) else {
            return NSSound.beep()
        }
        onWorkAdded?()
        job.state = .waiting
        job.progress = 0
        job.speed = 0
        job.out = job.preferred
        job.batch = currentBatch
        if job.kind == .video, job.info == nil { prepare(job) }
        workAdded()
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

    /// Stops after cleaning up the current items (ffmpeg stopped, temp files removed),
    /// then calls `completion`. Used when the app quits.
    func stopForQuit(_ completion: @escaping () -> Void) {
        // Flag the encodes as cancelled before any signal goes out, so a stopped
        // ffmpeg reads as cancelled rather than failed.
        stopRequested = true
        cancelWorking()
        ChildProcesses.shared.terminateAll() // probes too
        guard isBusy else { return completion() }
        quitCompletion = completion
    }

    private func cancelWorking() {
        for job in jobs where job.state == .working {
            job.cancelRequested = true
            job.process?.cancel()
        }
    }

    // MARK: Work loop

    /// New or retried work: clears a pending stop and starts the loop if it isn't running.
    private func resume() {
        stopRequested = false
        wasCancelled = false
        updateFFmpegMissing()
        guard worker == nil, jobs.contains(where: { runnable($0) }) else { return }
        if phase != .running {
            // A new batch: progress and time left count only this work.
            currentBatch += 1
            stats = BatchStats()
            for job in jobs where job.state == .waiting { job.batch = currentBatch }
        }
        phase = .running
        recomputeOverall()
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled],
                reason: "Converting videos and photos"
            )
        }
        worker = Task { await runLoop() }
    }

    /// Work arrived: progress may go down again, and the end time is estimated afresh.
    private func workAdded() {
        stats.overallFloor = 0
        stats.predictedEnd = nil
    }

    private func runnable(_ job: MediaJob) -> Bool {
        job.state == .waiting && (job.kind == .photo || tools != nil)
    }

    private func updateFFmpegMissing() {
        ffmpegMissing = tools == nil && jobs.contains { $0.kind == .video && $0.state == .waiting }
    }

    private func runLoop() async {
        await withTaskGroup(of: Void.self) { group in
            var inFlight = 0
            // Re-checks stopRequested and the queue each time, so work added meanwhile runs.
            while true {
                let next = stopRequested ? nil : jobs.first(where: { runnable($0) })
                if let next, next.kind == .photo, inFlight < photoConcurrency {
                    begin(next)
                    group.addTask { await self.process(next) }
                    inFlight += 1
                } else if let next, next.kind == .video, inFlight == 0 {
                    begin(next)
                    await process(next)
                } else if inFlight > 0 {
                    await group.next()
                    inFlight -= 1
                } else {
                    break
                }
            }
        }
        worker = nil
        if let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
        for folder in createdFolders { rmdir(folder.path) } // only succeeds when empty
        createdFolders = []
        currentJobID = nil
        etaSeconds = nil
        phase = .finished
        updateFFmpegMissing()
        recomputeOverall()
        DockProgress.clear()

        if let quitCompletion {
            self.quitCompletion = nil
            return quitCompletion()
        }
        onBatchFinished?(failureCount, wasCancelled, blockedCount)
    }

    /// Marks a job as started; synchronous so the loop never picks it twice.
    private func begin(_ job: MediaJob) {
        currentJobID = job.id
        job.cancelRequested = false
        job.encodeStartedAt = nil
        job.state = .working
        job.progress = 0
        job.speed = 0
        if stats.start == nil { stats.start = Date() }
        if job.kind == .photo { stats.photoStarted() }
    }

    private func process(_ job: MediaJob) async {
        switch job.kind {
        case .video: await processVideo(job)
        case .photo: await processPhoto(job)
        }

        if job.state == .done || job.state == .skipped { hasOutputs = true }
        if job.state.isFailure { showLog = true }
        // Encode speed is measured only from work actually encoded: skips are instant,
        // and failed or cancelled items count only the part they got through.
        switch job.kind {
        case .photo:
            stats.photoFinished(converted: job.state == .done)
        case .video:
            if let started = job.encodeStartedAt {
                let fraction = job.state == .done ? 1 : job.progress
                stats.videoFinished(seconds: job.videoSeconds * fraction, took: Date().timeIntervalSince(started))
            }
        }
        recomputeOverall()
    }

    /// True when the user cancelled this item (or everything) while it was being prepared.
    private func checkCancelled(_ job: MediaJob) -> Bool {
        guard job.cancelRequested || stopRequested else { return false }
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

        let provenance = await job.makeProvenance()
        if checkCancelled(job) { return }
        let decision = await resolveDestination(for: job, provenance: provenance) { url in
            // An untagged file from an older version: reuse only if it isn't empty and
            // kept the audio (early versions of this tool dropped it).
            FileMeta.size(url) > 0 && (!info.hasAudio || tools.audioStreamCount(url) > 0)
        }
        if checkCancelled(job) { return }
        guard let (out, replacing) = handle(decision, for: job, provenance: provenance) else { return }

        guard makeOutputFolder(for: out, job: job) else { return }
        let partial = Destination.partialURL(for: out)
        log("Encode: \(job.src.lastPathComponent)")

        let process = EncodeProcess(
            executable: tools.ffmpeg,
            arguments: FFmpegTools.encodeArguments(src: job.src, out: partial, info: info, settings: job.settings)
        )
        job.process = process
        job.encodeStartedAt = Date()
        let result = await process.run(duration: info.duration) { [weak self] fraction, speed in
            MainActor.assumeIsolated {
                guard job.state == .working else { return }
                job.progress = fraction
                if speed > 0 { job.speed = speed }
                self?.recomputeOverall()
            }
        }
        job.process = nil

        switch result {
        case .ok where !job.cancelRequested:
            publish(job, partial: partial, out: out, replacing: replacing, provenance: provenance)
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
        let provenance = await job.makeProvenance()
        if checkCancelled(job) { return }
        let decision = await resolveDestination(for: job, provenance: provenance) { FileMeta.size($0) > 0 }
        if checkCancelled(job) { return }
        guard let (out, replacing) = handle(decision, for: job, provenance: provenance) else { return }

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

        if job.cancelRequested {
            discard(partial)
            job.state = .cancelled
            log("Cancelled: \(job.src.lastPathComponent)")
        } else if let error {
            discard(partial)
            fail(job, error)
        } else {
            publish(job, partial: partial, out: out, replacing: replacing, provenance: provenance)
        }
    }

    // MARK: Output files

    /// Resolves off the main thread against a snapshot of the reservations. Photos
    /// resolve in parallel, so a name another job claimed meanwhile means trying again.
    private func resolveDestination(
        for job: MediaJob,
        provenance: Provenance,
        legacyIsUsable: @escaping (URL) -> Bool
    ) async -> Destination.Decision {
        let (preferred, alternate, adoptLegacy) = (job.preferred, job.alternate, job.mayAdoptLegacy)
        for _ in 0..<20 {
            let reserved = reserved
            let decision = await Task.detached(priority: .utility) {
                Destination.resolve(
                    preferred: preferred,
                    alternates: [alternate],
                    provenance: provenance,
                    reserved: reserved,
                    adoptLegacy: adoptLegacy,
                    legacyIsUsable: legacyIsUsable
                )
            }.value
            switch decision {
            case .write(let url, _), .reuse(let url, _):
                if let owner = self.reserved[url.path.lowercased()], owner != provenance.source { continue }
            case .none:
                break
            }
            return decision
        }
        return .none("Couldn't pick a free output name for \(preferred.lastPathComponent)")
    }

    /// Applies a destination decision; returns where to write, or nil if the job is settled.
    /// Must run right after `resolveDestination` returns, with no suspension in between.
    private func handle(_ decision: Destination.Decision, for job: MediaJob, provenance: Provenance) -> (URL, Bool)? {
        switch decision {
        case .reuse(let url, let retag):
            reserved[url.path.lowercased()] = provenance.source
            if retag { provenance.write(to: url) }
            job.out = url
            skip(job)
            return nil
        case .write(let url, let replacing):
            reserved[url.path.lowercased()] = provenance.source
            if url != job.preferred {
                log("\(job.preferred.lastPathComponent) belongs to another file; saving as \(url.lastPathComponent)")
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
        let folder = out.deletingLastPathComponent()
        guard !FileManager.default.fileExists(atPath: folder.path) else { return true }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            createdFolders.insert(folder)
            return true
        } catch {
            fail(job, "Can't create output folder: \(error.localizedDescription)")
            return false
        }
    }

    private func discard(_ partial: URL) {
        try? FileManager.default.removeItem(at: partial)
    }

    private func publish(_ job: MediaJob, partial: URL, out: URL, replacing: Bool, provenance: Provenance) {
        do {
            try Destination.publish(partial, to: out, replacing: replacing, provenance: provenance)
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

    /// Progress is time-based: each job counts for how long it's expected to take,
    /// from speeds measured in this batch (or rough defaults until there are some).
    /// That keeps a mixed batch of quick photos and long videos moving evenly, and the
    /// bar never jumps back unless new work arrives.
    private func recomputeOverall() {
        let batch = jobs.filter { $0.batch == currentBatch && ($0.state != .cancelled || $0.progress > 0) }
        batchCount = batch.count
        batchFinished = batch.filter { $0.state.isFinished }.count

        guard phase == .running else {
            overall = batch.isEmpty ? 0 : Double(batchFinished) / Double(batch.count)
            etaSeconds = nil
            return
        }

        let model = CostModel(stats: stats, photoConcurrency: photoConcurrency, settings: batch.first?.settings ?? EncodeSettings())
        var remaining = 0.0, total = 0.0
        for job in batch {
            let cost = model.cost(of: job)
            total += cost
            switch job.state {
            case .waiting: remaining += cost
            case .working: remaining += model.remaining(of: job)
            default: break
            }
        }

        let now = Date()
        let elapsed = stats.start.map { now.timeIntervalSince($0) } ?? 0
        // Smooth the predicted end time rather than the countdown, so the countdown
        // still ticks down steadily while estimates wobble.
        let rawEnd = now.addingTimeInterval(remaining)
        if let previous = stats.predictedEnd, let last = stats.lastEstimate {
            let alpha = 1 - exp(-now.timeIntervalSince(last) / 4)
            let smoothed = previous.addingTimeInterval(rawEnd.timeIntervalSince(previous) * alpha)
            // Never let smoothing put the end in the past (or near it) while work remains.
            stats.predictedEnd = max(smoothed, now.addingTimeInterval(remaining / 2))
        } else {
            stats.predictedEnd = rawEnd
        }
        stats.lastEstimate = now
        let smoothedRemaining = max(0, stats.predictedEnd!.timeIntervalSince(now))

        // Something real to go on: a finished item, or ffmpeg reporting its speed.
        let measured = model.isMeasured || batch.contains {
            $0.state == .working && $0.kind == .video && $0.speed > 0 && $0.hasDeterminateProgress
        }
        let fraction: Double
        if measured, elapsed > 0 {
            fraction = elapsed / (elapsed + smoothedRemaining)
        } else {
            fraction = total > 0 ? 1 - remaining / total : 0
        }
        // 100% only once everything has actually finished.
        let ceiling = batchFinished == batch.count ? 1 : 0.99
        overall = min(ceiling, max(stats.overallFloor, fraction))
        stats.overallFloor = overall

        etaSeconds = measured && elapsed > 3 ? smoothedRemaining : nil
        DockProgress.update(overall)
    }
}

/// Speeds measured during one batch.
struct BatchStats {
    var start: Date?
    var overallFloor = 0.0
    var predictedEnd: Date?
    var lastEstimate: Date?

    /// Wall-clock time with at least one photo converting (photos run in parallel,
    /// videos alone, so the two never overlap).
    private(set) var photoTime: TimeInterval = 0
    private(set) var photosConverted = 0
    private var photosInFlight = 0
    private var photoActiveSince: Date?

    private(set) var videoTime: TimeInterval = 0
    private(set) var videoSecondsEncoded = 0.0

    mutating func photoStarted() {
        if photosInFlight == 0 { photoActiveSince = Date() }
        photosInFlight += 1
    }

    mutating func photoFinished(converted: Bool) {
        if converted { photosConverted += 1 }
        photosInFlight = max(0, photosInFlight - 1)
        if photosInFlight == 0, let since = photoActiveSince {
            photoTime += Date().timeIntervalSince(since)
            photoActiveSince = nil
        }
    }

    /// Photo time including the stretch still running.
    var livePhotoTime: TimeInterval {
        photoTime + (photoActiveSince.map { Date().timeIntervalSince($0) } ?? 0)
    }

    mutating func videoFinished(seconds: Double, took: TimeInterval) {
        guard seconds > 0, took > 0 else { return }
        videoSecondsEncoded += seconds
        videoTime += took
    }
}

/// Expected seconds of work per job.
@MainActor
struct CostModel {
    /// Wall-clock seconds per photo, with photos running in parallel.
    let secondsPerPhoto: Double
    /// Wall-clock seconds per second of video.
    let secondsPerVideoSecond: Double
    let isMeasured: Bool

    init(stats: BatchStats, photoConcurrency: Int, settings: EncodeSettings) {
        // Floored so a burst of instant conversions can't make the remaining photos free.
        let measuredPhoto = stats.photosConverted >= 1 ? max(0.02, stats.livePhotoTime / Double(stats.photosConverted)) : nil
        let measuredVideo = stats.videoSecondsEncoded >= 5 ? max(0.005, stats.videoTime / stats.videoSecondsEncoded) : nil
        secondsPerPhoto = measuredPhoto ?? 0.6 / Double(photoConcurrency)
        secondsPerVideoSecond = measuredVideo ?? Self.videoPrior(settings)
        isMeasured = stats.photosConverted > 0 || stats.videoSecondsEncoded > 0
    }

    /// Rough encode cost before anything has been measured (Apple silicon, 30 fps source).
    private static func videoPrior(_ s: EncodeSettings) -> Double {
        let base = s.hardware ? 0.12 : (s.codec == .hevc ? 0.9 : 0.35)
        let scale = [Resolution.hd720: 0.5, .hd1080: 1.0, .uhd4k: 3.0][s.resolution]!
        return base * scale
    }

    func cost(of job: MediaJob) -> Double {
        switch job.kind {
        case .photo: secondsPerPhoto
        case .video: job.videoSeconds * secondsPerVideoSecond
        }
    }

    func remaining(of job: MediaJob) -> Double {
        switch job.kind {
        case .photo:
            return secondsPerPhoto / 2
        case .video:
            let left = (1 - job.progress) * job.videoSeconds
            // ffmpeg's own speed for this file beats the batch average.
            return job.speed > 0 && job.hasDeterminateProgress ? left / job.speed : left * secondsPerVideoSecond
        }
    }
}
