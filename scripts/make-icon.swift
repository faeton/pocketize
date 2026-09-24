import AppKit

// Renders a Big Sur-style app icon: blue squircle, white phone, play glyph.
let size: CGFloat = 1024
let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext

let inset: CGFloat = 100
let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let tile = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)

ctx.saveGState()
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
shadow.shadowOffset = NSSize(width: 0, height: -10)
shadow.shadowBlurRadius = 24
shadow.set()
NSColor.white.setFill()
tile.fill()
ctx.restoreGState()

let gradient = NSGradient(colors: [
    NSColor(red: 0.36, green: 0.66, blue: 1.00, alpha: 1),
    NSColor(red: 0.10, green: 0.36, blue: 0.90, alpha: 1)
])!
gradient.draw(in: tile, angle: -90)

func symbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSImage {
    let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        .applying(.init(paletteColors: [color]))
    return NSImage(systemSymbolName: name, accessibilityDescription: nil)!.withSymbolConfiguration(config)!
}

func drawCentered(_ img: NSImage, dx: CGFloat = 0, dy: CGFloat = 0) {
    let r = CGRect(x: (size - img.size.width) / 2 + dx, y: (size - img.size.height) / 2 + dy,
                   width: img.size.width, height: img.size.height)
    img.draw(in: r)
}

// Phone body: filled white slab with a subtle shadow.
ctx.saveGState()
let phoneShadow = NSShadow()
phoneShadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
phoneShadow.shadowOffset = NSSize(width: 0, height: -8)
phoneShadow.shadowBlurRadius = 20
phoneShadow.set()
let phone = CGRect(x: size / 2 - 175, y: size / 2 - 300, width: 350, height: 600)
NSColor.white.setFill()
NSBezierPath(roundedRect: phone, xRadius: 70, yRadius: 70).fill()
ctx.restoreGState()

// Screen with play glyph.
let screen = phone.insetBy(dx: 26, dy: 26)
NSGradient(colors: [
    NSColor(red: 0.16, green: 0.20, blue: 0.30, alpha: 1),
    NSColor(red: 0.06, green: 0.08, blue: 0.14, alpha: 1)
])!.draw(in: NSBezierPath(roundedRect: screen, xRadius: 48, yRadius: 48), angle: -90)
// Dynamic island.
NSColor.black.setFill()
NSBezierPath(roundedRect: CGRect(x: size / 2 - 55, y: screen.maxY - 58, width: 110, height: 32), xRadius: 16, yRadius: 16).fill()
drawCentered(symbol("play.fill", pointSize: 150, weight: .bold, color: .white), dx: 10)

image.unlockFocus()

let out = CommandLine.arguments[1]
let rep = NSBitmapImageRep(data: image.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
