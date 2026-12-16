import AppKit

// Builds the Hippo app icon from the logo artwork in Resources/hippo-logo.png:
// the logo is centered on its hippo, scaled up a little and clipped to the
// macOS icon shape (824 px rounded square on a 1024 px canvas, with shadow).
// Run from the repository root:
//
//   swift Scripts/make-icon.swift
//
// The generated 1024 px PNG is then sliced into Resources/Hippo.icns by
// Scripts/make-icon.sh.

let size = 1024
let logoPath = "Resources/hippo-logo.png"

guard let logo = NSImage(contentsOfFile: logoPath) else {
    fatalError("Could not read \(logoPath)")
}
guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: size,
    pixelsHigh: size,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else {
    fatalError("Could not allocate icon bitmap")
}
rep.size = NSSize(width: size, height: size)

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSGraphicsContext.current?.imageInterpolation = .high

// macOS icon grid: 824 px body, 100 px margin, ~185 px corner radius.
let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)

// Drop shadow under the body.
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
shadow.shadowBlurRadius = 28
shadow.shadowOffset = NSSize(width: 0, height: -12)
shadow.set()
NSColor(calibratedRed: 0.08, green: 0.07, blue: 0.06, alpha: 1).setFill()
shape.fill()
NSGraphicsContext.restoreGraphicsState()

// Logo, clipped to the body. The hippo's center in the 1024 px artwork is
// about (522, 506) in bottom-left coordinates; map it to the canvas center.
NSGraphicsContext.saveGraphicsState()
shape.addClip()
let scale: CGFloat = 1.08
let hippoCenter = NSPoint(x: 522, y: 506)
let drawn = CGFloat(size) * scale
let origin = NSPoint(
    x: CGFloat(size) / 2 - hippoCenter.x * scale,
    y: CGFloat(size) / 2 - hippoCenter.y * scale
)
logo.draw(
    in: NSRect(origin: origin, size: NSSize(width: drawn, height: drawn)),
    from: .zero,
    operation: .sourceOver,
    fraction: 1
)
NSGraphicsContext.restoreGraphicsState()

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else {
    fatalError("Could not encode icon")
}
let output = URL(fileURLWithPath: "Resources/icon-1024.png")
try png.write(to: output)
print("Wrote \(output.path)")
