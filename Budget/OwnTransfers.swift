import SwiftData
import SwiftUI

/// Money you move between your own accounts isn't spending and isn't income. The bank often says so
/// itself (the other side is an account you connected), but not always: Trade Republic gives no name or
/// account number at all. So the money leaving one account and arriving at another is put together:
/// recognised by itself when something proves it, and otherwise only suggested.
struct TransferPartner: Hashable {
    /// The payment that left the other account.
    let id: String
    let name: String
    let date: Date
    let account: String
    /// As the bank calls that account, like in `Expense.accountName`.
    let accountName: String
    let toAccount: String
    /// How to recognise the next one, once you said this one is a transfer.
    let marks: Set<String>
    let isCertain: Bool
}

enum OwnTransfers {
    /// Stands for "one of your own accounts" in `FetchedTransaction.counterpartyIBAN`, so a recognised
    /// transfer is left out everywhere one with a known account number is.
    static let token = "OWN-TRANSFER"
    static let marksKey = "ownTransferMarks"

    struct Account {
        let uid: String
        let iban: String
        let bank: String
        let label: String
    }

    /// The words that make a bank's name: "Trade Republic Bank" → trade, republic.
    static func words(ofBank name: String) -> Set<String> {
        let general: Set<String> = ["bank", "banking", "business", "personal", "retail", "private", "nederland",
                                    "netherlands", "the", "nv", "bv", "sa", "se", "ag", "uab", "gmbh"]
        return words(name).subtracting(general)
    }

    private static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
    }

    static func mentions(_ text: String, bank: String) -> Bool {
        let wanted = words(ofBank: bank)
        // "Revolut**1234*" is one word with digits behind it at some banks.
        let found = words(text).union(words(String(text.map { $0.isLetter ? $0 : " " })))
        return !wanted.isEmpty && wanted.isSubset(of: found)
    }

    /// Recognises the next transfer to the same account or name.
    static func mark(of item: FetchedTransaction) -> String? {
        if !item.counterpartyIBAN.isEmpty { return item.counterpartyIBAN }
        return item.isNameless ? nil : "name|" + item.merchantKey
    }

    private enum Proof { case certain, possible, none }

    private static func proof(_ out: FetchedTransaction, _ into: FetchedTransaction, from: Account, to: Account,
                              ibans: Set<String>, confirmed: Set<String>) -> Proof {
        // It names one of your accounts: this one, or another one.
        if ibans.contains(out.counterpartyIBAN) { return out.counterpartyIBAN == to.iban ? .certain : .none }
        if ibans.contains(into.counterpartyIBAN) { return into.counterpartyIBAN == from.iban ? .certain : .none }
        if let mark = mark(of: out), confirmed.contains(mark) { return .certain }
        if let mark = mark(of: into), confirmed.contains(mark) { return .certain }
        if from.bank != to.bank,
           mentions(out.counterparty, bank: to.bank) || mentions(into.counterparty, bank: from.bank) { return .certain }
        // Your own name on both sides. Not when they are accounts of someone else.
        let isElsewhere = (!out.counterpartyIBAN.isEmpty && !to.iban.isEmpty)
            || (!into.counterpartyIBAN.isEmpty && !from.iban.isEmpty)
        if !out.isNameless, out.merchantKey == into.merchantKey, !isElsewhere { return .certain }
        // A side without a name can be anything, but not a card payment on the other side.
        return (out.isNameless || into.isNameless) && out.mcc.isEmpty ? .possible : .none
    }

    /// Finds the two sides of each transfer: the same amount, from one account to another, at most
    /// five days apart (one bank can book it later). Each payment is used once, the surest first.
    /// `refused`: money in that you said isn't a transfer.
    static func matched(_ transactions: [FetchedTransaction], accounts: [Account], refused: Set<String>,
                        confirmed: Set<String>) -> [FetchedTransaction] {
        guard accounts.count > 1 else { return transactions }
        let byUID = Dictionary(accounts.map { ($0.uid, $0) }, uniquingKeysWith: { first, _ in first })
        let ibans = Set(accounts.map(\.iban)).subtracting([""])
        let out = transactions.indices.filter { transactions[$0].isDebit && !transactions[$0].isPending }
        let byAmount = Dictionary(grouping: out) { transactions[$0].amount }

        struct Pair {
            let out: Int
            let into: Int
            let days: Int
            let isCertain: Bool
        }
        var pairs: [Pair] = []
        for into in transactions.indices {
            let credit = transactions[into]
            guard !credit.isDebit, !credit.isPending, !refused.contains(credit.id),
                  let to = byUID[credit.accountUID] else { continue }
            for index in byAmount[credit.amount] ?? [] {
                let debit = transactions[index]
                guard debit.accountUID != credit.accountUID, let from = byUID[debit.accountUID] else { continue }
                let days = abs(Int((credit.date.timeIntervalSince(debit.date) / 86_400).rounded()))
                guard days <= 5 else { continue }
                let found = proof(debit, credit, from: from, to: to, ibans: ibans, confirmed: confirmed)
                if found != .none {
                    pairs.append(Pair(out: index, into: into, days: days, isCertain: found == .certain))
                }
            }
        }
        pairs.sort { first, second in
            if first.isCertain != second.isCertain { return first.isCertain }
            return (first.days, first.into, first.out) < (second.days, second.into, second.out)
        }

        var result = transactions
        var used: Set<Int> = []
        for pair in pairs where !used.contains(pair.out) && !used.contains(pair.into) {
            used.formUnion([pair.out, pair.into])
            let debit = transactions[pair.out], credit = transactions[pair.into]
            result[pair.into].partner = TransferPartner(
                id: debit.id, name: debit.counterparty, date: debit.date,
                account: byUID[debit.accountUID]?.label ?? debit.accountName, accountName: debit.accountName,
                toAccount: byUID[credit.accountUID]?.label ?? credit.accountName,
                marks: Set([mark(of: debit), mark(of: credit)].compactMap { $0 }), isCertain: pair.isCertain)
            if pair.isCertain {
                result[pair.out].counterpartyIBAN = token
                result[pair.into].counterpartyIBAN = token
            }
        }
        return result
    }
}

@MainActor
extension OwnTransfers {
    static var confirmed: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: marksKey) ?? []) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: marksKey) }
    }

    /// How your accounts are called: the bank, and which account when there are more.
    static func accounts(context: ModelContext) -> [Account] {
        let connections = ((try? context.fetch(FetchDescriptor<BankConnection>())) ?? []).filter(\.isValid)
        return connections.flatMap { connection -> [Account] in
            let links = connection.accounts ?? []
            return links.map { link in
                Account(uid: link.uid, iban: link.iban.replacingOccurrences(of: " ", with: "").uppercased(),
                        bank: connection.bankName,
                        label: links.count == 1 ? connection.bankName : connection.bankName + " · " + link.displayName)
            }
        }
    }

    static func label(ofIBAN iban: String, context: ModelContext) -> String {
        accounts(context: context).first { !$0.iban.isEmpty && $0.iban == iban }?.label ?? ""
    }

    static func matched(_ transactions: [FetchedTransaction], context: ModelContext) -> [FetchedTransaction] {
        let refused = ((try? context.fetch(FetchDescriptor<IncomingPayment>())) ?? []).filter(\.isNotTransfer)
        return matched(transactions, accounts: accounts(context: context), refused: Set(refused.map(\.externalID)),
                       confirmed: confirmed)
    }

    /// Keeps the transfers in `transactions` out of what you spent and what came in. Before the new
    /// payments are added; `from`: older ones aren't in the app.
    static func record(_ transactions: [FetchedTransaction], from: Date, context: ModelContext) {
        let found = transactions.filter { credit in
            credit.partner.map { max($0.date, credit.date) >= from } ?? false
        }
        guard !found.isEmpty else { return }
        let payments = (try? context.fetch(FetchDescriptor<IncomingPayment>())) ?? []
        var known = Dictionary(payments.map { ($0.externalID, $0) }, uniquingKeysWith: { first, _ in first })
        for credit in found {
            guard let partner = credit.partner else { continue }
            let payment: IncomingPayment
            if let existing = known[credit.id] {
                // You said what it is, or that it isn't a transfer.
                guard !existing.isNotTransfer, existing.needsCheck || existing.kind == .transfer else { continue }
                payment = existing
            } else {
                payment = IncomingPayment(externalID: credit.id, name: credit.counterparty, amount: credit.amount,
                                          date: credit.date, accountName: credit.accountName, details: credit.details)
                context.insert(payment)
                known[credit.id] = payment
            }
            guard !payment.isOwnTransfer || payment.outgoingID.isEmpty
                    || payment.outgoingID.hasPrefix(BalanceGaps.prefix) else { continue }
            payment.outgoingID = partner.id
            payment.outgoingName = partner.name
            payment.outgoingDate = partner.date
            payment.fromAccount = partner.account
            payment.outgoingAccount = partner.accountName
            payment.toAccount = partner.toAccount
            payment.transferMarks = partner.marks.sorted().joined(separator: "\n")
            // A payment you already checked isn't removed without asking.
            let counted = expense(partner.id, context: context)
            if partner.isCertain, counted == nil || (counted?.needsReview == true && counted?.hasYourWork == false) {
                complete(payment, context: context)
            }
        }
        context.saveOrReport()
    }

    /// The payment on the other side, when it's still counted as spending.
    static func expense(_ id: String, context: ModelContext) -> Expense? {
        guard !id.isEmpty else { return nil }
        return (try? context.fetch(FetchDescriptor<Expense>(predicate: #Predicate { $0.externalID == id })))?.first
    }

    private static func complete(_ payment: IncomingPayment, context: ModelContext) {
        payment.kindRaw = IncomingKind.transfer.rawValue
        payment.isOwnTransfer = true
        payment.isNotTransfer = false
        guard !payment.outgoingID.isEmpty else { return }
        if let expense = expense(payment.outgoingID, context: context) { context.delete(expense) }
        if !BankSync.dismissedValues.contains(payment.outgoingID) {
            BankSync.dismiss(externalID: payment.outgoingID)
        }
    }

    /// You say it's a transfer. The next one like it is recognised by itself.
    static func accept(_ payment: IncomingPayment, context: ModelContext) {
        confirmed.formUnion(payment.transferMarks.split(separator: "\n").map(String.init))
        complete(payment, context: context)
        context.saveOrReport()
        IncomingPayments.releaseOrphans(context: context)
    }

    /// It wasn't one: the money in is asked again, and the payment is back, to check.
    static func release(_ payment: IncomingPayment, context: ModelContext) {
        guard payment.isOwnTransfer else { return }
        payment.isOwnTransfer = false
        payment.isNotTransfer = true
        confirmed.subtract(payment.transferMarks.split(separator: "\n").map(String.init))
        let id = payment.outgoingID
        payment.outgoingID = ""
        guard !id.isEmpty else { return }
        if id.hasPrefix(BalanceGaps.prefix) {
            // Not booked yet: ask what it was.
            BalanceGaps.shared.reopen(pendingID: id)
            return
        }
        BankSync.forget(ids: [id])
        // A fixed cost or something you planned never was a payment in the list.
        let planned = (try? context.fetch(FetchDescriptor<PlannedPayment>())) ?? []
        guard expense(id, context: context) == nil, !planned.contains(where: { $0.externalID == id }),
              !FixedCostMatcher.recordedPaymentIDs(context: context).contains(id) else { return }
        let back = Expense(amount: payment.money, date: payment.outgoingDate ?? payment.date,
                           note: payment.outgoingName, category: nil)
        back.externalID = id
        back.source = "bank"
        back.accountName = payment.outgoingAccount
        back.needsReview = true
        context.insert(back)
    }
}

extension Expense {
    /// You did more than choosing a category: split it, shared it, named it…
    var hasYourWork: Bool {
        hasParts || hasAlso || splitOthers > 0 || repaidPeople > 0 || hasReceipt || !memo.isEmpty
            || !tripKey.isEmpty || namedByYou
    }
}

// MARK: - Views

/// At the end of a period in Transactions: where the money you moved went.
struct OwnTransfersSection: View {
    let transfers: [IncomingPayment]

    var body: some View {
        if !transfers.isEmpty {
            Section {
                NavigationLink {
                    OwnTransfersView(ids: Set(transfers.map(\.persistentModelID)))
                } label: {
                    HStack {
                        Label("Between your accounts", systemImage: "arrow.left.arrow.right")
                        Spacer()
                        Text("\(transfers.count)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            } footer: {
                Text("Money you moved yourself. It isn't counted as spending or income.")
            }
        }
    }
}

struct OwnTransfersView: View {
    /// The ones of the period you came from.
    let ids: Set<PersistentIdentifier>

    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<IncomingPayment> { $0.isOwnTransfer == true }, sort: \IncomingPayment.date, order: .reverse)
    private var all: [IncomingPayment]

    var body: some View {
        let transfers = all.filter { ids.contains($0.persistentModelID) }
        List {
            if transfers.isEmpty {
                ContentUnavailableView("No transfers", systemImage: "arrow.left.arrow.right")
                    .listRowBackground(Color.clear)
            } else {
                Section {
                    ForEach(transfers) { payment in
                        row(payment)
                    }
                } footer: {
                    Text("Not a transfer? Swipe it to the left. Then it's back in Transactions, to check.")
                }
            }
        }
        .navigationTitle("Between your accounts")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ payment: IncomingPayment) -> some View {
        HStack(spacing: 12) {
            CategoryIcon(icon: "arrow.left.arrow.right", color: .gray)
            VStack(alignment: .leading, spacing: 2) {
                Text(payment.routeText)
                    .lineLimit(2)
                Text(payment.date.dayTitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(payment.money.asCurrency)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .swipeActions(edge: .trailing) {
            Button("Not a transfer") {
                withAnimation(.budgetChange) {
                    IncomingPayments.set(payment, to: nil, context: context)
                }
                Toast.shared.show(L("Back in Transactions, to check"), icon: "arrow.uturn.backward.circle.fill", color: .orange)
            }
            .tint(.orange)
        }
    }
}

extension IncomingPayment {
    /// "First Bank → Second Bank".
    var routeText: String {
        let to = toAccount.isEmpty ? accountName : toAccount
        return fromAccount.isEmpty ? to : fromAccount + " → " + to
    }
}
