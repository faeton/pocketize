import SwiftUI

enum Fmt {
    static func bytes(_ value: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: value, countStyle: .file)
    }

    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        return s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
            : String(format: "%d:%02d", s / 60, s % 60)
    }

    static func remaining(_ seconds: Double) -> String {
        if seconds < 60 { return "Less than a minute left" }
        let f = DateComponentsFormatter()
        f.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute]
        f.unitsStyle = .full
        f.maximumUnitCount = 2
        return "About \(f.string(from: seconds) ?? "") left"
    }
}

struct ContentView: View {
    @ObservedObject var queue: EncodeQueue
    let chooseFiles: () -> Void
    let addFiles: ([URL]) -> Bool
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            if queue.jobs.isEmpty {
                DropZoneView(targeted: dropTargeted, chooseFiles: chooseFiles)
            } else {
                HeaderView(queue: queue)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 16)

                Divider()

                if queue.ffmpegMissing {
                    FFmpegMissingView(queue: queue)
                    Divider()
                }

                JobList(queue: queue)
                    .overlay {
                        if dropTargeted {
                            RoundedRectangle(cornerRadius: 8)
                                .strokeBorder(Color.accentColor, lineWidth: 3)
                                .padding(4)
                        }
                    }

                if queue.showLog {
                    Divider()
                    LogView(lines: queue.logLines)
                        .frame(height: 130)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                Divider()

                FooterView(queue: queue, chooseFiles: chooseFiles)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
            }
        }
        .frame(minWidth: 480, minHeight: 360)
        .animation(.smooth(duration: 0.25), value: queue.showLog)
        .dropDestination(for: URL.self) { urls, _ in
            addFiles(urls)
        } isTargeted: { dropTargeted = $0 }
    }
}

struct DropZoneView: View {
    let targeted: Bool
    let chooseFiles: () -> Void
    @ObservedObject private var quickAction = QuickAction.shared

    var body: some View {
        VStack(spacing: 0) {
            dropArea
            if !quickAction.isInstalled, quickAction.isAvailable {
                quickActionBanner
                    .padding([.horizontal, .bottom], 20)
            }
        }
        .onAppear { quickAction.refresh() }
    }

    private var quickActionBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "cursorarrow.click.2")
                .font(.title2)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text("Add to Finder").font(.headline)
                Text("Right-click any video or photo › Quick Actions › Optimize for iPhone")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Install") { quickAction.installInteractively() }
        }
        .padding(14)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var dropArea: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.and.arrow.down.on.square")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(targeted ? Color.accentColor : .secondary)
                .symbolEffect(.bounce, value: targeted)
            Text("Drop Videos or Photos")
                .font(.title2.weight(.semibold))
            Text("They'll be converted into small, iPhone-friendly copies.\nOriginals are never changed.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Choose Files…", action: chooseFiles)
                .controlSize(.large)
                .padding(.top, 4)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    targeted ? Color.accentColor : Color.secondary.opacity(0.35),
                    style: StrokeStyle(lineWidth: 2, dash: [8, 6])
                )
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(targeted ? Color.accentColor.opacity(0.08) : .clear)
                )
                .padding(20)
        )
        .animation(.easeOut(duration: 0.15), value: targeted)
    }
}

struct FFmpegMissingView: View {
    @ObservedObject var queue: EncodeQueue
    private let command = "brew install ffmpeg"

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.title3)
            VStack(alignment: .leading, spacing: 6) {
                Text("Videos need ffmpeg").font(.headline)
                Text("Install it with Homebrew, then press Check Again. Photos don't need it.")
                    .foregroundStyle(.secondary)
                HStack {
                    Text(command)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(command, forType: .string)
                    }
                    Spacer()
                    Button("Check Again") { queue.retryFFmpeg() }
                }
            }
        }
        .padding(16)
        .background(Color.orange.opacity(0.08))
    }
}

struct HeaderView: View {
    @ObservedObject var queue: EncodeQueue

    private var icon: (name: String, color: Color) {
        switch queue.phase {
        case .idle, .running: ("iphone.gen3", .accentColor)
        case .finished:
            if queue.wasCancelled { ("xmark", .gray) }
            else if queue.blockedCount > 0 { ("hourglass", .orange) }
            else if queue.failureCount > 0 { ("exclamationmark.triangle.fill", .orange) }
            else { ("checkmark", .green) }
        }
    }

    private var title: String {
        switch queue.phase {
        case .idle, .running: "Optimizing for iPhone"
        case .finished:
            if queue.wasCancelled { "Cancelled" }
            else if queue.blockedCount > 0 { "Waiting for ffmpeg" }
            else if queue.failureCount > 0 { "Finished with Errors" }
            else { "All Done" }
        }
    }

    private var subtitle: String {
        switch queue.phase {
        case .idle:
            return "Preparing…"
        case .running:
            var parts = ["\(queue.batchFinished) of \(queue.batchCount) done"]
            parts.append(queue.etaSeconds.map(Fmt.remaining) ?? "Estimating time…")
            return parts.joined(separator: " · ")
        case .finished:
            return summary
        }
    }

    private var summary: String {
        let done = queue.jobs.filter { $0.state == .done }
        let skipped = queue.jobs.filter { $0.state == .skipped }.count
        var parts: [String] = []
        if !done.isEmpty { parts.append("\(done.count) converted") }
        if skipped > 0 { parts.append("\(skipped) skipped") }
        if queue.failureCount > 0 { parts.append("\(queue.failureCount) failed") }
        if queue.blockedCount > 0 { parts.append("\(queue.blockedCount) waiting for ffmpeg") }
        let srcBytes = done.reduce(0) { $0 + $1.srcBytes }
        let outBytes = done.reduce(0) { $0 + $1.outBytes }
        if srcBytes > 0 { parts.append("\(Fmt.bytes(srcBytes)) → \(Fmt.bytes(outBytes))") }
        return parts.isEmpty ? "Nothing was converted" : parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(icon.color.gradient)
                Image(systemName: icon.name)
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .symbolEffect(.pulse, isActive: queue.phase == .running)
                    .contentTransition(.symbolEffect(.replace))
            }
            .frame(width: 46, height: 46)
            .shadow(color: .black.opacity(0.12), radius: 2, y: 1)

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(title).font(.headline)
                    Spacer()
                    if queue.phase == .running {
                        Text(queue.overall, format: .percent.precision(.fractionLength(0)))
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .contentTransition(.numericText())
                    }
                }

                // Eased between updates so the bar glides instead of stepping.
                ProgressView(value: queue.overall)
                    .progressViewStyle(.linear)
                    .tint(queue.phase == .finished ? icon.color : .accentColor)
                    .animation(.linear(duration: 0.6), value: queue.overall)

                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
    }
}

struct JobList: View {
    @ObservedObject var queue: EncodeQueue

    var body: some View {
        ScrollViewReader { proxy in
            List(queue.jobs) { job in
                JobRow(
                    job: job,
                    cancel: { queue.cancel(job) },
                    retry: { queue.retry(job) }
                )
                .id(job.id)
            }
            .listStyle(.inset)
            .onChange(of: queue.currentJobID) { _, id in
                guard let id else { return }
                withAnimation { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }
}

struct JobRow: View {
    @ObservedObject var job: MediaJob
    let cancel: () -> Void
    let retry: () -> Void
    @State private var hovering = false

    private var outputExists: Bool { job.state == .done || job.state == .skipped }

    var body: some View {
        HStack(spacing: 12) {
            thumbnail

            VStack(alignment: .leading, spacing: 3) {
                Text(job.src.lastPathComponent)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(job.state == .cancelled ? .secondary : .primary)

                if job.state == .working {
                    if job.hasDeterminateProgress {
                        ProgressView(value: job.progress)
                            .progressViewStyle(.linear)
                            .controlSize(.small)
                            .animation(.linear(duration: 0.5), value: job.progress)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                            .controlSize(.small)
                    }
                }

                Text(detail)
                    .font(.caption)
                    .foregroundStyle(job.state.isFailure ? .red : .secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(detail)
            }

            Spacer(minLength: 8)

            trailing
                .frame(width: 22)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { reveal(outputExists ? job.out : job.src) }
        // Thumbnails load as rows scroll into view, not all at once for a big folder.
        .onAppear { Thumbnails.load(for: job) }
        .contextMenu {
            Button("Show Converted File in Finder") { reveal(job.out) }.disabled(!outputExists)
            Button("Show Original in Finder") { reveal(job.src) }
            Divider()
            if job.state.isFailure || job.state == .cancelled {
                Button("Try Again", action: retry)
            }
            if !job.state.isFinished {
                Button("Cancel", action: cancel)
            }
        }
    }

    private var thumbnail: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image = job.thumbnail {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else {
                Image(systemName: job.kind == .video ? "film" : "photo")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 64, height: 40)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(.separator, lineWidth: 0.5)
        )
        .opacity(job.state == .cancelled ? 0.5 : 1)
        .animation(.easeOut(duration: 0.2), value: job.thumbnail != nil)
    }

    private var detail: String {
        switch job.state {
        case .waiting:
            var parts = ["Waiting"]
            if let duration = job.info?.duration, duration > 0 { parts.append(Fmt.clock(duration)) }
            parts.append(Fmt.bytes(job.srcBytes))
            return parts.joined(separator: " · ")
        case .working:
            guard job.kind == .video else { return "Converting to HEIC…" }
            guard job.hasDeterminateProgress else {
                return job.speed > 0 ? String(format: "Encoding · %.1f×", job.speed) : "Encoding…"
            }
            var parts = ["\(Int(job.progress * 100))%"]
            if job.speed > 0 {
                parts.append(String(format: "%.1f×", job.speed))
                if let duration = job.info?.duration, duration > 0 {
                    parts.append("\(Fmt.clock((1 - job.progress) * duration / job.speed)) left")
                }
            }
            return parts.joined(separator: " · ")
        case .done:
            let saved = job.srcBytes > 0 ? 1 - Double(job.outBytes) / Double(job.srcBytes) : 0
            let pct = Int((saved * 100).rounded())
            let change = pct >= 0 ? "−\(pct)%" : "+\(-pct)%"
            return "\(Fmt.bytes(job.srcBytes)) → \(Fmt.bytes(job.outBytes)) (\(change))"
        case .skipped:
            return "Already converted · \(Fmt.bytes(job.outBytes))"
        case .failed(let message):
            return message
        case .cancelled:
            return "Cancelled"
        }
    }

    @ViewBuilder private var trailing: some View {
        if hovering, !job.state.isFinished {
            Button(action: cancel) { Image(systemName: "xmark.circle.fill") }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Cancel")
        } else if hovering, job.state.isFailure || job.state == .cancelled {
            Button(action: retry) { Image(systemName: "arrow.clockwise.circle.fill") }
                .buttonStyle(.borderless)
                .foregroundStyle(Color.accentColor)
                .help("Try Again")
        } else if hovering, outputExists {
            Button { reveal(job.out) } label: { Image(systemName: "magnifyingglass.circle.fill") }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Show in Finder")
        } else {
            statusIcon
        }
    }

    @ViewBuilder private var statusIcon: some View {
        switch job.state {
        case .waiting:
            Image(systemName: "clock").foregroundStyle(.tertiary)
        case .working:
            ProgressView().controlSize(.small)
        case .done:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                .transition(.scale.combined(with: .opacity))
        case .skipped:
            Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red)
        case .cancelled:
            Image(systemName: "minus.circle").foregroundStyle(.tertiary)
        }
    }

    private func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

struct LogView: View {
    let lines: [String]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(lines.joined(separator: "\n"))
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                Color.clear.frame(height: 1).id("end")
            }
            .background(Color(nsColor: .textBackgroundColor))
            .onChange(of: lines.count) { _, _ in proxy.scrollTo("end", anchor: .bottom) }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
        }
    }
}

struct FooterView: View {
    @ObservedObject var queue: EncodeQueue
    let chooseFiles: () -> Void

    var body: some View {
        HStack {
            Button {
                queue.showLog.toggle()
            } label: {
                Label(queue.showLog ? "Hide Log" : "Show Log", systemImage: "text.alignleft")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)

            Button(action: chooseFiles) {
                Label("Add Files", systemImage: "plus")
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .padding(.leading, 8)

            Spacer()

            Button("Show in Finder") { queue.revealOutputs() }
                .disabled(!queue.hasOutputs)

            if queue.phase == .running {
                Button("Cancel All", role: .cancel) { queue.cancelAll() }
                    .keyboardShortcut(.cancelAction)
            } else {
                Button("Done") { NSApp.terminate(nil) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .controlSize(.large)
    }
}
