import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let queue = EncodeQueue()
    private var window: NSWindow?
    private var settingsWindow: NSWindow?
    private var quitWork: DispatchWorkItem?
    /// True while the current batch came from Finder (service / Open With / Dock drop).
    /// Only those batches auto-quit; files added inside the window keep it open.
    private var externalBatch = false
    /// Set while an external (Finder) addition is being queued.
    private var addingExternally = false
    private var quitting = false
    private var forceQuit = false
    private var signalSources: [DispatchSourceSignal] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenu()
        NSApp.servicesProvider = self
        NSUpdateDynamicServices()
        handleTerminationSignals()

        queue.onBatchFinished = { [weak self] failures, cancelled, blocked in
            self?.batchFinished(failures: failures, cancelled: cancelled, blocked: blocked)
        }
        // Every addition (Finder, window drop, Add Files, Try Again) passes through here,
        // so a pending auto-quit can never fire into new work.
        queue.onWorkAdded = { [weak self] in
            guard let self else { return }
            quitWork?.cancel()
            quitWork = nil
            if !addingExternally { externalBatch = false }
        }

        showMainWindow()
        if UserDefaults.standard.bool(forKey: "ShowSettingsOnLaunch") { showSettings() }

        // Allow `Pocketize.app/Contents/MacOS/Pocketize file…` from scripts.
        let paths = CommandLine.arguments.dropFirst()
            .filter { !$0.hasPrefix("-") && FileManager.default.fileExists(atPath: $0) }
        if !paths.isEmpty {
            enqueue(paths.map { URL(fileURLWithPath: $0) }, external: true)
        }
    }

    /// Open With, Dock-icon drops and `open -a Pocketize file…`.
    func application(_ application: NSApplication, open urls: [URL]) {
        enqueue(urls, external: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Lets the current item stop cleanly (ffmpeg stopped, temp file removed) before
    /// quitting. A photo mid-conversion finishes first; ImageIO can't be interrupted.
    ///
    /// Not `.terminateLater`: AppKit then waits in a run-loop mode where the main
    /// queue and main-actor tasks don't run, so the cleanup could never reply.
    /// Instead: cancel this quit, stop the queue, then quit again.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard queue.isBusy, !forceQuit else {
            ChildProcesses.shared.terminateAll()
            return .terminateNow
        }
        guard !quitting else { return .terminateCancel }
        quitting = true
        queue.stopForQuit {
            NSApp.terminate(nil)
        }
        // Don't let a stuck child hold the app open.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.forceQuit = true
            ChildProcesses.shared.killAll()
            NSApp.terminate(nil)
        }
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        ChildProcesses.shared.killAll()
    }

    // MARK: Finder service

    /// NSMessage "optimizeFiles" in Info.plist → right-click > Services > Open in Pocketize.
    @objc func optimizeFiles(_ pboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>?) {
        let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        enqueue(urls, external: true)
    }

    // MARK: Queue

    /// Adds files. `external` marks Finder-started batches, the only ones that auto-quit.
    func enqueue(_ urls: [URL], external: Bool) {
        // A Finder batch joining work that's already running doesn't make it auto-quit.
        if external, !queue.isBusy { externalBatch = true }
        addingExternally = external
        let added = queue.add(urls)
        addingExternally = false
        showMainWindow()
        if added == 0, !urls.isEmpty { NSSound.beep() }
    }

    private func batchFinished(failures: Int, cancelled: Bool, blocked: Int) {
        if cancelled { return }
        if blocked > 0 {
            // Videos are waiting for ffmpeg; the window explains what to do.
            NSSound(named: "Basso")?.play()
            NSApp.requestUserAttention(.informationalRequest)
            return
        }
        if failures > 0 {
            NSSound(named: "Basso")?.play()
            NSApp.requestUserAttention(.informationalRequest)
            return
        }
        NSSound(named: "Glass")?.play()
        guard externalBatch, EncodeSettings.quitWhenDone else {
            NSApp.requestUserAttention(.informationalRequest)
            return
        }
        // Leave the result on screen for a moment, then get out of the way — unless
        // something new arrived in the meantime.
        let work = DispatchWorkItem { [weak self] in
            guard let self, externalBatch, !queue.isBusy, queue.phase == .finished,
                  queue.failureCount == 0, queue.blockedCount == 0 else { return }
            NSApp.terminate(nil)
        }
        quitWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }

    @objc func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.movie, .image, .folder]
        panel.message = "Choose videos, photos or folders to convert"
        panel.prompt = "Convert"
        let handler: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK else { return }
            self?.enqueue(panel.urls, external: false)
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            handler(panel.runModal())
        }
    }

    // MARK: Windows

    private func showMainWindow() {
        if window == nil {
            let root = ContentView(
                queue: queue,
                chooseFiles: { [weak self] in self?.chooseFiles() },
                addFiles: { [weak self] urls in
                    guard let self else { return false }
                    let before = queue.jobs.count
                    enqueue(urls, external: false)
                    return queue.jobs.count > before
                }
            )
            let host = NSHostingController(rootView: root)
            host.sizingOptions = []
            let window = NSWindow(contentViewController: host)
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.title = "Pocketize"
            window.setContentSize(NSSize(width: 560, height: 500))
            window.center()
            window.setFrameAutosaveName("MainWindow")
            window.isReleasedWhenClosed = false
            self.window = window
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc func showSettings() {
        if settingsWindow == nil {
            let host = NSHostingController(rootView: SettingsView())
            let window = NSWindow(contentViewController: host)
            window.styleMask = [.titled, .closable]
            window.title = "Pocketize Settings"
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    @objc func installQuickAction() {
        QuickAction.shared.installInteractively()
    }

    @objc func openProjectPage() {
        NSWorkspace.shared.open(URL(string: "https://github.com/faeton/pocketize")!)
    }

    @objc func openLog() {
        NSWorkspace.shared.open(Log.url)
    }

    /// Quit cleanly (stopping ffmpeg, removing partial files) on kill/Ctrl-C too.
    private func handleTerminationSignals() {
        for sig in [SIGTERM, SIGINT] {
            signal(sig, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            signalSources.append(source)
        }
    }

    private func buildMenu() {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Pocketize", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        appMenu.addItem(withTitle: "Install Finder Quick Action…", action: #selector(installQuickAction), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Pocketize", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Pocketize", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(withTitle: "", action: nil, keyEquivalent: "").submenu = appMenu

        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Add Files…", action: #selector(chooseFiles), keyEquivalent: "o")
        fileMenu.addItem(.separator())
        fileMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(withTitle: "File", action: nil, keyEquivalent: "").submenu = fileMenu

        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = editMenu

        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        main.addItem(withTitle: "Window", action: nil, keyEquivalent: "").submenu = windowMenu
        NSApp.windowsMenu = windowMenu

        let helpMenu = NSMenu(title: "Help")
        helpMenu.addItem(withTitle: "Pocketize on GitHub", action: #selector(openProjectPage), keyEquivalent: "")
        helpMenu.addItem(withTitle: "Open Log File", action: #selector(openLog), keyEquivalent: "")
        main.addItem(withTitle: "Help", action: nil, keyEquivalent: "").submenu = helpMenu
        NSApp.helpMenu = helpMenu

        NSApp.mainMenu = main
    }
}
