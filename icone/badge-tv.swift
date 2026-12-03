import Cocoa
let base = NSImage(contentsOfFile: CommandLine.arguments[1])!
let S: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
base.draw(in: NSRect(x: 0, y: 0, width: S, height: S))
// badge « TV » : écran stylisé en bas à droite
let ctx = NSGraphicsContext.current!.cgContext
ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 18, color: NSColor(white: 0, alpha: 0.5).cgColor)
let ecran = NSRect(x: 712, y: 150, width: 232, height: 168)
NSColor(red: 0.98, green: 0.80, blue: 0.10, alpha: 1).setFill()
NSBezierPath(roundedRect: ecran, xRadius: 34, yRadius: 34).fill()
ctx.setShadow(offset: .zero, blur: 0, color: nil)
NSColor(white: 0.12, alpha: 1).setFill()
NSBezierPath(roundedRect: ecran.insetBy(dx: 16, dy: 16), xRadius: 20, yRadius: 20).fill()
NSColor(red: 0.98, green: 0.80, blue: 0.10, alpha: 1).setFill()
NSRect(x: 806, y: 122, width: 44, height: 30).fill()
NSBezierPath(roundedRect: NSRect(x: 768, y: 110, width: 120, height: 18), xRadius: 9, yRadius: 9).fill()
let p = NSMutableParagraphStyle(); p.alignment = .center
"TV".draw(in: NSRect(x: ecran.minX, y: ecran.minY + 26, width: ecran.width, height: 120),
          withAttributes: [.font: NSFont.systemFont(ofSize: 92, weight: .black), .foregroundColor: NSColor.white, .paragraphStyle: p])
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
