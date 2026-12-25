import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Page geometry, ink bounds, cropping and rasterising, done with Core Graphics.
public enum PDFTools {
    public static func firstPage(of data: Data) -> CGPDFPage? {
        guard let provider = CGDataProvider(data: data as CFData), let document = CGPDFDocument(provider) else { return nil }
        return document.page(at: 1)
    }

    public static func mediaBox(of data: Data) -> CGRect? {
        firstPage(of: data)?.getBoxRect(.mediaBox)
    }

    /// The tight bounds of everything drawn on the first page, in page coordinates. The page is
    /// rendered to an alpha-only bitmap twice: coarsely to find the region, then finely inside it.
    /// Colour does not matter (white ink is found too). This replaces LaTeXiT's Ghostscript
    /// `bbox` device and `pdfcrop.pl` calls on the main typesetting path.
    public static func inkBounds(of page: CGPDFPage, finePixelsPerPoint: CGFloat = 16) -> CGRect? {
        let box = page.getBoxRect(.mediaBox)
        guard box.width > 0, box.height > 0 else { return nil }
        let coarseScale = min(2, 4000 / max(box.width, box.height))
        guard let coarse = inkBounds(of: page, region: box, scale: coarseScale) else { return nil }
        let pad = 2 / coarseScale
        let region = coarse.insetBy(dx: -pad, dy: -pad).intersection(box)
        let fineScale = min(finePixelsPerPoint, 8000 / max(region.width, region.height))
        return inkBounds(of: page, region: region, scale: fineScale) ?? coarse
    }

    static func inkBounds(of page: CGPDFPage, region: CGRect, scale: CGFloat) -> CGRect? {
        let width = Int((region.width * scale).rounded(.up)), height = Int((region.height * scale).rounded(.up))
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
        else { return nil }
        context.setShouldAntialias(true)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -region.minX, y: -region.minY)
        context.drawPDFPage(page)
        guard let data = context.data else { return nil }
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height)
        var minX = width, minY = height, maxX = -1, maxY = -1
        for row in 0..<height {
            let base = row * width
            var rowHasInk = false
            for column in 0..<width where pixels[base + column] != 0 {
                rowHasInk = true
                if column < minX { minX = column }
                if column > maxX { maxX = column }
            }
            if rowHasInk {
                if row < minY { minY = row }
                if row > maxY { maxY = row }
            }
        }
        guard maxX >= 0 else { return nil }
        // Bitmap rows run top to bottom.
        let x0 = region.minX + CGFloat(minX) / scale
        let x1 = region.minX + CGFloat(maxX + 1) / scale
        let y1 = region.maxY - CGFloat(minY) / scale
        let y0 = region.maxY - CGFloat(maxY + 1) / scale
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// Draws `rect` of the first page, scaled, onto a new single-page PDF.
    public static func crop(_ page: CGPDFPage, to rect: CGRect, scale: CGFloat, background: RGBAColor? = nil,
                            creator: String? = nil, drawExtra: ((CGContext, CGRect) -> Void)? = nil) -> Data? {
        var media = CGRect(x: 0, y: 0, width: max(rect.width * scale, 1), height: max(rect.height * scale, 1))
        let data = NSMutableData()
        var info: [CFString: Any] = [:]
        if let creator { info[kCGPDFContextCreator] = creator }
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &media, info as CFDictionary) else { return nil }
        context.beginPDFPage([kCGPDFContextMediaBox: NSData(bytes: &media, length: MemoryLayout<CGRect>.size)] as CFDictionary)
        if let background {
            context.setFillColor(CGColor(srgbRed: background.red, green: background.green, blue: background.blue, alpha: background.alpha))
            context.fill(media)
        }
        drawExtra?(context, media)
        context.saveGState()
        context.clip(to: media)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -rect.minX, y: -rect.minY)
        context.drawPDFPage(page)
        context.restoreGState()
        context.endPDFPage()
        context.closePDF()
        return data as Data
    }

    /// Rasterises the first page. `scale` is pixels per point.
    public static func image(from pdf: Data, scale: CGFloat, background: RGBAColor?) -> CGImage? {
        guard let page = firstPage(of: pdf) else { return nil }
        let box = page.getBoxRect(.mediaBox)
        let width = max(Int((box.width * scale).rounded()), 1), height = max(Int((box.height * scale).rounded()), 1)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        if let background {
            context.setFillColor(CGColor(srgbRed: background.red, green: background.green, blue: background.blue, alpha: background.alpha))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        context.interpolationQuality = .high
        context.scaleBy(x: CGFloat(width) / box.width, y: CGFloat(height) / box.height)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.drawPDFPage(page)
        return context.makeImage()
    }

    /// Encodes an image as PNG, TIFF or JPEG with a DPI so it keeps its physical size.
    public static func encode(_ image: CGImage, type: UTType, dpi: Double, quality: Double? = nil,
                              properties extra: [CFString: Any] = [:]) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        var properties: [CFString: Any] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
        if let quality { properties[kCGImageDestinationLossyCompressionQuality] = quality }
        if type == .tiff { properties[kCGImagePropertyTIFFDictionary] = [kCGImagePropertyTIFFCompression: 5] } // LZW
        for (key, value) in extra { properties[key] = value }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }

    /// Re-draws a PDF through Core Graphics (drops annotations and metadata, like LaTeXiT's `stripPdfData`).
    public static func stripped(_ pdf: Data) -> Data {
        guard let page = firstPage(of: pdf) else { return pdf }
        let box = page.getBoxRect(.mediaBox)
        return crop(page, to: box, scale: 1) ?? pdf
    }

    /// Scales a PDF and optionally paints its background (for exports at a scale other than 100%).
    public static func rescaled(_ pdf: Data, scale: CGFloat, background: RGBAColor?) -> Data {
        guard let page = firstPage(of: pdf) else { return pdf }
        let box = page.getBoxRect(.cropBox)
        return crop(page, to: box, scale: scale, background: background) ?? pdf
    }
}
