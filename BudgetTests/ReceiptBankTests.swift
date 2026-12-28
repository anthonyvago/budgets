import SwiftData
import XCTest
@testable import Budget

/// A receipt of a card payment and the payment your bank sends are one payment.
/// Account numbers and cards are made up.
@MainActor
final class ReceiptBankTests: XCTestCase {
    private var context: ModelContext!
    private let day = TestDates.day(2026, 5, 12)
    private let dismissedKey = "bankDismissedTransactionIDs"
    private var savedDismissed: [String]?
    private let receipt = ["FOOD MARKET", "12-05-2026 14:27", "Milk 1,09", "TOTAAL 13,07", "PIN 13,07"]

    override func setUp() async throws {
        context = try makeTestContext()
        savedDismissed = UserDefaults.standard.stringArray(forKey: dismissedKey)
        UserDefaults.standard.removeObject(forKey: dismissedKey)
        let bank = BankConnection(sessionID: "s", bankName: "Bank", bankCountry: "NL", validUntil: .now.addingTimeInterval(9_000_000))
        context.insert(bank)
        for (name, iban) in [("First", "NL00 TEST 0000 0043 00"), ("Second", "NL00TEST0000007788")] {
            let account = BankAccountLink(uid: name, iban: iban, name: name, currency: "EUR")
            context.insert(account)
            account.connection = bank
        }
    }

    override func tearDown() async throws {
        UserDefaults.standard.set(savedDismissed, forKey: dismissedKey)
    }

    private func typed(_ amount: String, _ name: String, _ date: Date, receipt lines: [String] = []) -> Expense {
        let expense = Expense(amount: d(amount), date: date, note: name, category: nil)
        expense.paymentMethod = "bank"
        expense.hasReceipt = !lines.isEmpty
        expense.receiptText = lines.joined(separator: "\n")
        context.insert(expense)
        return expense
    }

    private func tx(_ id: String, _ amount: String, _ date: Date, _ name: String = "Food Market 12", account: String = "First") -> FetchedTransaction {
        FetchedTransaction(id: id, date: date, amount: d(amount), isDebit: true, counterparty: name, accountName: account)
    }

    private func after(_ days: Double) -> Date { day.addingTimeInterval(days * 86_400) }

    // MARK: Reading

    func testReadsHowYouPaid() {
        XCTAssertEqual(ReceiptPayment(lines: receipt).method, .card)
        XCTAssertEqual(ReceiptPayment(lines: ["TOTAAL 13,07", "Contant 20,00", "Wisselgeld 6,93"]).method, .cash)
        XCTAssertEqual(ReceiptPayment(lines: ["V PAY 13,07", "Contant 0,00"]).method, .card)
        XCTAssertNil(ReceiptPayment(lines: ["TOTAAL 13,07", "Spinach 2,00"]).method)
    }

    func testReadsTheAccountNumber() {
        let known = ReceiptBank.known(context: context)
        for line in ["IBAN NL00 TEST 0000 0043 00", "NL00TEST0000004300", "Rekening: NL**TEST******4300", "NLXXTESTXXXXXX4300",
                     "NL** **** **** 4300"] {
            XCTAssertEqual(known.account(of: ReceiptPayment(lines: [line])), ReceiptBank.Account(name: "First", isCertain: true), line)
        }
        // The shop's own number, another account, and a VAT number.
        for line in ["IBAN NL00 SHOP 0000 0099 99", "NL**TEST******1111", "BTW NL001234567B01"] {
            XCTAssertNil(known.account(of: ReceiptPayment(lines: [line])), line)
        }
    }

    func testReadsTheCardButNotASavingsCard() {
        XCTAssertEqual(ReceiptPayment(lines: ["Kaart: ************1234"]).cards, ["1234"])
        XCTAssertEqual(ReceiptPayment(lines: ["673400XXXXXXXXX1234"]).cards, ["1234"])
        XCTAssertEqual(ReceiptPayment(lines: ["BONUSKAART XX1234", "Klantenkaart ****1234", "TOTAAL 12,34"]).cards, [])
    }

    func testLearnsWhichAccountACardIsOf() {
        let earlier = typed("5", "Bakery", day, receipt: ["PIN 5,00", "****1234"])
        earlier.source = "bank"
        earlier.accountName = "Second"
        let payment = ReceiptPayment(lines: ["PIN 9,00", "****1234"])
        XCTAssertEqual(ReceiptBank.known(context: context).account(of: payment), ReceiptBank.Account(name: "Second", isCertain: false))
        // The same digits with another account: then it says nothing.
        let other = typed("6", "Bakery", day, receipt: ["PIN 6,00", "****1234"])
        other.source = "bank"
        other.accountName = "First"
        XCTAssertNil(ReceiptBank.known(context: context).account(of: payment))
    }

    // MARK: The bank sent it first

    func testFindsThePaymentThatIsThereAlready() {
        let known = ReceiptBank.known(context: context)
        let bank = typed("13.07", "Food Market 12", after(1))
        bank.source = "bank"
        bank.accountName = "First"
        let cash = typed("13.07", "Kiosk", day)
        cash.paymentMethod = "cash"
        func match(_ lines: [String], _ expenses: [Expense]) -> Expense? {
            Receipts.match(total: d("13.07"), lines: lines, in: expenses, known: known, now: after(5))
        }
        XCTAssertTrue(match(receipt, [cash, bank]) === bank)
        // Paid cash, or from another account: not that one.
        XCTAssertNil(match(["FOOD MARKET", "12-05-2026", "Contant 13,07"], [bank]))
        XCTAssertNil(match(receipt + ["NL**TEST******7788"], [bank]))
        // Two of another shop: you choose.
        let one = typed("13.07", "Shop one", day), two = typed("13.07", "Shop two", day)
        XCTAssertNil(match(receipt, [one, two]))
        XCTAssertTrue(match(receipt, [one, two, bank]) === bank)
    }

    // MARK: The receipt was first

    func testTheBanksPaymentTakesItsPlace() {
        let expense = typed("13.07", "Food Market", day, receipt: receipt + ["NL**TEST******7788"])
        // The same amount from another account is another payment.
        XCTAssertEqual(BankSync.addForReview([tx("a", "13.07", after(1))], ownIBANs: [], context: context), 1)
        XCTAssertEqual(expense.externalID, "")
        // Booked late, from the right one.
        XCTAssertEqual(BankSync.addForReview([tx("b", "13.07", after(8), account: "Second")], ownIBANs: [], context: context), 0)
        XCTAssertEqual(expense.externalID, "b")
        XCTAssertEqual(expense.source, "bank")
        XCTAssertTrue(expense.hasReceipt)
        XCTAssertEqual((try? context.fetchCount(FetchDescriptor<Expense>())), 2)
    }

    func testTheRightOneOfTwoWithTheSameAmount() {
        let bakery = typed("13.07", "Bakery", after(1), receipt: ["BAKERY", "PIN 13,07"])
        let market = typed("13.07", "Food Market", day, receipt: receipt)
        XCTAssertEqual(BankSync.addForReview([tx("m", "13.07", after(1))], ownIBANs: [], context: context), 0)
        XCTAssertEqual(market.externalID, "m")
        XCTAssertEqual(bakery.externalID, "")
        // Without a receipt nothing changed: not after more than five days.
        let plain = typed("40", "Food Market", day)
        XCTAssertEqual(BankSync.addForReview([tx("p", "40", after(8))], ownIBANs: [], context: context), 1)
        XCTAssertEqual(plain.externalID, "")
    }

    func testAnOlderReceiptLooksFurtherBack() {
        let old = after(-30)
        XCTAssertNil(ReceiptBank.since(context: context, now: day))
        let expense = typed("13.07", "Food Market", old, receipt: receipt)
        expense.createdAt = day
        XCTAssertEqual(ReceiptBank.since(context: context, now: day), old.addingTimeInterval(-86_400))
        // Only that one is added, not the rest of that time.
        ReceiptBank.claim([tx("x", "99", old), tx("y", "13.07", old)], ownIBANs: [], context: context)
        XCTAssertEqual(expense.externalID, "y")
        XCTAssertEqual(try? context.fetchCount(FetchDescriptor<Expense>()), 1)
        XCTAssertNil(ReceiptBank.since(context: context, now: day))
    }

    // MARK: The check

    func testWhatTheCheckSays() {
        let known = ReceiptBank.known(context: context)
        func check(_ extra: [String] = [], lines: [String]? = nil, cash: Bool = false, bank: String? = nil, created: Date? = nil,
                   sent: [BankReport.Line] = [], now: Date? = nil) -> ReceiptBank.Check? {
            let subject = ReceiptBank.Subject(lines: (lines ?? receipt) + extra, amount: d("13.07"), date: day, isCash: cash,
                                              isFromBank: bank != nil, accountName: bank ?? "", createdAt: created)
            let today = now ?? after(1)
            return ReceiptBank.check(subject, known: known, sent: sent, lastSync: today, now: today)
        }
        XCTAssertEqual(check(bank: "First"), .found("First"))
        XCTAssertEqual(check(["NL**TEST******7788"], bank: "First"), .otherAccount("Second", "First"))
        XCTAssertEqual(check(cash: true), .saysCard)
        XCTAssertEqual(check(lines: ["Contant 13,07"]), .saysCash)
        XCTAssertNil(check(lines: ["Contant 13,07"], cash: true))
        XCTAssertEqual(check(), .waiting(""))
        XCTAssertEqual(check(["NL**TEST******4300"]), .waiting("First"))
        XCTAssertEqual(check(["NL**OTHR******1111"]), .notLinked("1111"))
        // A week without it, and synced since you added it.
        XCTAssertEqual(check(created: day, now: after(9)), .missing(9))
        XCTAssertEqual(check(created: after(9), now: after(9)), .waiting(""))
        let line = BankReport.Line(id: "f", name: "Food", amount: d("13.07"), isDebit: true, date: after(1), account: "First",
                                   isPending: false, outcome: .fixedCost)
        XCTAssertEqual(check(sent: [line]), .counted(BankReport.Outcome.fixedCost.text))
        // Without a connected bank there's nothing to check.
        let subject = ReceiptBank.Subject(lines: receipt, amount: d("13.07"), date: day, isCash: false, isFromBank: false)
        XCTAssertNil(ReceiptBank.check(subject, known: ReceiptBank.Known(), sent: [], lastSync: nil, now: day))
    }
}
