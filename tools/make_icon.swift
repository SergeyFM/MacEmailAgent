#!/usr/bin/env swift
// Run from the repository root:
// swift tools/make_icon.swift img && iconutil -c icns img/appicon.iconset -o img/AppIcon.icns
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "img", isDirectory: true)
let set = out.appendingPathComponent("appicon.iconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
let source = URL(fileURLWithPath: "img/sulfur-bloom.png")

// Resize directly from the original C6 art at each pixel density.
for pixels in [16, 32, 64, 128, 256, 512, 1024] {
    var targets = [URL]()
    for points in [16, 32, 128, 256, 512] where points == pixels || points * 2 == pixels {
        let suffix = points == pixels ? "" : "@2x"
        targets.append(set.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
    }
    if pixels >= 256 {
        let name = pixels == 256 ? "favicon" : "logo"
        targets.append(out.appendingPathComponent("\(name)-\(pixels).png"))
    }
    let resize = Process()
    resize.executableURL = URL(fileURLWithPath: "/usr/bin/sips")
    resize.arguments = ["-Z", String(pixels), source.path, "--out", targets[0].path]
    try resize.run()
    resize.waitUntilExit()
    guard resize.terminationStatus == 0 else { exit(1) }
    let png = try Data(contentsOf: targets[0])
    for target in targets.dropFirst() { try png.write(to: target) }
}

// A 20 × 18 pt template. Cut the flap and spore clearances out of solid ink
// so the menu bar background shows through at either display scale.
for scale in [1, 2] {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 20 * scale, pixelsHigh: 18 * scale,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!.cgContext
    context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
    context.clear(CGRect(x: 0, y: 0, width: 20, height: 18))
    context.setFillColor(NSColor.black.cgColor)
    context.addPath(CGPath(roundedRect: CGRect(x: 1, y: 2, width: 17, height: 12),
                           cornerWidth: 2, cornerHeight: 2, transform: nil))
    context.fillPath()
    context.setBlendMode(.clear)
    context.setLineWidth(1.45)
    context.setLineJoin(.round)
    context.move(to: CGPoint(x: 0, y: 14))
    context.addLine(to: CGPoint(x: 9.5, y: 7))
    context.addLine(to: CGPoint(x: 18, y: 13.5))
    context.strokePath()
    let spores = [CGRect(x: 10, y: 12, width: 3, height: 3),
                  CGRect(x: 14, y: 12.5, width: 5, height: 5),
                  CGRect(x: 15, y: 8, width: 3.5, height: 3.5)]
    for dot in spores { context.fillEllipse(in: dot.insetBy(dx: -1.2, dy: -1.2)) }
    context.setBlendMode(.normal)
    for dot in spores { context.fillEllipse(in: dot) }
    let name = scale == 1 ? "StatusTemplate.png" : "StatusTemplate@2x.png"
    try bitmap.representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name))
}
