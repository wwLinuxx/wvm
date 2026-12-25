// background.swift OUT.tiff : the picture behind the icons in the DMG, for normal and Retina screens.
import AppKit

let size = NSSize(width: 660, height: 420)
func draw(scale: CGFloat) -> NSBitmapImageRep {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGradient(starting: NSColor(red: 0.90, green: 0.905, blue: 0.92, alpha: 1), ending: NSColor(red: 0.80, green: 0.81, blue: 0.835, alpha: 1))!.draw(in: NSRect(origin: .zero, size: size), angle: -90)
    // the way from WVM to Applications
    let blue = NSColor(red: 0.02, green: 0.196, blue: 0.867, alpha: 1), y: CGFloat = 216, line = NSBezierPath()
    line.move(to: NSPoint(x: 272, y: y)); line.line(to: NSPoint(x: 384, y: y))
    line.move(to: NSPoint(x: 366, y: y + 18)); line.line(to: NSPoint(x: 385, y: y)); line.line(to: NSPoint(x: 366, y: y - 18))
    line.lineWidth = 5; line.lineCapStyle = .round; line.lineJoinStyle = .round
    blue.setStroke(); line.stroke()
    let center = NSMutableParagraphStyle(); center.alignment = .center
    func text(_ string: String, _ font: NSFont, _ color: NSColor, top: CGFloat) {
        (string as NSString).draw(in: NSRect(x: 40, y: size.height - top - 40, width: size.width - 80, height: 40), withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: center])
    }
    text("Drag WVM to Applications", .systemFont(ofSize: 24, weight: .semibold), NSColor(white: 0.13, alpha: 1), top: 44)
    text("Then open it there. Nothing else needs to be installed.", .systemFont(ofSize: 13), NSColor(white: 0.30, alpha: 1), top: 78)
    NSGraphicsContext.restoreGraphicsState()
    return bitmap
}
let tiff = NSBitmapImageRep.representationOfImageReps(in: [draw(scale: 1), draw(scale: 2)], using: .tiff, properties: [.compressionMethod: NSBitmapImageRep.TIFFCompression.lzw])!
try tiff.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
