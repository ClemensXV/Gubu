import AppKit

// Builds the Hippo app icon from the sticker artwork in Resources/hippo-logo.png.
// The dark background around the sticker is removed by a flood fill from the
// image edges (the sticker's yellow border keeps its own black outlines out
// of reach) and the sticker is cropped. It then sits, with a soft shadow, on
// a dark body in the macOS icon shape: macOS 26 puts icons that do not fill
// that shape into a gray frame.
// Run from the repository root:
//
//   swift Scripts/make-icon.swift
//
// The generated 1024 px PNG is then sliced into Resources/Hippo.icns by
// Scripts/make-icon.sh.

let size = 1024
let logoPath = "Resources/hippo-logo.png"

guard let source = NSImage(contentsOfFile: logoPath),
      let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fatalError("Could not read \(logoPath)")
}
let w = cg.width, h = cg.height
var pixels = [UInt8](repeating: 0, count: w * h * 4)
let space = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    fatalError("Could not read pixels")
}
ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

// Background: dark pixels connected to the image edge.
func brightness(_ i: Int) -> Int { max(Int(pixels[i * 4]), Int(pixels[i * 4 + 1]), Int(pixels[i * 4 + 2])) }
let threshold = 70
var isBackground = [Bool](repeating: false, count: w * h)
var stack: [Int] = []
for x in 0..<w { stack.append(x); stack.append((h - 1) * w + x) }
for y in 0..<h { stack.append(y * w); stack.append(y * w + w - 1) }
while let i = stack.popLast() {
    guard !isBackground[i], brightness(i) < threshold else { continue }
    isBackground[i] = true
    let x = i % w, y = i / w
    if x > 0 { stack.append(i - 1) }
    if x < w - 1 { stack.append(i + 1) }
    if y > 0 { stack.append(i - w) }
    if y < h - 1 { stack.append(i + w) }
}

// Clear the background; pixels right at the edge of the sticker fade with
// their darkness so the border stays smooth.
var minX = w, minY = h, maxX = 0, maxY = 0
for y in 0..<h {
    for x in 0..<w {
        let i = y * w + x
        if isBackground[i] {
            var nearSticker = false
            for (dx, dy) in [(-1, 0), (1, 0), (0, -1), (0, 1), (-2, 0), (2, 0), (0, -2), (0, 2)] {
                let nx = x + dx, ny = y + dy
                if nx >= 0, nx < w, ny >= 0, ny < h, !isBackground[ny * w + nx] { nearSticker = true; break }
            }
            let alpha = nearSticker ? max(0, min(1, Double(brightness(i) - 25) / Double(threshold - 25))) : 0
            for c in 0..<4 { pixels[i * 4 + c] = UInt8(Double(pixels[i * 4 + c]) * alpha) }
        } else {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        }
    }
}
guard let cleared = ctx.makeImage(),
      let sticker = cleared.cropping(to: CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)) else {
    fatalError("Could not crop the sticker")
}

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
) else { fatalError("Could not allocate icon bitmap") }
rep.size = NSSize(width: size, height: size)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSGraphicsContext.current?.imageInterpolation = .high

// macOS icon grid: 824 px body, 100 px margin, ~185 px corner radius.
let body = NSRect(x: 100, y: 100, width: 824, height: 824)
let shape = NSBezierPath(roundedRect: body, xRadius: 185, yRadius: 185)
NSGraphicsContext.saveGraphicsState()
let bodyShadow = NSShadow()
bodyShadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
bodyShadow.shadowBlurRadius = 20
bodyShadow.shadowOffset = NSSize(width: 0, height: -8)
bodyShadow.set()
// Anthracite body.
NSColor(srgbRed: 0.17, green: 0.18, blue: 0.19, alpha: 1).setFill()
shape.fill()
NSGraphicsContext.restoreGraphicsState()
shape.addClip()

let box: CGFloat = 790
let scale = box / CGFloat(max(sticker.width, sticker.height))
let drawW = CGFloat(sticker.width) * scale, drawH = CGFloat(sticker.height) * scale
let rect = NSRect(x: (CGFloat(size) - drawW) / 2, y: (CGFloat(size) - drawH) / 2 + 4, width: drawW, height: drawH)
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.4)
shadow.shadowBlurRadius = 24
shadow.shadowOffset = NSSize(width: 0, height: -10)
shadow.set()
NSImage(cgImage: sticker, size: .zero).draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else { fatalError("Could not encode icon") }
let output = URL(fileURLWithPath: "Resources/icon-1024.png")
try png.write(to: output)
print("Wrote \(output.path)")
