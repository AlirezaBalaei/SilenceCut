import AppKit
// Draws the app icon: a film-strip timeline with a waveform where the silent part is cut out.
let out = CommandLine.arguments[1]
func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px) / 1024
    let bg = NSBezierPath(roundedRect: NSRect(x: 100*s, y: 100*s, width: 824*s, height: 824*s), xRadius: 185*s, yRadius: 185*s)
    NSGradient(starting: NSColor(srgbRed: 0.13, green: 0.15, blue: 0.22, alpha: 1), ending: NSColor(srgbRed: 0.05, green: 0.06, blue: 0.09, alpha: 1))!.draw(in: bg, angle: -90)
    // waveform bars, with a gap in the middle (the removed silence)
    let heights: [CGFloat] = [120, 260, 380, 300, 180, 340, 420, 260, 140, 0, 0, 0, 150, 300, 440, 360, 220, 330, 250, 130]
    let barW = 26*s, gap = 10*s
    var x = 512*s - (CGFloat(heights.count) * (barW + gap) - gap) / 2
    for (i, h) in heights.enumerated() {
        if h > 0 {
            let r = NSRect(x: x, y: 512*s - h*s/2, width: barW, height: h*s)
            (i < 9 ? NSColor(srgbRed: 0.3, green: 0.86, blue: 0.52, alpha: 1) : NSColor(srgbRed: 0.35, green: 0.62, blue: 1, alpha: 1)).setFill()
            NSBezierPath(roundedRect: r, xRadius: barW/2, yRadius: barW/2).fill()
        }
        x += barW + gap
    }
    // cut markers
    NSColor.systemRed.setFill()
    for cx in [512*s - 62*s, 512*s + 46*s] {
        NSBezierPath(roundedRect: NSRect(x: cx, y: 250*s, width: 14*s, height: 524*s), xRadius: 7*s, yRadius: 7*s).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
let dir = out + "/AppIcon.iconset"
try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try! render(size).write(to: URL(fileURLWithPath: "\(dir)/icon_\(size)x\(size).png"))
    try! render(size * 2).write(to: URL(fileURLWithPath: "\(dir)/icon_\(size)x\(size)@2x.png"))
}
