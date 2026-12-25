// Draws TeXsurd's icon: x² typeset by pdflatex in Computer Modern, inside blue crop
// corners and sitting on a red baseline, on a cream tile. It shows what the app does: tight
// cropping and exact baselines. At 16 and 32 px the marks get thicker so they stay visible.
// Usage: swift Tools/make-icon.swift App/Assets.xcassets/AppIcon.appiconset
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let work = FileManager.default.temporaryDirectory.appendingPathComponent("eqicon-\(getpid())")
try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: work) }
let tex = #"\documentclass[border=0pt]{standalone}\usepackage{xcolor}\definecolor{c}{HTML}{222222}\begin{document}\color{c}$\displaystyle x^2$\end{document}"#
try tex.write(to: work.appendingPathComponent("eq.tex"), atomically: true, encoding: .utf8)
let process = Process()
process.executableURL = URL(fileURLWithPath: "/Library/TeX/texbin/pdflatex")
process.arguments = ["-interaction", "nonstopmode", "eq.tex"]
process.currentDirectoryURL = work
process.standardOutput = FileHandle.nullDevice
try process.run(); process.waitUntilExit()
let pdf = try Data(contentsOf: work.appendingPathComponent("eq.pdf"))
let page = CGPDFDocument(CGDataProvider(data: pdf as CFData)!)!.page(at: 1)!
let box = page.getBoxRect(.mediaBox)
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func render(_ pixels: Int) -> Data {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    let small = pixels <= 64

    // Tile (the macOS icon grid: 824 points centred in 1024).
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let path = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
    ctx.saveGState()
    if !small { ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0, 0.3)) }
    ctx.addPath(path); ctx.setFillColor(color(0xF2E2C4)); ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(path); ctx.clip()
    let gradient = CGGradient(colorsSpace: space, colors: [color(0xFFF4E0), color(0xF2E2C4)] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    ctx.restoreGState()

    // The equation.
    let height: CGFloat = small ? 380 : 340
    let width = box.width * height / box.height
    let center = CGPoint(x: 512, y: 520)
    ctx.saveGState()
    ctx.translateBy(x: center.x - width / 2, y: center.y - height / 2)
    ctx.scaleBy(x: height / box.height, y: height / box.height)
    ctx.translateBy(x: -box.minX, y: -box.minY)
    ctx.drawPDFPage(page)
    ctx.restoreGState()

    // Crop corners.
    let margin: CGFloat = small ? 40 : 50
    let crop = CGRect(x: center.x - width / 2 - margin, y: center.y - height / 2 - margin,
                      width: width + 2 * margin, height: height + 2 * margin)
    let arm: CGFloat = small ? 90 : 80
    ctx.setStrokeColor(color(0x2B6CB0))
    ctx.setLineWidth(small ? 30 : 18)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    for (corner, dx, dy) in [(CGPoint(x: crop.minX, y: crop.minY), 1.0, 1.0), (CGPoint(x: crop.maxX, y: crop.minY), -1.0, 1.0),
                             (CGPoint(x: crop.minX, y: crop.maxY), 1.0, -1.0), (CGPoint(x: crop.maxX, y: crop.maxY), -1.0, -1.0)] {
        ctx.move(to: CGPoint(x: corner.x, y: corner.y + dy * arm))
        ctx.addLine(to: corner)
        ctx.addLine(to: CGPoint(x: corner.x + dx * arm, y: corner.y))
        ctx.strokePath()
    }

    // The baseline, just under the x.
    ctx.setStrokeColor(color(0xE5533D))
    ctx.setLineWidth(small ? 22 : 12)
    let baselineY = center.y - height / 2 - (small ? 26 : 12)
    ctx.move(to: CGPoint(x: crop.minX - 30, y: baselineY))
    ctx.addLine(to: CGPoint(x: crop.maxX + 30, y: baselineY))
    ctx.strokePath()

    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try render(points * scale).write(to: output.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: output.appendingPathComponent("Contents.json"))
print("Wrote \(images.count) images")
