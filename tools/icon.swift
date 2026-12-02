import Cocoa
// Genera el icono de Dicta (degradado violeta + micro + ondas)
let out = CommandLine.arguments[1]
func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    let r = NSRect(x: s * 0.1, y: s * 0.1, width: s * 0.8, height: s * 0.8)
    let path = NSBezierPath(roundedRect: r, xRadius: s * 0.18, yRadius: s * 0.18)
    let sh = NSShadow(); sh.shadowBlurRadius = s * 0.03; sh.shadowOffset = NSSize(width: 0, height: -s * 0.012); sh.shadowColor = NSColor.black.withAlphaComponent(0.35)
    NSGraphicsContext.saveGraphicsState(); sh.set()
    NSGradient(colors: [NSColor(red: 0.42, green: 0.36, blue: 1, alpha: 1), NSColor(red: 0.85, green: 0.35, blue: 0.95, alpha: 1)])!.draw(in: path, angle: -45)
    NSGraphicsContext.restoreGraphicsState()
    // ondas
    NSColor.white.withAlphaComponent(0.35).setFill()
    let hs: [CGFloat] = [0.10, 0.18, 0.12]
    for (i, h) in hs.enumerated() {
        for side in [-1.0, 1.0] {
            let x = s * 0.5 + CGFloat(side) * s * (0.17 + CGFloat(i) * 0.065) - s * 0.016
            NSBezierPath(roundedRect: NSRect(x: x, y: s * 0.5 - s * h / 2, width: s * 0.032, height: s * h), xRadius: s * 0.016, yRadius: s * 0.016).fill()
        }
    }
    // micro
    if let sym = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: s * 0.36, weight: .semibold)) {
        let tinted = NSImage(size: sym.size, flipped: false) { rect in
            sym.draw(in: rect); NSColor.white.set(); rect.fill(using: .sourceAtop); return true }
        let w = sym.size.width, h = sym.size.height
        tinted.draw(in: NSRect(x: (s - w) / 2, y: (s - h) / 2, width: w, height: h))
    }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
let fm = FileManager.default
try? fm.createDirectory(atPath: out, withIntermediateDirectories: true)
for (name, px) in [("16x16",16),("16x16@2x",32),("32x32",32),("32x32@2x",64),("128x128",128),("128x128@2x",256),("256x256",256),("256x256@2x",512),("512x512",512),("512x512@2x",1024)] {
    try! render(px).write(to: URL(fileURLWithPath: "\(out)/icon_\(name).png"))
}
