import SwiftData
import UIKit
import XCTest
@testable import Budget

/// Receipts: reading them, their pages, changing a picture, and finding the payment.
@MainActor
final class ReceiptTests: XCTestCase {
    private let lines = ["FOOD MARKET", "Main Street 12", "12-05-2026 14:27", "Milk 1,09", "2 x Bread 2,49 4,98", "Candle 7,50",
                         "BONUS Bread -0,50", "Subtotaal 13,07", "TOTAAL 13,07", "PIN 13,07", "BTW 9% 0,46"]
    private let now = TestDates.day(2026, 6, 1)

    /// Two colours, so you can see which way it's turned.
    static func picture(_ width: CGFloat, _ height: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: width, height: height / 4))
        }
    }

    /// A receipt with made-up things on it.
    static func receipt(_ lines: [String]) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 900, height: 160 + CGFloat(lines.count) * 70)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor(white: 0.98, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let font = UIFont.monospacedSystemFont(ofSize: 40, weight: .medium)
            for (index, line) in lines.enumerated() {
                let y = 80 + CGFloat(index) * 70
                let words = line.split(separator: " ")
                let hasAmount = words.count > 1 && words.last?.contains(",") == true
                let left = hasAmount ? words.dropLast().joined(separator: " ") : line
                (left as NSString).draw(at: CGPoint(x: 70, y: y), withAttributes: [.font: font])
                if hasAmount, let amount = words.last.map(String.init) {
                    let width = (amount as NSString).size(withAttributes: [.font: font]).width
                    (amount as NSString).draw(at: CGPoint(x: 830 - width, y: y), withAttributes: [.font: font])
                }
            }
        }
    }

    private func draft(_ text: String = "") -> ReceiptDraft {
        ReceiptDraft(image: Self.picture(40, 80).jpegData(compressionQuality: 0.8)!, text: text, isRead: true)
    }

    private func expense(_ amount: String, _ name: String, _ day: Date, in context: ModelContext) -> Expense {
        let expense = Expense(amount: d(amount), date: day, note: name, category: nil)
        context.insert(expense)
        return expense
    }

    // MARK: Reading

    func testReadsTheDay() {
        let calendar = Calendar.current
        func parts(_ line: String) -> DateComponents? {
            ReceiptText.date(in: [line], now: now).map { calendar.dateComponents([.year, .month, .day], from: $0) }
        }
        for line in ["12-05-2026 14:27", "Datum: 12/05/26", "12.05.2026", "2026-05-12T14:27"] {
            XCTAssertEqual(parts(line), DateComponents(year: 2026, month: 5, day: 12), line)
        }
        // In the future, too old, and no date at all.
        XCTAssertNil(parts("12-05-2027"))
        XCTAssertNil(parts("12-05-1999"))
        XCTAssertNil(parts("31-02-2026"))
        XCTAssertNil(parts("Total 12.50"))
    }

    func testReadsTheShop() {
        XCTAssertEqual(ReceiptText.shop(in: lines), "FOOD Market")  // short words can be a name in capitals
        XCTAssertEqual(ReceiptText.shop(in: ["Welkom bij", "* Corner Shop *"]), "Corner Shop")
        XCTAssertNil(ReceiptText.shop(in: ["12-05-2026", "1,50"]))
    }

    func testReadsWhatYouBought() {
        let items = ReceiptText.items(in: lines)
        XCTAssertEqual(items.map(\.name), ["Milk", "2 x Bread", "Candle", "BONUS Bread"])
        XCTAssertEqual(items.map(\.amount), [d("1.09"), d("4.98"), d("7.50"), d("-0.50")])
        XCTAssertEqual(items.reduce(0) { $0 + $1.amount }, ReceiptText.total(in: lines))
    }

    func testEachProductItsOwnCategory() throws {
        let context = try makeTestContext()
        let names = ["Food", "Gifts", "Home"].enumerated().map { index, name in
            BudgetCategory(name: name, icon: "cart", colorName: "green", budget: 0, sortOrder: index)
        }
        names.forEach { context.insert($0) }
        let (food, gifts, home) = (names[0], names[1], names[2])
        let items = [draft(lines.joined(separator: "\n"))].items  // milk, bread, candle, discount
        XCTAssertEqual(Set(items.map(\.id)).count, 4)

        // Nothing chosen: everything in one category.
        var result = try XCTUnwrap(ReceiptSplit.apply([:], items: items, main: food, total: d("13.07"), drafts: []))
        XCTAssertTrue(result.main === food)
        XCTAssertTrue(result.drafts.isEmpty)

        // The candle is a gift, and a part you typed yourself stays.
        let typed = PartDraft(category: home, amountText: d("1").editableAmount)
        result = try XCTUnwrap(ReceiptSplit.apply([items[2].id: gifts], items: items, main: food, total: d("13.07"), drafts: [typed]))
        XCTAssertEqual(result.drafts.map(\.amount), [d("1"), d("7.50")])
        XCTAssertTrue(ReceiptSplit.choices(in: result.drafts)[items[2].id] === gifts)

        // Changed your mind: it goes back.
        result = try XCTUnwrap(ReceiptSplit.apply([:], items: items, main: food, total: d("13.07"), drafts: result.drafts))
        XCTAssertEqual(result.drafts.map(\.amount), [d("1")])

        // Everything somewhere else: the largest becomes the main one, so it still adds up.
        let all = [items[0].id: gifts, items[1].id: gifts, items[2].id: home, items[3].id: gifts]
        result = try XCTUnwrap(ReceiptSplit.apply(all, items: items, main: food, total: d("13.07"), drafts: []))
        XCTAssertTrue(result.main === home)
        XCTAssertEqual(result.drafts.map(\.amount), [d("5.57")])

        // Only a discount, or more than you paid.
        XCTAssertNil(ReceiptSplit.apply([items[3].id: gifts], items: items, main: food, total: d("13.07"), drafts: []))
        XCTAssertNil(ReceiptSplit.apply([items[2].id: gifts], items: items, main: food, total: d("5"), drafts: []))

        // Remembered with the payment.
        let payment = expense("13.07", "Food market", now, in: context)
        payment.setParts([(gifts, d("7.50"))], receiptItems: [items[2].id], context: context)
        XCTAssertEqual(payment.sortedParts.map(\.receiptItems), [items[2].id])
    }

    func testProductsKeepTheirIDWhenPagesMove() {
        let first = draft("Milk 1,09\nBread 2,00"), second = draft("Cheese 6,45")
        XCTAssertEqual(Set([first, second].items.map(\.id)), Set([second, first].items.map(\.id)))
        XCTAssertEqual([first, second].items.map(\.name), ["Milk", "Bread", "Cheese"])
    }

    func testPaymentLinesAreNotThings() {
        XCTAssertEqual(ReceiptText.items(in: ["Spinach pinda 2,00", "PIN 2,00", "Visa card 3,00", "1 x 4,00"]).map(\.name), ["Spinach pinda"])
    }

    func testReadsAPicture() async throws {
        let made = await ReceiptImage.draft(from: Self.receipt(lines))
        let read = try XCTUnwrap(made)
        XCTAssertTrue(read.isRead)
        XCTAssertNotNil(read.thumbnail)
        XCTAssertEqual(ReceiptText.total(in: [read].lines), d("13.07"))
    }

    // MARK: Pictures

    func testPicturesAreMadeSmallerAndTurned() throws {
        let small = ReceiptImage.resized(Self.picture(1000, 8000), maxSide: 3200)
        XCTAssertEqual(small.size, CGSize(width: 400, height: 3200))
        XCTAssertEqual(ReceiptImage.resized(Self.picture(100, 200), maxSide: 3200).size, CGSize(width: 100, height: 200))
        let turned = ReceiptImage.rotated(Self.picture(100, 200))
        XCTAssertEqual(turned.size, CGSize(width: 200, height: 100))
        // The top is on the right now.
        XCTAssertGreaterThan(redness(of: turned, at: CGPoint(x: 190, y: 50)), 0.5)
        XCTAssertLessThan(redness(of: turned, at: CGPoint(x: 10, y: 50)), 0.2)
    }

    func testCropKeepsWhatIsBetweenTheCorners() throws {
        let corners = ReceiptCorners(topLeft: CGPoint(x: 0, y: 0), topRight: CGPoint(x: 1, y: 0),
                                     bottomRight: CGPoint(x: 1, y: 0.25), bottomLeft: CGPoint(x: 0, y: 0.25))
        let cut = try XCTUnwrap(ReceiptImage.straightened(Self.picture(400, 800), corners: corners))
        XCTAssertEqual(cut.size.width, 400, accuracy: 3)
        XCTAssertEqual(cut.size.height, 200, accuracy: 3)
        XCTAssertGreaterThan(redness(of: cut, at: CGPoint(x: 200, y: 100)), 0.5)
    }

    func testCornersDoNotCross() {
        var corners = ReceiptCorners.whole
        corners.move(\.topLeft, to: CGPoint(x: 2, y: 2))
        XCTAssertLessThan(corners.topLeft.x, corners.topRight.x)
        XCTAssertLessThan(corners.topLeft.y, corners.bottomLeft.y)
        corners.move(\.topLeft, to: CGPoint(x: -1, y: -1))
        XCTAssertEqual(corners, .whole)
    }

    func testPDFThereAndBack() {
        let pages = [Self.picture(200, 400), Self.picture(300, 300)].map { $0.jpegData(compressionQuality: 0.8)! }
        let images = ReceiptImage.images(in: ReceiptImage.pdf(of: pages))
        XCTAssertEqual(images.count, 2)
        XCTAssertEqual(images[0].size.height / images[0].size.width, 2, accuracy: 0.05)
        XCTAssertTrue(ReceiptImage.images(in: Data("no picture".utf8)).isEmpty)
    }

    func testZoomFits() {
        XCTAssertEqual(ZoomView.fit(CGSize(width: 1000, height: 4000), in: CGSize(width: 400, height: 800)), 0.2, accuracy: 0.001)
        let view = ZoomView()
        view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        view.show(Self.picture(1000, 4000).jpegData(compressionQuality: 0.5)!)
        view.layoutIfNeeded()
        XCTAssertEqual(view.zoomScale, 0.2, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(view.maximumZoomScale, 1.6)
        XCTAssertEqual(view.contentInset.left, 100, accuracy: 1)
    }

    private func redness(of image: UIImage, at point: CGPoint) -> CGFloat {
        var pixel = [UInt8](repeating: 0, count: 4)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue), let picture = image.cgImage else { return -1 }
        context.draw(picture, in: CGRect(x: -point.x, y: point.y - image.size.height + 1,
                                         width: image.size.width, height: image.size.height))
        return (CGFloat(pixel[0]) - CGFloat(pixel[1])) / 255
    }

    // MARK: Stored

    func testPagesAreStoredChangedAndRemoved() throws {
        let context = try makeTestContext()
        let payment = expense("13.07", "Food market", now, in: context)
        let first = draft("Milk 1,09"), second = draft("TOTAAL 13,07")
        Receipts.save([first, second], to: payment, context: context)
        try context.save()
        XCTAssertTrue(payment.hasReceipt)
        XCTAssertEqual(Receipts.drafts(of: payment).map(\.id), [first.id, second.id])
        XCTAssertTrue(payment.matches("milk"))
        XCTAssertFalse(payment.matches("cheese"))

        payment.receiptUntil = now
        Receipts.save([second], to: payment, context: context)
        try context.save()
        XCTAssertEqual(Receipts.pages(of: payment).map(\.key), [second.id])
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ReceiptPage>()), 1)
        XCTAssertNotNil(payment.receiptUntil)

        Receipts.save([], to: payment, context: context)
        try context.save()
        XCTAssertFalse(payment.hasReceipt)
        XCTAssertNil(payment.receiptUntil)
        XCTAssertFalse(payment.matches("milk"))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ReceiptPage>()), 0)
    }

    func testAnOldPhotoBecomesAPage() async throws {
        let context = try makeTestContext()
        let payment = expense("13.07", "Food market", now, in: context)
        payment.receiptData = Self.receipt(lines).jpegData(compressionQuality: 0.8)
        payment.hasReceipt = true
        try context.save()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "receipts-\(UUID().uuidString)"))
        await Receipts.prepare(context: context, defaults: defaults)
        XCTAssertNil(payment.receiptData)
        XCTAssertEqual(Receipts.pages(of: payment).count, 1)
        XCTAssertTrue(Receipts.pages(of: payment)[0].isRead)
        XCTAssertEqual(ReceiptText.total(in: Receipts.drafts(of: payment).lines), d("13.07"))
        // Once.
        await Receipts.prepare(context: context, defaults: defaults)
        XCTAssertEqual(Receipts.pages(of: payment).count, 1)
    }

    func testUndoOfADeletedPaymentBringsItsReceiptBack() throws {
        let context = try makeTestContext()
        let payment = expense("13.07", "Food market", now, in: context)
        Receipts.save([draft("Milk")], to: payment, context: context)
        payment.receiptUntil = now
        try context.save()
        let copy = DeletedPayment(payment, context: context)
        context.delete(payment)
        try context.save()
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ReceiptPage>()), 0)
        let back = copy.restore(context: context)
        XCTAssertEqual(Receipts.drafts(of: back).map(\.text), ["Milk"])
        XCTAssertEqual(back.receiptUntil, now)
    }

    func testBackupHasTheReceipts() throws {
        let context = try makeTestContext()
        let payment = expense("13.07", "Food market", now, in: context)
        let page = draft("Milk 1,09")
        Receipts.save([page], to: payment, context: context)
        payment.receiptUntil = now
        try context.save()

        // The automatic backup keeps photos apart.
        XCTAssertNil(BackupManager.makeBackup(context: context, stableIDs: true).expenses[0].receipts?[0].image)
        let data = try BackupParts.encoder.encode(BackupManager.makeBackup(context: context, withPhotos: true))
        let other = try makeTestContext()
        BackupManager.restore(try BackupManager.decode(data), context: other)
        let back = try XCTUnwrap(other.fetch(FetchDescriptor<Expense>()).first)
        XCTAssertEqual(Receipts.drafts(of: back).map(\.id), [page.id])
        XCTAssertEqual(Receipts.drafts(of: back).map(\.image), [page.image])
        XCTAssertEqual(back.receiptText, "Milk 1,09")
        XCTAssertNotNil(back.receiptUntil)
    }

    // MARK: Which payment

    func testFindsThePayment() throws {
        let context = try makeTestContext()
        let day = TestDates.day(2026, 5, 12)
        let later = expense("13.07", "Something else", day.addingTimeInterval(86_400), in: context)
        let right = expense("13.07", "FOOD MARKET 123", day.addingTimeInterval(3 * 86_400), in: context)
        let old = expense("13.07", "Food market", day.addingTimeInterval(-20 * 86_400), in: context)
        let other = expense("13.08", "Food market", day, in: context)
        let found = Receipts.matches(total: d("13.07"), date: day, text: "Food market", in: [later, old, other, right])
        XCTAssertEqual(found.map(\.persistentModelID), [right, later].map(\.persistentModelID))
        XCTAssertTrue(Receipts.matches(total: nil, date: day, text: "", in: [right]).isEmpty)
        // One that already has its receipt isn't offered.
        Receipts.save([draft()], to: right, context: context)
        XCTAssertEqual(Receipts.matches(total: d("13.07"), date: day, text: "", in: [right, later]).count, 1)
    }

    func testReminderAWeekBefore() {
        let calendar = Calendar.current
        let today = calendar.date(from: DateComponents(year: 2026, month: 5, day: 1, hour: 12))!
        func days(_ until: Int) -> Int? {
            let day = calendar.date(byAdding: .day, value: until, to: today)!
            return Receipts.reminderDate(until: day, now: today).map { calendar.component(.day, from: $0) }
        }
        XCTAssertEqual(days(20), 14)
        XCTAssertEqual(days(5), 5)
        XCTAssertNil(days(0))
    }
}
