import CoreImage
import CoreImage.CIFilterBuiltins
import PDFKit
import UIKit
import Vision

/// Everything that's done with the picture of a receipt, on your iPhone itself.
enum ReceiptImage {
    /// Enough to read small print when you zoom in, also on a long receipt.
    static let maxSide: CGFloat = 3200
    private static let context = CIContext()

    // MARK: Making it smaller

    /// Upright, at most `maxSide` pixels, without see-through parts.
    static func resized(_ image: UIImage, maxSide: CGFloat) -> UIImage {
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        let scale = min(1, maxSide / max(pixels.width, pixels.height, 1))
        let target = CGSize(width: max(1, (pixels.width * scale).rounded()), height: max(1, (pixels.height * scale).rounded()))
        return drawn(target) { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
    }

    /// A picture of exactly that many pixels.
    private static func drawn(_ size: CGSize, _ draw: (CGContext) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            UIColor.white.setFill()
            renderer.fill(CGRect(origin: .zero, size: size))
            draw(renderer.cgContext)
        }
    }

    static func thumbnail(of image: UIImage) -> Data? {
        resized(image, maxSide: 480).jpegData(compressionQuality: 0.6)
    }

    // MARK: To a page

    /// Smaller, and read.
    static func draft(from image: UIImage) async -> ReceiptDraft? {
        await Task.detached(priority: .userInitiated) { () -> ReceiptDraft? in
            guard let data = resized(image, maxSide: maxSide).jpegData(compressionQuality: 0.6) else { return nil }
            return ReceiptDraft(image: data)
        }.value.asyncMap(read)
    }

    /// Fills in the small picture and the text.
    static func read(_ draft: ReceiptDraft) async -> ReceiptDraft {
        guard !draft.isRead || draft.thumbnail == nil else { return draft }
        return await Task.detached(priority: .userInitiated) { () -> ReceiptDraft in
            var copy = draft
            guard let image = UIImage(data: draft.image) else {
                copy.isRead = true
                return copy
            }
            if copy.thumbnail == nil { copy.thumbnail = thumbnail(of: image) }
            if !copy.isRead {
                copy.text = ReceiptScanner.lines(in: image).joined(separator: "\n")
                copy.isRead = true
            }
            return copy
        }.value
    }

    // MARK: Changing a page

    enum Edit: Sendable {
        case rotate
        /// Dark letters on white paper.
        case enhance
        case crop(ReceiptCorners)
    }

    /// The changed page, as a new one (see `ReceiptPage.key`).
    static func edit(_ draft: ReceiptDraft, _ edit: Edit) async -> ReceiptDraft? {
        await Task.detached(priority: .userInitiated) { () -> ReceiptDraft? in
            guard let image = UIImage(data: draft.image) else { return nil }
            let result: UIImage?
            switch edit {
            case .rotate: result = rotated(image)
            case .enhance: result = enhanced(image)
            case .crop(let corners): result = straightened(image, corners: corners)
            }
            return result?.jpegData(compressionQuality: 0.7).map { ReceiptDraft(image: $0) }
        }.value.asyncMap(read)
    }

    /// A quarter turn to the right.
    static func rotated(_ image: UIImage) -> UIImage {
        let pixels = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        return drawn(CGSize(width: pixels.height, height: pixels.width)) { canvas in
            canvas.translateBy(x: pixels.height, y: 0)
            canvas.rotate(by: .pi / 2)
            image.draw(in: CGRect(origin: .zero, size: pixels))
        }
    }

    static func enhanced(_ image: UIImage) -> UIImage? {
        guard let input = CIImage(image: image) else { return nil }
        let filter = CIFilter.documentEnhancer()
        filter.inputImage = input
        filter.amount = 1
        return rendered(filter.outputImage, in: input.extent)
    }

    /// Cuts out what's between the corners and makes it a rectangle.
    static func straightened(_ image: UIImage, corners: ReceiptCorners) -> UIImage? {
        guard let input = CIImage(image: image) else { return nil }
        let size = input.extent.size
        // Core Image counts from the bottom.
        func point(_ corner: CGPoint) -> CGPoint { CGPoint(x: corner.x * size.width, y: (1 - corner.y) * size.height) }
        let filter = CIFilter.perspectiveCorrection()
        filter.inputImage = input
        filter.topLeft = point(corners.topLeft)
        filter.topRight = point(corners.topRight)
        filter.bottomLeft = point(corners.bottomLeft)
        filter.bottomRight = point(corners.bottomRight)
        return rendered(filter.outputImage, in: nil)
    }

    private static func rendered(_ output: CIImage?, in extent: CGRect?) -> UIImage? {
        guard let output else { return nil }
        let area = extent ?? output.extent
        guard area.width >= 1, area.height >= 1, !area.isInfinite else { return nil }
        return context.createCGImage(output, from: area).map { UIImage(cgImage: $0) }
    }

    /// Where the paper is in the photo, if it stands out.
    static func paper(in data: Data) async -> ReceiptCorners? {
        await Task.detached(priority: .userInitiated) { () -> ReceiptCorners? in
            guard let picture = UIImage(data: data)?.cgImage else { return nil }
            let request = VNDetectDocumentSegmentationRequest()
            try? VNImageRequestHandler(cgImage: picture).perform([request])
            guard let found = request.results?.first, found.confidence > 0.6 else { return nil }
            func corner(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x, y: 1 - point.y) }
            return ReceiptCorners(topLeft: corner(found.topLeft), topRight: corner(found.topRight),
                                  bottomRight: corner(found.bottomRight), bottomLeft: corner(found.bottomLeft))
        }.value
    }

    // MARK: Files

    /// A photo, or every page of a PDF.
    static func images(in url: URL) -> [UIImage] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        return images(in: data)
    }

    static func images(in data: Data) -> [UIImage] {
        if let image = UIImage(data: data) { return [image] }
        guard let document = PDFDocument(data: data), !document.isLocked else { return [] }
        return (0..<min(document.pageCount, Receipts.maxPages)).compactMap { index -> UIImage? in
            guard let page = document.page(at: index) else { return nil }
            let size = page.bounds(for: .mediaBox).size
            guard size.width > 0, size.height > 0 else { return nil }
            let scale = 2400 / max(size.width, size.height)
            return page.thumbnail(of: CGSize(width: size.width * scale, height: size.height * scale), for: .mediaBox)
        }
    }

    /// All pages in one PDF, to send or print.
    static func pdf(of pages: [Data]) -> Data {
        let images = pages.compactMap { UIImage(data: $0) }
        let renderer = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 595, height: 842))
        return renderer.pdfData { pdf in
            for image in images {
                // As wide as A4, as long as the receipt.
                let height = 595 * image.size.height / max(image.size.width, 1)
                let area = CGRect(x: 0, y: 0, width: 595, height: height)
                pdf.beginPage(withBounds: area, pageInfo: [:])
                image.draw(in: area)
            }
        }
    }
}

/// The four corners of the paper, from 0 to 1, counted from the top left.
struct ReceiptCorners: Equatable, Sendable {
    var topLeft = CGPoint(x: 0, y: 0)
    var topRight = CGPoint(x: 1, y: 0)
    var bottomRight = CGPoint(x: 1, y: 1)
    var bottomLeft = CGPoint(x: 0, y: 1)

    static let whole = ReceiptCorners()

    /// In drawing order.
    static let all: [WritableKeyPath<ReceiptCorners, CGPoint>] = [\.topLeft, \.topRight, \.bottomRight, \.bottomLeft]

    /// Each corner stays on its own side, so the shape never turns inside out.
    mutating func move(_ corner: WritableKeyPath<ReceiptCorners, CGPoint>, to point: CGPoint) {
        let gap: CGFloat = 0.05
        var x = min(max(point.x, 0), 1), y = min(max(point.y, 0), 1)
        if corner == \ReceiptCorners.topLeft {
            x = min(x, topRight.x - gap); y = min(y, bottomLeft.y - gap)
        } else if corner == \ReceiptCorners.topRight {
            x = max(x, topLeft.x + gap); y = min(y, bottomRight.y - gap)
        } else if corner == \ReceiptCorners.bottomRight {
            x = max(x, bottomLeft.x + gap); y = max(y, topRight.y + gap)
        } else {
            x = min(x, bottomRight.x - gap); y = max(y, topLeft.y + gap)
        }
        self[keyPath: corner] = CGPoint(x: x, y: y)
    }
}

private extension Optional {
    func asyncMap<Result>(_ transform: (Wrapped) async -> Result) async -> Result? {
        guard let self else { return nil }
        return await transform(self)
    }
}
