import Foundation
import SwiftData
import SwiftUI

/// How you paid, as printed on the receipt: by card or cash, and from which account.
struct ReceiptPayment: Equatable {
    enum Method { case card, cash }

    /// "NL**ABNA******4300": what's left of a hidden account number.
    struct Masked: Equatable {
        let country: String
        let bank: String
        let ending: String

        func fits(_ iban: String) -> Bool {
            iban.hasPrefix(country) && iban.hasSuffix(ending) && (bank.isEmpty || iban.dropFirst(4).hasPrefix(bank))
        }
    }

    private(set) var method: Method?
    /// Account numbers in full. It can also be the shop's own.
    private(set) var ibans: [String] = []
    private(set) var masked: [Masked] = []
    /// The last four digits of the card.
    private(set) var cards: [String] = []

    private static let cardWords: Set<String> = ["pin", "maestro", "vpay", "visa", "mastercard", "debit", "credit", "creditcard",
                                                 "betaalpas", "bankpas", "girocard", "contactless", "contactloos", "bancontact"]
    private static let cardPhrases = ["v pay", "apple pay", "google pay"]
    private static let cashWords: Set<String> = ["contant", "contante", "cash", "wisselgeld", "bargeld", "rückgeld", "gegeben"]
    /// A card to save points with also has a number.
    private static let notBankCards = ["bonus", "klantenkaart", "klantkaart", "spaar", "airmiles", "air miles", "loyal", "member",
                                       "punten", "zegels"]
    private static let countries: Set<String> = ["NL", "BE", "DE", "FR", "ES", "IT", "AT", "LU", "IE", "PT", "LT", "GB", "PL", "FI", "EE"]

    private static let fullPattern = try? NSRegularExpression(
        pattern: #"\b[A-Z]{2}\d{2}(?: ?[A-Z0-9]{4}){2,7}(?: ?[A-Z0-9]{1,3})?\b"#)
    private static let maskedPattern = try? NSRegularExpression(
        pattern: #"\b([A-Z]{2})[0-9*X#•]{2} ?([A-Z]{4})?[ *X#•0-9]*[*X#•]{2}[ *X#•]*([0-9]{3,4})\b"#)
    private static let cardPattern = try? NSRegularExpression(pattern: #"(?<![A-Z])[*X#•]{2,}[ *X#•]*([0-9]{4})\b"#)

    init(lines: [String] = []) {
        var paidByCard = false
        var paidCash = false
        for line in lines {
            let lower = line.lowercased()
            let words = Set(lower.split { !$0.isLetter }.map(String.init))
            if !words.isDisjoint(with: Self.cardWords) || Self.cardPhrases.contains(where: { lower.contains($0) }) { paidByCard = true }
            // "Contant 0,00" isn't.
            if !words.isDisjoint(with: Self.cashWords), ReceiptText.amounts(in: line).contains(where: { $0 > 0 }) { paidCash = true }

            let upper = line.uppercased()
            for match in Self.groups(Self.fullPattern, in: upper) {
                ibans.append(match[0].filter { $0 != " " })
            }
            let hidden = Self.groups(Self.maskedPattern, in: upper).filter { Self.countries.contains($0[1]) }
            for match in hidden {
                masked.append(Masked(country: match[1], bank: match[2].contains("X") ? "" : match[2], ending: match[3]))
            }
            if hidden.isEmpty, !Self.notBankCards.contains(where: { lower.contains($0) }) {
                cards += Self.groups(Self.cardPattern, in: upper).map { $0[1] }
            }
        }
        if !masked.isEmpty || (paidByCard && !paidCash) {
            method = .card
        } else if paidCash, !paidByCard {
            method = .cash
        }
    }

    /// The whole match and its groups; empty for a group that isn't there.
    private static func groups(_ pattern: NSRegularExpression?, in line: String) -> [[String]] {
        guard let pattern else { return [] }
        return pattern.matches(in: line, range: NSRange(line.startIndex..., in: line)).map { match in
            (0..<match.numberOfRanges).map { index in
                Range(match.range(at: index), in: line).map { String(line[$0]) } ?? ""
            }
        }
    }
}

/// Does the payment on a receipt also show up at your bank?
@MainActor
enum ReceiptBank {
    struct Account: Equatable {
        let name: String
        /// By its account number. Otherwise by a card that paid from it before.
        let isCertain: Bool
    }

    /// The accounts you linked.
    struct Known {
        var ibans: [(iban: String, name: String)] = []
        var names: Set<String> = []
        /// A bank doesn't say which card belongs to an account: learned from receipts of earlier payments.
        var cards: [String: String] = [:]

        nonisolated init() {}

        func account(of payment: ReceiptPayment) -> Account? {
            let found = ibans.filter { item in
                payment.ibans.contains { $0.hasPrefix(item.iban) } || payment.masked.contains { $0.fits(item.iban) }
            }
            if found.count == 1 { return Account(name: found[0].name, isCertain: true) }
            let learned = Set(payment.cards.compactMap { cards[$0] })
            return learned.count == 1 ? learned.first.map { Account(name: $0, isCertain: false) } : nil
        }
    }

    static func known(context: ModelContext) -> Known {
        var known = Known()
        let connections = ((try? context.fetch(FetchDescriptor<BankConnection>())) ?? []).filter(\.isValid)
        for account in connections.flatMap({ $0.accounts ?? [] }) where account.isEnabled {
            known.names.insert(account.displayName)
            let iban = account.iban.filter { $0 != " " }.uppercased()
            if !iban.isEmpty { known.ibans.append((iban, account.displayName)) }
        }
        guard !known.names.isEmpty else { return known }
        let withReceipt = FetchDescriptor<Expense>(predicate: #Predicate { $0.hasReceipt == true && $0.source == "bank" })
        var seen: [String: Set<String>] = [:]
        for expense in (try? context.fetch(withReceipt)) ?? [] where known.names.contains(expense.accountName) {
            for card in ReceiptPayment(lines: expense.receiptLines).cards { seen[card, default: []].insert(expense.accountName) }
        }
        // Seen with two accounts: it says nothing.
        known.cards = seen.compactMapValues { $0.count == 1 ? $0.first : nil }
        return known
    }

    // MARK: The check

    enum Check: Equatable {
        case found(String)
        /// What the receipt says, and where the payment is from.
        case otherAccount(String, String)
        case saysCard
        case saysCash
        /// Your bank sent it, and Budget counted it somewhere else.
        case counted(String)
        case notLinked(String)
        case missing(Int)
        case waiting(String)

        /// Something for you to look at.
        var isProblem: Bool {
            switch self {
            case .found, .waiting, .notLinked: return false
            default: return true
            }
        }

        var text: String {
            switch self {
            case .found(let account):
                return account.isEmpty ? L("Found at your bank") : L("Found at your bank: \(account)")
            case .otherAccount(let says, let paid):
                return L("The receipt says \(says), but this payment is from \(paid). Is it the right one?")
            case .saysCard: return L("The receipt says you paid by card. Change it to Bank")
            case .saysCash: return L("The receipt says you paid cash. Change it to Cash")
            case .counted(let how):
                return L("Your bank sent the same amount: \(how). Is it this one? Then delete this payment.")
            case .notLinked(let ending):
                return L("Paid from an account ending in \(ending) that isn't linked, so Budget can't check it.")
            case .missing(let days):
                return L("Not at your bank after \(days) days. Did you pay cash or from another account?")
            case .waiting(let account):
                return account.isEmpty ? L("Not sent by your bank yet. Budget looks for it at every sync.")
                    : L("Paid from \(account). Not sent by your bank yet; Budget looks for it at every sync.")
            }
        }

        var icon: String {
            switch self {
            case .found: return "checkmark.circle.fill"
            case .waiting: return "clock"
            case .notLinked: return "link"
            default: return "exclamationmark.circle"
            }
        }

        var color: Color {
            switch self {
            case .found: return .green
            case .waiting, .notLinked: return .secondary
            default: return .orange
            }
        }
    }

    /// What the check has to know about a payment, also one you didn't save yet.
    struct Subject {
        var lines: [String]
        var amount: Decimal?
        var date: Date
        var isCash: Bool
        /// The bank sent it.
        var isFromBank: Bool
        var accountName = ""
        /// Nil when it isn't saved yet.
        var createdAt: Date?
    }

    static func check(_ subject: Subject, known: Known, sent: [BankReport.Line], lastSync: Date?, now: Date = .now) -> Check? {
        guard !subject.lines.isEmpty else { return nil }
        let payment = ReceiptPayment(lines: subject.lines)
        let account = known.account(of: payment)
        if subject.isFromBank {
            if let account, account.isCertain, !subject.accountName.isEmpty, account.name != subject.accountName {
                return .otherAccount(account.name, subject.accountName)
            }
            return .found(subject.accountName)
        }
        if subject.isCash { return payment.method == .card || account != nil ? .saysCard : nil }
        if payment.method == .cash, account == nil { return .saysCash }
        guard !known.names.isEmpty else { return nil }

        let elsewhere: [BankReport.Outcome] = [.fixedCost, .plannedPayment, .removedByYou]
        if let line = sent.first(where: {
            $0.isDebit && $0.amount == subject.amount && elsewhere.contains($0.outcome) && (-1...10).contains(days(from: subject.date, to: $0.date))
        }) {
            return .counted(line.outcome.text)
        }
        if account == nil, let ending = payment.masked.first?.ending { return .notLinked(ending) }
        let age = days(from: subject.date, to: now)
        if age > 7, let created = subject.createdAt, let lastSync, lastSync > created, days(from: created, to: now) >= 1 {
            return .missing(age)
        }
        return .waiting(account?.name ?? "")
    }

    static func days(from start: Date, to end: Date) -> Int {
        let calendar = Calendar.current
        return calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: end)).day ?? 99
    }

    struct Open: Identifiable {
        let expense: Expense
        let check: Check
        var id: PersistentIdentifier { expense.persistentModelID }
    }

    /// The receipts of the last two months that aren't found at your bank.
    static func open(context: ModelContext, now: Date = .now) -> [Open] {
        let first = now.addingTimeInterval(-60 * 86_400)
        let recent = FetchDescriptor<Expense>(predicate: #Predicate { $0.hasReceipt == true && $0.date > first },
                                              sortBy: [SortDescriptor(\.date, order: .reverse)])
        let expenses = (try? context.fetch(recent)) ?? []
        guard !expenses.isEmpty else { return [] }
        let known = ReceiptBank.known(context: context)
        return expenses.compactMap { expense -> Open? in
            guard expense.source.isEmpty || expense.source == "bank" else { return nil }
            let subject = Subject(lines: expense.receiptLines, amount: expense.money, date: expense.date, isCash: expense.isCash,
                                  isFromBank: expense.source == "bank" && !expense.isFromGap, accountName: expense.accountName,
                                  createdAt: expense.createdAt)
            guard let check = ReceiptBank.check(subject, known: known, sent: BankReport.shared.lines, lastSync: BankSync.lastSync, now: now)
            else { return nil }
            if case .found = check { return nil }
            return Open(expense: expense, check: check)
        }
    }

    // MARK: Syncing

    /// Payments with a receipt that your bank still has to send.
    private static func waiting(_ expenses: [Expense]) -> [Expense] {
        expenses.filter { $0.source.isEmpty && $0.externalID.isEmpty && !$0.isCash && $0.money > 0 && $0.hasReceipt }
    }

    /// A receipt can be older than what a sync normally asks for: then it has to look further back.
    /// For two weeks after you added it, and not more than two months back.
    static func since(context: ModelContext, now: Date = .now) -> Date? {
        let first = now.addingTimeInterval(-60 * 86_400), added = now.addingTimeInterval(-14 * 86_400)
        let expenses = (try? context.fetch(FetchDescriptor<Expense>(predicate: #Predicate {
            $0.hasReceipt == true && $0.date > first && $0.createdAt > added
        }))) ?? []
        return waiting(expenses).map(\.date).min()?.addingTimeInterval(-86_400)
    }

    /// Payments from before the normal range: only the ones you have a receipt of, nothing else is added.
    static func claim(_ transactions: [FetchedTransaction], ownIBANs: Set<String>, context: ModelContext) {
        guard !transactions.isEmpty else { return }
        let expenses = (try? context.fetch(FetchDescriptor<Expense>())) ?? []
        var open = waiting(expenses)
        guard !open.isEmpty else { return }
        let taken = Set(expenses.map(\.externalID)).union(BankSync.dismissedValues)
        let fixedKeys = FixedCostMatcher.fixedKeys(context: context)
        let fixedIDs = FixedCostMatcher.recordedPaymentIDs(context: context)
        let known = ReceiptBank.known(context: context)
        for item in transactions where item.isDebit && !item.isPending {
            guard !taken.contains(item.id), !taken.contains(BankSync.fingerprint(of: item)), !fixedIDs.contains(item.id),
                  !ownIBANs.contains(item.counterpartyIBAN), !fixedKeys.contains(item.merchantKey) else { continue }
            _ = BankSync.takeOverManual(item, from: &open, pending: false, known: known)
        }
        context.saveOrReport()
    }
}

extension Expense {
    var receiptLines: [String] { receiptText.split(separator: "\n").map(String.init) }
}
