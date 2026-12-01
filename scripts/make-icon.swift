import AppKit

let path = CommandLine.arguments[1]
let variants = [(16, "icp4"), (32, "icp5"), (64, "icp6"), (128, "ic07"),
                (256, "ic08"), (512, "ic09"), (1024, "ic10")]
var chunks = Data()

func bigEndianLength(_ length: Int) -> Data {
    var length = UInt32(length).bigEndian
    return withUnsafeBytes(of: &length) { Data($0) }
}
func color(_ r: Double, _ g: Double, _ b: Double, _ alpha: Double = 1) -> NSColor {
    NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
}

for (size, type) in variants {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size,
                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    let context = NSGraphicsContext.current!.cgContext
    context.clear(CGRect(x: 0, y: 0, width: size, height: size))
    context.scaleBy(x: Double(size) / 1024, y: Double(size) / 1024)

    let tile = NSBezierPath(roundedRect: NSRect(x: 102, y: 102, width: 820, height: 820), xRadius: 174, yRadius: 174)
    let gradient = NSGradient(starting: color(0.20, 0.22, 0.42), ending: color(0.075, 0.085, 0.15))!
    gradient.draw(in: tile, angle: -60)
    color(0.44, 0.49, 0.72, 0.65).setStroke()
    tile.lineWidth = 8
    tile.stroke()

    let view = NSBezierPath(roundedRect: NSRect(x: 217, y: 309, width: 590, height: 406), xRadius: 50, yRadius: 50)
    color(0.11, 0.13, 0.23).setFill()
    view.fill()
    color(0.68, 0.75, 1).setStroke()
    view.lineWidth = 29
    view.stroke()
    let divide = NSBezierPath()
    divide.move(to: NSPoint(x: 512, y: 317))
    divide.line(to: NSPoint(x: 512, y: 707))
    divide.lineWidth = 24
    divide.stroke()

    let mark = NSBezierPath(roundedRect: NSRect(x: 582, y: 452, width: 147, height: 121), xRadius: 14, yRadius: 14)
    color(1, 0.42, 0.47).setStroke()
    mark.lineWidth = 22
    mark.stroke()
    let pad = NSBezierPath(roundedRect: NSRect(x: 288, y: 473, width: 151, height: 20), xRadius: 10, yRadius: 10)
    color(0.37, 0.49, 0.71).setFill()
    pad.fill()

    NSGraphicsContext.restoreGraphicsState()
    let png = bitmap.representation(using: .png, properties: [:])!
    chunks.append(Data(type.utf8))
    chunks.append(bigEndianLength(png.count + 8))
    chunks.append(png)
}
var icon = Data("icns".utf8)
icon.append(bigEndianLength(chunks.count + 8))
icon.append(chunks)
try icon.write(to: URL(fileURLWithPath: path))
