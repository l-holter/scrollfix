// Draws ScrollFix's 1024×1024 app icon.  Usage: swift make-icon.swift out.png
import AppKit

let size: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext

func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> NSColor {
    NSColor(deviceRed: r / 255, green: g / 255, blue: b / 255, alpha: a)
}

// Tile: macOS icon grid (824 pt tile, 100 pt margin), with a soft drop shadow.
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: rgb(0, 0, 0, 0.35).cgColor)
rgb(40, 90, 230).setFill(); tilePath.fill()
ctx.restoreGState()
NSGradient(starting: rgb(70, 140, 255), ending: rgb(60, 40, 200))!.draw(in: tilePath, angle: -90)

// Mouse body.
let body = NSRect(x: 230, y: 250, width: 300, height: 500)
let bodyPath = NSBezierPath(roundedRect: body, xRadius: 150, yRadius: 150)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: rgb(10, 10, 60, 0.45).cgColor)
NSColor.white.setFill(); bodyPath.fill()
ctx.restoreGState()
NSGradient(starting: .white, ending: rgb(222, 228, 245))!.draw(in: bodyPath, angle: -90)

// Button split line.
let split = NSBezierPath()
split.move(to: NSPoint(x: body.midX, y: body.maxY - 30))
split.line(to: NSPoint(x: body.midX, y: body.maxY - 190))
split.lineWidth = 8; split.lineCapStyle = .round
rgb(180, 190, 220).setStroke(); split.stroke()

// Scroll wheel.
let wheel = NSBezierPath(roundedRect: NSRect(x: body.midX - 24, y: body.maxY - 175, width: 48, height: 100),
                         xRadius: 24, yRadius: 24)
rgb(60, 80, 220).setFill(); wheel.fill()

// Opposing arrows: "reversed scrolling".
func arrow(x: CGFloat, fromY: CGFloat, toY: CGFloat) {
    let up = toY > fromY
    let shaft = NSBezierPath()
    shaft.move(to: NSPoint(x: x, y: fromY))
    shaft.line(to: NSPoint(x: x, y: toY + (up ? -40 : 40)))
    shaft.lineWidth = 34; shaft.lineCapStyle = .round
    shaft.stroke()
    let head = NSBezierPath()
    let dir: CGFloat = up ? 1 : -1
    head.move(to: NSPoint(x: x, y: toY + dir * 30))
    head.line(to: NSPoint(x: x - 62, y: toY - dir * 55))
    head.line(to: NSPoint(x: x + 62, y: toY - dir * 55))
    head.close()
    head.lineJoinStyle = .round; head.lineWidth = 16
    head.fill(); head.stroke()
}
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 16, color: rgb(10, 10, 60, 0.35).cgColor)
ctx.beginTransparencyLayer(auxiliaryInfo: nil)  // one shadow for the whole group
NSColor.white.setFill(); NSColor.white.setStroke()
arrow(x: 640, fromY: 380, toY: 700)
arrow(x: 760, fromY: 640, toY: 320)
ctx.endTransparencyLayer()
ctx.restoreGState()

NSGraphicsContext.current = nil
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
