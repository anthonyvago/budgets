import XCTest
import SwiftData
@testable import Budget

@MainActor
final class IncomingTests: XCTestCase {
    private func incoming(_ id: String, _ amount: String, from name: String, iban: String = "",
                          details: String = "", daysAgo: Int = 0) -> FetchedTransaction {
        FetchedTransaction(id: id, date: Date.now.addingTimeInterval(TimeInterval(-daysAgo * 86_400)),
                           amount: d(amount), isDebit: false, counterparty: name, details: details,
                           counterpartyIBAN: iban, accountName: "Current account")
    }

    func testRecordsIncomingMoneyAndRecognisesTransfersAndIncome() throws {
        let context = try makeTestContext()
        context.insert(IncomeSource(name: "Employer BV", amount: d("2500"), sortOrder: 0))
        let transactions = [
            incoming("1", "2500", from: "Employer BV"),
            incoming("2", "100", from: "Me", iban: "NL01OWN0000000001"),
            incoming("3", "50", from: "Storting", details: "Cash deposit"),
            FetchedTransaction(id: "4", date: .now, amount: d("12"), isDebit: true, counterparty: "Shop"),
        ]
        let added = IncomingPayments.record(transactions, ownIBANs: ["NL01OWN0000000001"],
                                            history: transactions, context: context)
        XCTAssertEqual(added, 3)
        let payments = try context.fetch(FetchDescriptor<IncomingPayment>(sortBy: [SortDescriptor(\.externalID)]))
        XCTAssertEqual(payments.map(\.kind), [.income, .transfer, .cash])

        // The next sync doesn't add them again.
        XCTAssertEqual(IncomingPayments.record(transactions, ownIBANs: [], history: [], context: context), 0)
    }

    func testKnowsACashDepositWithoutAsking() {
        for text in ["Bank inzake Geldmaat Omschrijving: Storting 29-12-26 15:58 uur, Geldautomaat 123456", "Cash deposit",
                     "ATM deposit", "Geldstorting", "Bargeldeinzahlung"] {
            XCTAssertTrue(IncomingPayments.isCashDeposit(text), text)
        }
        // Could be something else: asked, or nothing at all.
        for text in ["Storting spaarrekening", "Terugstorting Geldmaat", "Correctie storting Geldmaat", "Geldmaat", "Deposit house",
                     "Batman deposit"] {
            XCTAssertFalse(IncomingPayments.isCashDeposit(text), text)
        }
        XCTAssertTrue(IncomingPayments.looksLikeCashDeposit("Storting spaarrekening"))
        XCTAssertFalse(IncomingPayments.looksLikeCashDeposit("Terugstorting"))
    }

    func testDepositIsBookedByItself() throws {
        let context = try makeTestContext()
        let savedCounted = UserDefaults.standard.object(forKey: CashWallet.countedKey)
        let savedAt = UserDefaults.standard.object(forKey: CashWallet.countedAtKey)
        defer {
            UserDefaults.standard.set(savedCounted, forKey: CashWallet.countedKey)
            UserDefaults.standard.set(savedAt, forKey: CashWallet.countedAtKey)
        }
        let calendar = Calendar.current
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 12)))
        // Counted that morning, deposited in the afternoon. The bank only gives the day.
        CashWallet.restore(counted: d("500"), countedAt: day.addingTimeInterval(9 * 3600))
        func deposit(_ id: String, _ amount: String, _ time: String) -> FetchedTransaction {
            FetchedTransaction(id: id, date: day, amount: d(amount), isDebit: false, counterparty: "Bank inzake Geldmaat",
                               details: "Storting 12-05-26 \(time) uur, Geldautomaat 123456")
        }
        // One that was waiting for you from before, and a new one.
        let waiting = deposit("old", "100", "15:58")
        context.insert(IncomingPayment(externalID: waiting.id, name: waiting.counterparty, amount: waiting.amount, date: day,
                                       accountName: "", details: waiting.details))
        for _ in 1...2 {
            _ = IncomingPayments.record([waiting, deposit("new", "250", "16:10")], ownIBANs: [], history: [], context: context)
        }
        let payments = try context.fetch(FetchDescriptor<IncomingPayment>())
        XCTAssertEqual(payments.map(\.kind), [.cash, .cash])
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<CashWithdrawal>()), 2)
        XCTAssertEqual(CashWallet.currentBalance(context: context), d("150"))

        // Before you counted: what you counted is already without it.
        _ = IncomingPayments.record([deposit("early", "50", "08:15")], ownIBANs: [], history: [], context: context)
        XCTAssertEqual(CashWallet.currentBalance(context: context), d("150"))
    }

    func testMomentAtTheMachine() throws {
        let calendar = Calendar.current
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 5, day: 12)))
        let time = day.addingTimeInterval(15 * 3600 + 58 * 60)
        for text in ["Storting 12-05-26 15:58 uur", "GEA 12.05.26/15.58", "12-05-2026 15:58"] {
            XCTAssertEqual(CashWallet.moment(in: text, booked: day.addingTimeInterval(86_400)), time, text)
        }
        // No time, or not around the day it was booked.
        XCTAssertEqual(CashWallet.moment(in: "Storting", booked: day), day)
        XCTAssertEqual(CashWallet.moment(in: "Contract 12-05-20 15:58", booked: day), day)
        XCTAssertEqual(CashWallet.moment(in: "99-05-26 15:58", booked: day), day)
    }

    func testCashDepositComesOffYourCash() throws {
        let context = try makeTestContext()
        let savedCounted = UserDefaults.standard.object(forKey: CashWallet.countedKey)
        let savedAt = UserDefaults.standard.object(forKey: CashWallet.countedAtKey)
        defer {
            UserDefaults.standard.set(savedCounted, forKey: CashWallet.countedKey)
            UserDefaults.standard.set(savedAt, forKey: CashWallet.countedAtKey)
        }
        CashWallet.restore(counted: d("200"), countedAt: Date.now.addingTimeInterval(-86_400))

        let payment = IncomingPayment(externalID: "dep1", name: "Storting", amount: d("150"), date: .now,
                                      accountName: "Current account", details: "")
        context.insert(payment)
        IncomingPayments.set(payment, to: .cash, context: context)
        XCTAssertEqual(CashWallet.currentBalance(context: context), d("50"))

        // Changed your mind: the cash comes back.
        IncomingPayments.set(payment, to: .transfer, context: context)
        XCTAssertEqual(CashWallet.currentBalance(context: context), d("200"))
        XCTAssertEqual(payment.kind, .transfer)
    }

    func testRefundLowersSpendingAndExtraIncomeAddsToThePeriod() throws {
        let context = try makeTestContext()
        let start = Calendar.current.date(byAdding: .day, value: -10, to: .now)!
        let end = Calendar.current.date(byAdding: .day, value: 20, to: .now)!
        let period = PeriodManager.createPeriod(start: start, end: end, checkedIn: true, context: context)
        let groceries = BudgetCategory(name: "Groceries", icon: "cart", colorName: "green", budget: d("300"), sortOrder: 0)
        context.insert(groceries)
        context.insert(Expense(amount: d("80"), date: .now, note: "Supermarket", category: groceries))

        let refund = IncomingPayment(externalID: "r1", name: "Supermarket", amount: d("20"), date: .now,
                                     accountName: "", details: "")
        context.insert(refund)
        IncomingPayments.set(refund, to: .refund, category: groceries, context: context)
        let expenses = try context.fetch(FetchDescriptor<Expense>())
        XCTAssertEqual(PeriodManager.spent(in: period, category: groceries, expenses: expenses), d("60"))
        XCTAssertEqual(IncomingPayments.refundCategory(of: refund, context: context)?.name, "Groceries")

        let before = period.totalIncome
        let bonus = IncomingPayment(externalID: "b1", name: "Bonus", amount: d("250"), date: .now,
                                    accountName: "", details: "")
        context.insert(bonus)
        IncomingPayments.set(bonus, to: .extra, context: context)
        XCTAssertEqual(period.totalIncome, before + d("250"))

        // Back to "not checked": the income entry goes again.
        IncomingPayments.set(bonus, to: nil, context: context)
        XCTAssertEqual(period.totalIncome, before)
        XCTAssertTrue(bonus.needsCheck)
    }
}
