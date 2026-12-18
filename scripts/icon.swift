import AppKit

let root = URL(fileURLWithPath: CommandLine.arguments[1])
func draw(_ n: Int, _ round: Bool, _ name: String) throws {
  let bmp = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bmp)
  let c = NSGraphicsContext.current!.cgContext
  let dim = CGFloat(n) / 1024
  c.scaleBy(x: dim, y: dim)
  if round {
    c.translateBy(x: 65, y: 65)
    c.scaleBy(x: 0.873, y: 0.873)
  }
  let side = CGRect(x: 0, y: 0, width: 1024, height: 1024)
  if round {
    let clip = NSBezierPath(roundedRect: side, xRadius: 228, yRadius: 228)
    clip.addClip()
  }
  NSGradient(
    starting: NSColor(srgbRed: 0.09, green: 0.23, blue: 0.29, alpha: 1),
    ending: NSColor(srgbRed: 0.02, green: 0.05, blue: 0.11, alpha: 1))!.draw(in: side, angle: -75)
  let aqua = NSColor(srgbRed: 0.43, green: 0.95, blue: 0.84, alpha: 1)
  for inset: CGFloat in [110, 163] {
    let circle = NSBezierPath(ovalIn: side.insetBy(dx: inset, dy: inset))
    circle.lineWidth = 9
    aqua.withAlphaComponent(inset < 120 ? 0.12 : 0.35).setStroke()
    circle.stroke()
  }
  for (i, h) in [104, 214, 372, 223, 462, 304, 172, 248, 108].enumerated() {
    let bar = CGRect(x: 512 + (i - 4) * 63 - 19, y: 512 - h / 2, width: 38, height: h)
    aqua.blended(withFraction: CGFloat(i) * 0.06, of: .white)!.setFill()
    NSBezierPath(roundedRect: bar, xRadius: 19, yRadius: 19).fill()
  }
  NSGraphicsContext.restoreGraphicsState()
  try bmp.representation(using: .png, properties: [:])!.write(to: root.appendingPathComponent(name))
}
for n in [16, 32, 128, 256, 512] {
  try draw(n, true, "Voice.iconset/icon_\(n)x\(n).png")
  try draw(n * 2, true, "Voice.iconset/icon_\(n)x\(n)@2x.png")
}
try draw(120, false, "AppIcon60x60@2x.png")
try draw(180, false, "AppIcon60x60@3x.png")
