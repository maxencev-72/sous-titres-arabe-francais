import Cocoa
let S: CGFloat = 1024
let img = NSImage(size: NSSize(width: S, height: S))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext
// coordonnées : origine en bas à gauche
let corps = NSRect(x: 100, y: 100, width: 824, height: 824)
let forme = NSBezierPath(roundedRect: corps, xRadius: 185, yRadius: 185)
// ombre portée douce
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: NSColor(white: 0, alpha: 0.35).cgColor)
NSColor.white.setFill(); forme.fill()
ctx.restoreGState()
ctx.saveGState()
forme.addClip()
// fond sombre
NSColor(white: 0.19, alpha: 1).setFill(); corps.fill()
// zone des drapeaux : haut de l'icône
let bas: CGFloat = 352
let haut = corps.maxY
let hDrap = haut - bas
let milieu = corps.midX
let ecart: CGFloat = 8
// --- France (moitié gauche) ---
let bleu = NSColor(red: 0, green: 0.333, blue: 0.643, alpha: 1)
let rouge = NSColor(red: 0.937, green: 0.255, blue: 0.208, alpha: 1)
let lG = milieu - ecart - corps.minX
let t3 = lG / 3
bleu.setFill(); NSRect(x: corps.minX, y: bas, width: t3, height: hDrap).fill()
NSColor.white.setFill(); NSRect(x: corps.minX + t3, y: bas, width: t3, height: hDrap).fill()
rouge.setFill(); NSRect(x: corps.minX + 2 * t3, y: bas, width: t3, height: hDrap).fill()
// --- Syrie (moitié droite) : vert / blanc / noir + trois étoiles rouges ---
let xD = milieu + ecart
let lD = corps.maxX - xD
let h3 = hDrap / 3
let vert = NSColor(red: 0, green: 0.478, blue: 0.239, alpha: 1)
let etoileRouge = NSColor(red: 0.808, green: 0.067, blue: 0.149, alpha: 1)
vert.setFill(); NSRect(x: xD, y: bas + 2 * h3, width: lD, height: h3 + 1).fill()
NSColor.white.setFill(); NSRect(x: xD, y: bas + h3, width: lD, height: h3).fill()
NSColor(white: 0.0, alpha: 1).setFill(); NSRect(x: xD, y: bas, width: lD, height: h3).fill()
func etoile(_ c: NSPoint, _ r: CGFloat) {
    let p = NSBezierPath()
    for i in 0..<10 {
        let a = CGFloat.pi / 2 + CGFloat(i) * .pi / 5
        let rr = i % 2 == 0 ? r : r * 0.382
        let pt = NSPoint(x: c.x + rr * cos(a), y: c.y + rr * sin(a))
        if i == 0 { p.move(to: pt) } else { p.line(to: pt) }
    }
    p.close(); etoileRouge.setFill(); p.fill()
}
let yE = bas + 1.5 * h3 - 4
for k in 0..<3 { etoile(NSPoint(x: xD + lD * (0.25 + 0.25 * CGFloat(k)), y: yE), 40) }
// liseré entre drapeaux et bandeau
NSColor(white: 0.19, alpha: 1).setFill(); NSRect(x: corps.minX, y: bas - 8, width: corps.width, height: 8).fill()
// bandeau de sous-titre en bas
let para = NSMutableParagraphStyle(); para.alignment = .center
let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 150, weight: .heavy), .foregroundColor: NSColor.white,
                                            .paragraphStyle: para, .kern: 6]
let txt = NSAttributedString(string: "FR·SY", attributes: attrs)
let zone = NSRect(x: corps.minX, y: corps.minY, width: corps.width, height: bas - 8 - corps.minY)
let h = txt.boundingRect(with: zone.size, options: [.usesLineFragmentOrigin]).height
txt.draw(with: NSRect(x: zone.minX, y: zone.midY - h / 2 + 6, width: zone.width, height: h), options: [.usesLineFragmentOrigin])
// petit soulignement façon sous-titre
let sous = NSBezierPath(roundedRect: NSRect(x: corps.midX - 150, y: corps.minY + 46, width: 300, height: 14), xRadius: 7, yRadius: 7)
NSColor(red: 1, green: 0.85, blue: 0.3, alpha: 1).setFill(); sous.fill()
ctx.restoreGState()
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
