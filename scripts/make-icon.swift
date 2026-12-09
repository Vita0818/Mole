import AppKit
import Foundation

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
func drawIcon(pixels: Int) throws -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: bitmap)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.cgContext.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    NSColor(srgbRed: 0.14, green: 0.49, blue: 0.51, alpha: 1).setFill()
    NSBezierPath(roundedRect: NSRect(x: 56, y: 56, width: 912, height: 912), xRadius: 206, yRadius: 206).fill()
    // A single open white form: room left between two folded edges.
    let path = NSBezierPath()
    path.move(to: NSPoint(x: 318, y: 255))
    path.curve(to: NSPoint(x: 341, y: 648), controlPoint1: NSPoint(x: 209, y: 370), controlPoint2: NSPoint(x: 245, y: 555))
    path.curve(to: NSPoint(x: 701, y: 770), controlPoint1: NSPoint(x: 456, y: 760), controlPoint2: NSPoint(x: 635, y: 805))
    path.curve(to: NSPoint(x: 683, y: 377), controlPoint1: NSPoint(x: 810, y: 655), controlPoint2: NSPoint(x: 781, y: 472))
    path.curve(to: NSPoint(x: 318, y: 255), controlPoint1: NSPoint(x: 568, y: 265), controlPoint2: NSPoint(x: 386, y: 223))
    path.close()
    NSColor.white.setFill(); path.fill()
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        try drawIcon(pixels: points * scale).write(to: directory.appendingPathComponent("icon_\(points)x\(points)\(suffix).png"))
    }
}
