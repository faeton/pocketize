import AppKit

/// A progress bar across the Dock icon, like Finder's copy progress.
@MainActor
enum DockProgress {
    private static var bar: DockProgressView?
    private static var shown = -1

    static func update(_ fraction: Double) {
        // Redrawing the Dock tile is relatively costly; only on whole-percent changes.
        let percent = Int((fraction * 100).rounded(.down))
        guard percent != shown else { return }
        shown = percent
        let tile = NSApp.dockTile
        if bar == nil {
            let view = DockProgressView(frame: NSRect(origin: .zero, size: tile.size))
            bar = view
            tile.contentView = view
        }
        bar?.fraction = fraction
        tile.display()
    }

    static func clear() {
        bar = nil
        shown = -1
        NSApp.dockTile.contentView = nil
        NSApp.dockTile.badgeLabel = nil
        NSApp.dockTile.display()
    }
}

final class DockProgressView: NSView {
    var fraction = 0.0

    override func draw(_ dirtyRect: NSRect) {
        NSApp.applicationIconImage?.draw(in: bounds)

        let inset = bounds.width * 0.12
        let height = max(8, bounds.height * 0.11)
        let track = NSRect(x: inset, y: bounds.height * 0.08, width: bounds.width - inset * 2, height: height)
        let radius = height / 2

        NSColor.black.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius).fill()

        let inner = track.insetBy(dx: 1.5, dy: 1.5)
        let filled = NSRect(x: inner.minX, y: inner.minY,
                            width: max(inner.height, inner.width * min(1, max(0, fraction))), height: inner.height)
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: filled, xRadius: inner.height / 2, yRadius: inner.height / 2).fill()
    }
}
