import Foundation
import SwiftData
import UIKit
import UserNotifications

/// One photo or page of a receipt.
@Model
final class ReceiptPage {
    /// Another picture gets another key, so a backup only has to copy each one once.
    var key: String = ""
    /// JPEG, stored outside the database.
    @Attribute(.externalStorage) var image: Data?
    /// A small one for lists.
    var thumbnail: Data?
    /// What's on it, line by line. Read on your iPhone itself.
    var text: String = ""
    var isRead: Bool = false
    var sortOrder: Int = 0
    var createdAt: Date = Date.now
    var expense: Expense?

    init(key: String, image: Data?, sortOrder: Int) {
        self.key = key
        self.image = image
        self.sortOrder = sortOrder
        self.createdAt = .now
    }
}

/// A page while you're working on it: nothing is stored before you save the payment.
struct ReceiptDraft: Identifiable, Equatable, Sendable {
    var id = UUID().uuidString
    var image: Data
    var thumbnail: Data?
    var text = ""
    var isRead = false
}

@MainActor
enum Receipts {
    /// More doesn't fit a receipt, and keeps the app quick.
    nonisolated static let maxPages = 12
    private static let migratedKey = "receiptsHavePages"

    static func pages(of expense: Expense) -> [ReceiptPage] {
        guard expense.hasReceipt else { return [] }
        return (expense.receiptPages ?? []).sorted { $0.sortOrder < $1.sortOrder }
    }

    static func drafts(of expense: Expense) -> [ReceiptDraft] {
        let drafts = pages(of: expense).compactMap { page in
            page.image.map {
                ReceiptDraft(id: page.key, image: $0, thumbnail: page.thumbnail, text: page.text, isRead: page.isRead)
            }
        }
        if drafts.isEmpty, expense.hasReceipt, let old = expense.receiptData {
            return [ReceiptDraft(image: old)]  // from before receipts had pages
        }
        return drafts
    }

    /// Stores the pages with a payment: only what changed is written.
    static func save(_ drafts: [ReceiptDraft], to expense: Expense, context: ModelContext) {
        var old = Dictionary((expense.receiptPages ?? []).map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        var texts: [String] = []
        for (index, draft) in drafts.enumerated() {
            let page: ReceiptPage
            if let existing = old.removeValue(forKey: draft.id) {
                page = existing
            } else {
                page = ReceiptPage(key: draft.id, image: draft.image, sortOrder: index)
                context.insert(page)
                page.expense = expense
            }
            if page.sortOrder != index { page.sortOrder = index }
            // It can be read in the meantime (see `prepare`).
            if draft.isRead {
                if page.thumbnail != draft.thumbnail { page.thumbnail = draft.thumbnail }
                if page.text != draft.text { page.text = draft.text }
                if !page.isRead { page.isRead = true }
            }
            texts.append(page.text)
        }
        for page in old.values { context.delete(page) }
        expense.receiptData = nil
        expense.hasReceipt = !drafts.isEmpty
        expense.receiptText = texts.filter { !$0.isEmpty }.joined(separator: "\n")
        if drafts.isEmpty { expense.receiptUntil = nil }
    }

    /// Adds pages behind the ones a payment already has.
    static func add(_ drafts: [ReceiptDraft], to expense: Expense, context: ModelContext) {
        save(Array((self.drafts(of: expense) + drafts).prefix(maxPages)), to: expense, context: context)
        context.saveOrReport()
    }

    // MARK: Once, after an update

    /// Photos from before receipts had pages, and pages that weren't read yet (from a backup).
    static func prepare(context: ModelContext, defaults: UserDefaults = .standard) async {
        if !defaults.bool(forKey: migratedKey) {
            migrate(context: context)
            if (try? context.save()) != nil { defaults.set(true, forKey: migratedKey) }
        }
        let unread = (try? context.fetch(FetchDescriptor<ReceiptPage>(predicate: #Predicate { $0.isRead == false }))) ?? []
        for page in unread {
            guard let data = page.image else { continue }
            let draft = await ReceiptImage.read(ReceiptDraft(id: page.key, image: data, thumbnail: page.thumbnail))
            // Changed or removed in the meantime.
            guard page.modelContext != nil, page.key == draft.id, let expense = page.expense else { continue }
            page.thumbnail = draft.thumbnail
            page.text = draft.text
            page.isRead = true
            expense.receiptText = pages(of: expense).map(\.text).filter { !$0.isEmpty }.joined(separator: "\n")
        }
        if !unread.isEmpty { context.saveOrReport() }
    }

    static func migrate(context: ModelContext) {
        let old = (try? context.fetch(FetchDescriptor<Expense>(predicate: #Predicate { $0.hasReceipt == true }))) ?? []
        for expense in old where (expense.receiptPages ?? []).isEmpty {
            save(drafts(of: expense), to: expense, context: context)
        }
    }

    // MARK: Which payment is it for?

    /// The payments a receipt most likely belongs to: the same amount around that day.
    static func matches(total: Decimal?, date: Date?, text: String, in expenses: [Expense]) -> [Expense] {
        guard let total else { return [] }
        let words = Set(MerchantKey.tokens(text).filter { $0.count > 3 })
        func score(_ expense: Expense) -> Double {
            let days = date.map { abs(expense.date.timeIntervalSince($0)) / 86_400 } ?? 0
            let isNamed = MerchantKey.tokens(expense.title).contains { words.contains($0) }
            return days - (isNamed ? 5 : 0)
        }
        return expenses.filter { expense in
            guard expense.money == total, expense.source != "refund", !expense.hasReceipt else { return false }
            // The bank can book it a few days later.
            guard let date else { return true }
            let days = expense.date.timeIntervalSince(date) / 86_400
            return days > -2 && days < 10
        }
        .sorted { score($0) < score($1) }
    }

    // MARK: Return it in time

    /// The first ones that end, as a notification a week before (or a day, when it's that short).
    static func scheduleReminders(context: ModelContext, now: Date = .now) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: (0..<20).map { "receipt-\($0)" })
        let expenses = (try? context.fetch(FetchDescriptor<Expense>(predicate: #Predicate { $0.receiptUntil != nil }))) ?? []
        let coming = expenses.compactMap { expense -> (Expense, Date, Date)? in
            guard let until = expense.receiptUntil, let day = reminderDate(until: until, now: now) else { return nil }
            return (expense, until, day)
        }
        .sorted { $0.2 < $1.2 }
        for (index, (expense, until, day)) in coming.prefix(20).enumerated() {
            let content = UNMutableNotificationContent()
            content.title = L("\(expense.title): until \(until.shortDayTitle)")
            content.body = L("After that you can't return it or use the warranty any more. The receipt is in Budget.")
            content.sound = .default
            let components = Calendar.current.dateComponents([.year, .month, .day, .hour], from: day)
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            center.add(UNNotificationRequest(identifier: "receipt-\(index)", content: content, trigger: trigger))
        }
    }

    /// At 9:00, a week before, or the day before when a week before is already past.
    static func reminderDate(until: Date, now: Date) -> Date? {
        let calendar = Calendar.current
        for days in [7, 1, 0] {
            guard let day = calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: until)),
                  let morning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day) else { continue }
            if morning > now { return morning }
        }
        return nil
    }
}

/// A file another app gave to Budget ("Open in Budget"): a photo or PDF of a receipt.
@MainActor
@Observable
final class ReceiptInbox {
    static let shared = ReceiptInbox()

    struct Item: Identifiable {
        let id = UUID()
        let images: [UIImage]
    }

    var item: Item?

    func open(_ url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let images = ReceiptImage.images(in: url)
        // iOS made a copy for Budget; it isn't needed any more.
        if url.path.contains("/Documents/Inbox/") { try? FileManager.default.removeItem(at: url) }
        if images.isEmpty {
            Toast.shared.show(L("Budget can't read this file"), icon: "exclamationmark.triangle.fill", color: .orange)
        } else {
            item = Item(images: images)
        }
    }
}
