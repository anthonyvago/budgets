import UIKit
import Vision

/// Reads what's on a photo of a receipt, on your iPhone itself.
enum ReceiptScanner {
    /// Takes a moment: not on the main thread.
    static func lines(in image: UIImage) -> [String] {
        guard let picture = image.cgImage else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["nl-NL", "en-US", "de-DE"]
        let handler = VNImageRequestHandler(cgImage: picture, orientation: CGImagePropertyOrientation(image.imageOrientation))
        try? handler.perform([request])
        let pieces = (request.results ?? []).compactMap { item -> Piece? in
            item.topCandidates(1).first.map { Piece(text: $0.string, box: item.boundingBox) }
        }
        return rows(pieces)
    }

    struct Piece {
        let text: String
        /// From 0 to 1, with the origin at the bottom left.
        let box: CGRect
    }

    /// "TOTAAL" on the left and "12,50" on the right are found separately; this puts them on one line.
    static func rows(_ pieces: [Piece]) -> [String] {
        var rows: [(y: CGFloat, height: CGFloat, pieces: [Piece])] = []
        for piece in pieces.sorted(by: { $0.box.midY > $1.box.midY }) {
            if let last = rows.indices.last, abs(rows[last].y - piece.box.midY) < max(rows[last].height, piece.box.height) * 0.6 {
                rows[last].pieces.append(piece)
            } else {
                rows.append((piece.box.midY, piece.box.height, [piece]))
            }
        }
        return rows.map { row in
            row.pieces.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ")
        }
    }
}

enum ReceiptText {
    private static let totals = ["te betalen", "totaal", "total", "amount due", "summe", "gesamt", "zu zahlen", "bedrag"]
    private static let notTotals = ["subtotaal", "sub totaal", "subtotal", "sub total", "btw", "vat", "mwst", "korting",
                                    "discount", "voordeel", "bespaard", "aantal", "items"]
    private static let cash = ["contant", "cash", "wisselgeld", "terug", "change", "gegeben"]

    /// The amount on the line that says it's the total, or else the highest amount.
    static func total(in lines: [String]) -> Decimal? {
        func contains(_ line: String, _ words: [String]) -> Bool {
            let lower = line.lowercased()
            return words.contains { lower.contains($0) }
        }
        for word in totals {
            let found = lines
                .filter { contains($0, [word]) && !contains($0, notTotals) }
                .compactMap { amounts(in: $0).last }
            if let highest = found.max(), highest > 0 { return highest }
        }
        return lines.filter { !contains($0, notTotals + cash) }.flatMap(amounts).max()
    }

    /// Something you bought, with what it cost. Below 0 for a discount.
    struct Item: Equatable, Identifiable {
        /// The line it's on; with several pages also which page (see `[ReceiptDraft].items`).
        var id: String
        let name: String
        let amount: Decimal
    }

    /// Paid with, and points: not something you bought.
    private static let notItems: Set<String> = ["pin", "maestro", "visa", "mastercard", "vpay", "betaald", "betaling", "kaart",
                                                "bankpas", "card", "paid", "gezahlt", "zegels", "btw", "vat", "mwst"]

    /// The lines with an amount above the total.
    static func items(in lines: [String]) -> [Item] {
        func contains(_ line: String, _ words: [String]) -> Bool {
            let lower = line.lowercased()
            return words.contains { lower.contains($0) }
        }
        let ends = ["subtotaal", "sub totaal", "subtotal", "sub total", "te betalen", "totaal", "total", "amount due",
                    "summe", "gesamt", "zu zahlen"]
        var result: [Item] = []
        for (index, line) in lines.enumerated() {
            if contains(line, ends) {
                if result.isEmpty { continue }
                break
            }
            guard let amount = amounts(in: line).last, amount > 0, !contains(line, cash),
                  notItems.isDisjoint(with: line.lowercased().split { !$0.isLetter }.map(String.init)),
                  date(in: [line]) == nil else { continue }
            let name = itemName(line)
            guard name.filter(\.isLetter).count >= 2 else { continue }
            // "-0,50" or "0,50-".
            let isDiscount = line.range(of: #"[-−–]\s?(€\s?)?\d+[.,]\d{2}|\d[.,]\d{2}\s?[-−–]"#, options: .regularExpression) != nil
            result.append(Item(id: String(index), name: name, amount: isDiscount ? -amount : amount))
        }
        return result
    }

    /// "2 x Milk 1,09 2,18" → "2 x Milk".
    private static func itemName(_ line: String) -> String {
        let name = line.replacingOccurrences(of: #"\s*[-−–]?\s?(€|EUR)?\s?\d+\s?[.,]\s?\d{2}.*$"#, with: "", options: .regularExpression)
        return name.trimmingCharacters(in: CharacterSet(charactersIn: " -−–€.:*"))
    }

    /// The day on the receipt: "12-05-2026", "12/05/26", "12.05.2026" or "2026-05-12".
    static func date(in lines: [String], now: Date = .now) -> Date? {
        let patterns = [(#"(?<!\d)(\d{4})-(\d{2})-(\d{2})(?!\d)"#, true),
                        (#"(?<!\d)(\d{1,2})\s?[-/.]\s?(\d{1,2})\s?[-/.]\s?(\d{4}|\d{2})(?!\d)"#, false)]
        let calendar = Calendar.current
        for line in lines {
            for (pattern, yearFirst) in patterns {
                guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
                for match in regex.matches(in: line, range: NSRange(line.startIndex..., in: line)) {
                    let numbers = (1...3).compactMap { Range(match.range(at: $0), in: line).flatMap { Int(line[$0]) } }
                    guard numbers.count == 3 else { continue }
                    var year = yearFirst ? numbers[0] : numbers[2]
                    if year < 100 { year += 2000 }
                    let day = yearFirst ? numbers[2] : numbers[0]
                    guard (1...12).contains(numbers[1]), (1...31).contains(day),
                          let date = calendar.date(from: DateComponents(year: year, month: numbers[1], day: day)),
                          calendar.component(.day, from: date) == day,
                          // Not the end of a card or an offer.
                          date <= now, date > now.addingTimeInterval(-3 * 366 * 86_400) else { continue }
                    return date
                }
            }
        }
        return nil
    }

    /// The shop: usually the first line that's words.
    static func shop(in lines: [String]) -> String? {
        let others = ["welkom", "welcome", "kassabon", "bon", "receipt", "datum", "date", "klant", "www", "http", "tel",
                      "kopie", "copy", "rechnung", "factuur", "invoice"]
        for line in lines.prefix(5) {
            let text = line.trimmingCharacters(in: CharacterSet(charactersIn: " *-_=.:|"))
            let words = Set(text.lowercased().split { !$0.isLetter }.map(String.init))
            let letters = text.filter(\.isLetter).count
            guard (3...32).contains(text.count), letters * 10 >= text.count * 7, words.isDisjoint(with: others),
                  amounts(in: text).isEmpty else { continue }
            return NiceName.make(text)
        }
        return nil
    }

    /// Amounts with two decimals: "12,50", "1.234,56" and "12.50".
    static func amounts(in line: String) -> [Decimal] {
        guard let pattern = try? NSRegularExpression(pattern: #"(?<![\d.,])(\d{1,3}(?:[. ]\d{3})+|\d+)\s?[.,]\s?(\d{2})(?![\d%]|[.,]\d)"#) else { return [] }
        let range = NSRange(line.startIndex..., in: line)
        return pattern.matches(in: line, range: range).compactMap { match in
            guard let whole = Range(match.range(at: 1), in: line), let cents = Range(match.range(at: 2), in: line) else { return nil }
            return Decimal(string: line[whole].filter(\.isNumber) + "." + line[cents], locale: Locale(identifier: "en_US_POSIX"))
        }
    }
}

private extension CGImagePropertyOrientation {
    init(_ orientation: UIImage.Orientation) {
        switch orientation {
        case .up: self = .up
        case .down: self = .down
        case .left: self = .left
        case .right: self = .right
        case .upMirrored: self = .upMirrored
        case .downMirrored: self = .downMirrored
        case .leftMirrored: self = .leftMirrored
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}
