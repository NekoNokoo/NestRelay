import AppKit

// Run from the repository root. The same SVG is used for all macOS icon sizes.
let directory = URL(fileURLWithPath: ".cache/Relay.iconset")
let source = URL(fileURLWithPath: "docs/brand/NestRelay.svg")
guard let icon = NSImage(data: try Data(contentsOf: source)) else {
  throw CocoaError(.fileReadCorruptFile)
}
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let side = base * scale
    let image = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0)!
    let context = NSGraphicsContext(bitmapImageRep: image)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    icon.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
    NSGraphicsContext.restoreGraphicsState()
    let file = "icon_\(base)x\(base)" + (scale == 2 ? "@2x" : "") + ".png"
    try image.representation(using: .png, properties: [:])!.write(
      to: directory.appendingPathComponent(file))
  }
}
let tool = Process()
tool.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
tool.arguments = ["-c", "icns", directory.path, "-o", "Resources/Relay.icns"]
try tool.run()
tool.waitUntilExit()
exit(tool.terminationStatus)
