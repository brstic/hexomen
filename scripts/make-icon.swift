// Draws the original Hexomen app icon into Sources/Hexomen/Resources/Assets.xcassets/AppIcon.appiconset.
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Sources/Hexomen/Resources/Assets.xcassets/AppIcon.appiconset")
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px)
    let inset = s * 0.1
    let r = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let shape = NSBezierPath(roundedRect: r, xRadius: r.width * 0.225, yRadius: r.width * 0.225)
    NSGradient(colors: [NSColor(calibratedRed: 0.10, green: 0.13, blue: 0.22, alpha: 1), NSColor(calibratedRed: 0.04, green: 0.05, blue: 0.09, alpha: 1)])!
        .draw(in: shape, angle: -90)
    shape.addClip()
    // Faint hex grid rows
    let rows = 6, cols = 4
    let cellW = r.width / CGFloat(cols + 1), cellH = r.height / CGFloat(rows + 2)
    let small = NSFont.monospacedSystemFont(ofSize: cellH * 0.55, weight: .medium)
    let hex = ["4D", "5A", "90", "00", "FF", "E8", "3C", "7F", "0A", "B5", "C3", "11", "2E", "D0", "68", "9B", "41", "F2", "07", "AC", "5E", "88", "1D", "E0"]
    var k = 0
    for row in 0..<rows {
        for c in 0..<cols {
            let a: [NSAttributedString.Key: Any] = [.font: small, .foregroundColor: NSColor(calibratedRed: 0.35, green: 0.75, blue: 1, alpha: row == 0 && c == 2 ? 0 : 0.22)]
            (hex[k % hex.count] as NSString).draw(at: NSPoint(x: r.minX + cellW * (CGFloat(c) + 0.55), y: r.minY + cellH * (CGFloat(row) + 1.1)), withAttributes: a)
            k += 1
        }
    }
    // Highlighted "cursor" byte + big monogram
    let hl = NSRect(x: r.minX + cellW * 2.45, y: r.minY + cellH * 0.98, width: cellW * 0.95, height: cellH * 0.95)
    NSColor(calibratedRed: 1.0, green: 0.55, blue: 0.15, alpha: 0.95).setFill()
    NSBezierPath(roundedRect: hl, xRadius: hl.height * 0.18, yRadius: hl.height * 0.18).fill()
    ("90" as NSString).draw(at: NSPoint(x: r.minX + cellW * 2.55, y: r.minY + cellH * 1.1), withAttributes: [.font: small, .foregroundColor: NSColor.white])
    let big = NSFont.monospacedSystemFont(ofSize: r.width * 0.36, weight: .bold)
    let t = "0x" as NSString
    let attrs: [NSAttributedString.Key: Any] = [.font: big, .foregroundColor: NSColor.white]
    let sz = t.size(withAttributes: attrs)
    t.draw(at: NSPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2 - r.height * 0.02), withAttributes: attrs)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for (pt, scales) in [(16, [1, 2]), (32, [1, 2]), (128, [1, 2]), (256, [1, 2]), (512, [1, 2])] {
    for sc in scales {
        let name = "icon_\(pt)x\(pt)\(sc == 2 ? "@2x" : "").png"
        try! render(pt * sc).write(to: out.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(pt)x\(pt)", "scale": "\(sc)x", "filename": name])
    }
}
let json = try! JSONSerialization.data(withJSONObject: ["images": images, "info": ["author": "xcode", "version": 1]], options: [.prettyPrinted, .sortedKeys])
try! json.write(to: out.appendingPathComponent("Contents.json"))
print("icon written to \(out.path)")
