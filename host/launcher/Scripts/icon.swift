// Kosmos. Copyright (c) 2026 Diego Cibils. MIT; see LICENSE.
//
// Draws the launcher's icon - the machine mark from docs/hostlauncher.html,
// a K on a blue square - at every size an .iconset wants.
//
//   swift icon.swift <folder>.iconset

import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func draw(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    // macOS's icon grid: the shape is 824 of 1024, centred.
    let inset = s * 100 / 1024
    let rect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let path = NSBezierPath(roundedRect: rect, xRadius: rect.width * 0.225, yRadius: rect.width * 0.225)
    NSGradient(colors: [NSColor(red: 0.24, green: 0.36, blue: 0.84, alpha: 1),
                        NSColor(red: 0.11, green: 0.17, blue: 0.42, alpha: 1)])!
        .draw(in: path, angle: -70)
    let font = NSFont.systemFont(ofSize: rect.width * 0.5, weight: .semibold)
    let k = NSAttributedString(string: "K", attributes: [.font: font, .foregroundColor: NSColor.white])
    let size = k.size()
    k.draw(at: NSPoint(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2))
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

for base in [16, 32, 128, 256, 512] {
    try draw(base).write(to: out.appendingPathComponent("icon_\(base)x\(base).png"))
    try draw(base * 2).write(to: out.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
