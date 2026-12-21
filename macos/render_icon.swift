import AppKit

/// Flat dock icon: the Assent teal field and a white check.
/// macOS applies the squircle mask, so this stays a full-bleed square.
let destination = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png"
let size: CGFloat = 1024
let image = NSImage(size: NSSize(width: size, height: size))
image.lockFocus()

NSColor(srgbRed: 13.0 / 255.0, green: 92.0 / 255.0, blue: 86.0 / 255.0, alpha: 1).setFill()
NSBezierPath(rect: NSRect(x: 0, y: 0, width: size, height: size)).fill()

let check = NSBezierPath()
check.lineWidth = 96
check.lineCapStyle = .round
check.lineJoinStyle = .round
check.move(to: NSPoint(x: 250, y: 530))
check.line(to: NSPoint(x: 430, y: 350))
check.line(to: NSPoint(x: 790, y: 710))
NSColor.white.setStroke()
check.stroke()

image.unlockFocus()

guard
    let tiff = image.tiffRepresentation,
    let rep = NSBitmapImageRep(data: tiff),
    let png = rep.representation(using: .png, properties: [:])
else {
    fputs("could not render the Assent icon\n", stderr)
    exit(1)
}

do {
    try png.write(to: URL(fileURLWithPath: destination))
} catch {
    fputs("could not write \(destination): \(error)\n", stderr)
    exit(1)
}
