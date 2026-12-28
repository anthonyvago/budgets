import SwiftData
import XCTest
@testable import Budget

/// Money moved between your own accounts: recognised by both sides, not counted, and easy to undo.
@MainActor
final class OwnTransferTests: XCTestCase {
    private let first = OwnTransfers.Account(uid: "a", iban: "NL01FRST0000000001", bank: "First Bank", label: "First Bank")
    private let second = OwnTransfers.Account(uid: "b", iban: "", bank: "Second Trade Bank", label: "Second Trade Bank")

    private static let day = TestDates.day(2026, 5, 12)
    private var savedMarks: Set<String> = []

    override func setUp() async throws {
        savedMarks = OwnTransfers.confirmed
        OwnTransfers.confirmed = []
    }

    override func tearDown() async throws {
        OwnTransfers.confirmed = savedMarks
    }

    private func item(_ id: String, _ amount: String, out: Bool, account: String, name: String = "Bank transaction",
                      iban: String = "", days: Int = 0, mcc: String = "") -> FetchedTransaction {
        FetchedTransaction(id: id, date: Self.day.addingTimeInterval(TimeInterval(days * 86_400)), amount: d(amount),
                           isDebit: out, counterparty: name, counterpartyIBAN: iban, accountName: account,
                           accountUID: account, mcc: mcc)
    }

    private func match(_ items: [FetchedTransaction], refused: Set<String> = [],
                       confirmed: Set<String> = []) -> [FetchedTransaction] {
        OwnTransfers.matched(items, accounts: [first, second], refused: refused, confirmed: confirmed)
    }

    func testCertainWhenTheAccountNumberOrBankSaysSo() {
        // The nameless bank sends money to the account you connected.
        var result = match([item("1", "50", out: true, account: "b"),
                            item("2", "50", out: false, account: "a", name: "Second Trade Bank", days: 1)])
        XCTAssertEqual(result.map(\.counterpartyIBAN), [OwnTransfers.token, OwnTransfers.token])
        XCTAssertEqual(result[1].partner?.id, "1")
        XCTAssertEqual(result[1].partner?.isCertain, true)

        // Your own account number on one side.
        result = match([item("1", "50", out: true, account: "b", name: "Me", iban: "NL01FRST0000000001"),
                        item("2", "50", out: false, account: "a", name: "Me Too")])
        XCTAssertEqual(result[1].partner?.isCertain, true)
    }

    func testOnlySuggestedWithoutProof() {
        let items = [item("1", "50", out: true, account: "a", name: "Some Person", iban: "NL02OTHR0000000002"),
                     item("2", "50", out: false, account: "b", days: 2)]
        var result = match(items)
        XCTAssertEqual(result[1].partner?.isCertain, false)
        XCTAssertEqual(result[0].counterpartyIBAN, "NL02OTHR0000000002")

        // You said so once: from then on by itself.
        result = match(items, confirmed: ["NL02OTHR0000000002"])
        XCTAssertEqual(result[1].partner?.isCertain, true)
        // And never again when you said it isn't one.
        XCTAssertNil(match(items, refused: ["2"], confirmed: ["NL02OTHR0000000002"])[1].partner)
    }

    func testNotATransfer() {
        // Another amount, too long ago, a card payment, and the same account.
        XCTAssertNil(match([item("1", "50", out: true, account: "a"), item("2", "51", out: false, account: "b")])[1].partner)
        XCTAssertNil(match([item("1", "50", out: true, account: "a"), item("2", "50", out: false, account: "b", days: 6)])[1].partner)
        XCTAssertNil(match([item("1", "50", out: true, account: "a", name: "Shop", mcc: "5411"),
                            item("2", "50", out: false, account: "b")])[1].partner)
        XCTAssertNil(match([item("1", "50", out: true, account: "a"), item("2", "50", out: false, account: "a")])[1].partner)
        // Both sides have a name, and it isn't the same one.
        XCTAssertNil(match([item("1", "50", out: true, account: "a", name: "Shop"),
                            item("2", "50", out: false, account: "b", name: "Friend")])[1].partner)
    }

    func testEachPaymentOnceTheClosestFirst() {
        let result = match([item("1", "50", out: true, account: "a"), item("2", "50", out: true, account: "a", days: 3),
                            item("3", "50", out: false, account: "b", days: 3), item("4", "50", out: false, account: "b", days: 1)])
        XCTAssertEqual(result[2].partner?.id, "2")
        XCTAssertEqual(result[3].partner?.id, "1")
    }

    func testRecordTakesThePaymentOutAndUndoPutsItBack() throws {
        let context = try makeTestContext()
        let id = "transfer-out-\(UUID().uuidString)"
        let expense = Expense(amount: d("50"), date: Self.day, note: "Bank transaction", category: nil)
        expense.externalID = id
        expense.source = "bank"
        expense.needsReview = true
        context.insert(expense)
        let items = match([item(id, "50", out: true, account: "b"),
                           item("in", "50", out: false, account: "a", name: "Second Trade Bank")])
        OwnTransfers.record(items, from: Self.day.addingTimeInterval(-86_400), context: context)

        let payment = try XCTUnwrap(context.fetch(FetchDescriptor<IncomingPayment>()).first)
        XCTAssertTrue(payment.isOwnTransfer)
        XCTAssertEqual(payment.kind, .transfer)
        XCTAssertEqual(payment.routeText, "Second Trade Bank → First Bank")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Expense>()), 0)
        XCTAssertTrue(BankSync.dismissedValues.contains(id))

        IncomingPayments.set(payment, to: nil, context: context)
        XCTAssertFalse(payment.isOwnTransfer)
        XCTAssertTrue(payment.needsCheck)
        let back = try XCTUnwrap(context.fetch(FetchDescriptor<Expense>()).first)
        XCTAssertEqual(back.externalID, id)
        XCTAssertEqual(back.money, d("50"))
        XCTAssertTrue(back.needsReview)
        XCTAssertFalse(BankSync.dismissedValues.contains(id))

        // The next sync leaves it alone.
        OwnTransfers.record(match(items, refused: ["in"]), from: Self.day, context: context)
        XCTAssertTrue(payment.needsCheck)
    }

    func testAPaymentYouCheckedIsAskedFirst() throws {
        let context = try makeTestContext()
        let id = "transfer-out-\(UUID().uuidString)"
        let expense = Expense(amount: d("50"), date: Self.day, note: "Bank transaction", category: nil)
        expense.externalID = id
        expense.source = "bank"
        context.insert(expense)
        OwnTransfers.record(match([item(id, "50", out: true, account: "b"),
                                   item("in", "50", out: false, account: "a", name: "Second Trade Bank")]),
                            from: Self.day, context: context)
        let payment = try XCTUnwrap(context.fetch(FetchDescriptor<IncomingPayment>()).first)
        XCTAssertTrue(payment.needsCheck)
        XCTAssertNotNil(OwnTransfers.expense(payment.outgoingID, context: context))

        OwnTransfers.accept(payment, context: context)
        XCTAssertTrue(payment.isOwnTransfer)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Expense>()), 0)
        XCTAssertTrue(OwnTransfers.confirmed.contains("name|" + MerchantKey.make("Second Trade Bank")))
        BankSync.forget(ids: [id])
    }

    func testBankNames() {
        XCTAssertTrue(OwnTransfers.mentions("SECOND TRADE**1234*", bank: "Second Trade Bank"))
        XCTAssertFalse(OwnTransfers.mentions("Trade fair", bank: "Second Trade Bank"))
        XCTAssertFalse(OwnTransfers.mentions("Some bank", bank: "Bank"))
    }
}
