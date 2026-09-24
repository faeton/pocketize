import AppKit

/// The "Optimize for iPhone" Finder Quick Action, bundled in the app and copied to
/// ~/Library/Services on request. Quick Actions show up directly in Finder's
/// right-click menu (and the Preview pane / Touch Bar), unlike app Services,
/// which are buried under Services.
@MainActor
final class QuickAction: ObservableObject {
    static let shared = QuickAction()

    static let fileName = "Optimize for iPhone.workflow"

    @Published private(set) var isInstalled = false

    private var installedURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Services", isDirectory: true)
            .appendingPathComponent(Self.fileName, isDirectory: true)
    }

    private var bundledURL: URL? {
        Bundle.main.resourceURL?.appendingPathComponent(Self.fileName, isDirectory: true)
    }

    var isAvailable: Bool {
        bundledURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
    }

    private init() {
        refresh()
    }

    func refresh() {
        isInstalled = FileManager.default.fileExists(atPath: installedURL.path)
    }

    func install() throws {
        guard let bundledURL, isAvailable else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey: "The Quick Action is missing from the app bundle."])
        }
        let fm = FileManager.default
        try fm.createDirectory(at: installedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: installedURL.path) {
            try fm.removeItem(at: installedURL)
        }
        try fm.copyItem(at: bundledURL, to: installedURL)
        Self.refreshServices()
        refresh()
    }

    func uninstall() throws {
        if FileManager.default.fileExists(atPath: installedURL.path) {
            try FileManager.default.trashItem(at: installedURL, resultingItemURL: nil)
        }
        Self.refreshServices()
        refresh()
    }

    /// Installs, reporting the outcome in an alert.
    func installInteractively() {
        do {
            try install()
            let alert = NSAlert()
            alert.messageText = "Quick Action Installed"
            alert.informativeText = "Select videos or photos in Finder, right-click, and choose Quick Actions › Optimize for iPhone.\n\nIf it doesn't appear, enable it in System Settings › General › Login Items & Extensions › Finder."
            alert.runModal()
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// Makes Finder pick up the new or removed workflow without logging out.
    private static func refreshServices() {
        NSUpdateDynamicServices()
        let pbs = Process()
        pbs.executableURL = URL(fileURLWithPath: "/System/Library/CoreServices/pbs")
        pbs.arguments = ["-update"]
        try? pbs.run()
    }
}
