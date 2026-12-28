import SwiftUI
import SwiftData
import UIKit

/// The receipt in the payment screen: its pages, what's read from them, and until when you need it.
struct ReceiptSection: View {
    @Binding var drafts: [ReceiptDraft]
    @Binding var until: Date?
    /// What you paid.
    let amount: Decimal?
    let isReading: Bool
    /// For a new payment: large, and it says what it does for you.
    var isProminent = false
    /// What was filled in from the receipt; empty when nothing could be read. Nil = nothing to say.
    var filledIn: [String]?
    /// Which categories the products are in.
    var productsText = ""
    /// Whether your bank has this payment too.
    var check: ReceiptBank.Check?
    /// Changes cash to bank or back, as the receipt says.
    var onFixMethod: (() -> Void)?
    /// Takes the total over as the amount (not for a payment from the bank).
    var onUseTotal: ((Decimal) -> Void)?
    let onAdd: (ReceiptSource) -> Void
    let onOpen: (ReceiptDraft) -> Void
    let onDivide: () -> Void

    private var lines: [String] { drafts.lines }

    var body: some View {
        Section {
            if drafts.isEmpty {
                if isReading {
                    readingRow
                } else if isProminent {
                    prominentRow
                    sourcesRow
                } else {
                    emptyRow
                }
            } else {
                pages
                if isReading {
                    readingRow
                } else if let filledIn {
                    filledInRow(filledIn)
                }
                if let total = ReceiptText.total(in: lines), let amount {
                    totalRow(total, amount: amount)
                }
                if let check, !isReading { checkRow(check) }
                if amount != nil, !drafts.items.isEmpty {
                    Button(action: onDivide) {
                        HStack {
                            Label("Products", systemImage: "checklist")
                            Spacer()
                            Text(productsText)
                                .foregroundStyle(Color.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                }
                untilRows
            }
        } header: {
            if isProminent, !drafts.isEmpty {
                Text("Receipt")
            } else if isProminent {
                Text("Fastest: with the receipt")
            } else {
                Text("Receipt (optional)")
            }
        } footer: {
            if until != nil {
                Text("You get a reminder a week before.")
            }
        }
    }

    private var prominentRow: some View {
        Button {
            onAdd(.best)
        } label: {
            HStack(spacing: 14) {
                Image(systemName: ReceiptSource.best == .photos ? "photo.on.rectangle" : "doc.viewfinder")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(ReceiptSource.best == .photos ? "Choose a photo of the receipt" : "Scan the receipt")
                        .font(.headline)
                        .foregroundStyle(Color.primary)
                    Text("Budget fills in the amount, shop, day and products. Did your bank already send it? Then it finds the payment.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var sourcesRow: some View {
        Menu {
            ReceiptSourceButtons(choose: onAdd)
        } label: {
            Label("Photo, file or paste", systemImage: "photo.on.rectangle")
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
    }

    @ViewBuilder
    private func filledInRow(_ found: [String]) -> some View {
        if found.isEmpty {
            Label("Budget couldn't read this receipt. Fill it in yourself below.", systemImage: "exclamationmark.circle")
                .font(.subheadline)
                .foregroundStyle(.orange)
        } else {
            Label {
                Text("Read from the receipt: \(ListFormatter.localizedString(byJoining: found)). Is it right?")
            } icon: {
                Image(systemName: "sparkles")
            }
            .font(.subheadline)
            .foregroundStyle(Color.accentColor)
        }
    }

    private var emptyRow: some View {
        HStack {
            Button {
                onAdd(.best)
            } label: {
                Label(ReceiptSource.best == .photos ? "Choose photos" : "Scan receipt",
                      systemImage: ReceiptSource.best == .photos ? "photo.on.rectangle" : "doc.viewfinder")
            }
            .buttonStyle(.borderless)
            Spacer()
            Menu {
                ReceiptSourceButtons(choose: onAdd)
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .buttonStyle(.borderless)
        }
    }

    private var readingRow: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text("Reading the receipt…")
                .foregroundStyle(.secondary)
        }
    }

    private var pages: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(drafts) { draft in
                    Button {
                        onOpen(draft)
                    } label: {
                        ReceiptThumbnail(draft: draft)
                            .frame(width: 84, height: 112)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: "plus.magnifyingglass")
                                    .font(.caption2.weight(.semibold))
                                    .padding(5)
                                    .background(.regularMaterial, in: Circle())
                                    .padding(5)
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("View receipt")
                    .contextMenu {
                        Button("Remove", systemImage: "trash", role: .destructive) {
                            withAnimation(.budgetChange) { drafts.removeAll { $0.id == draft.id } }
                        }
                    }
                }
                if drafts.count < Receipts.maxPages {
                    Menu {
                        ReceiptSourceButtons(choose: onAdd)
                    } label: {
                        Image(systemName: "plus")
                            .font(.title3.weight(.semibold))
                            .frame(width: 56, height: 112)
                            .background(Color(uiColor: .secondarySystemFill),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Add a page")
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func totalRow(_ total: Decimal, amount: Decimal) -> some View {
        if total == amount {
            Label("The total is the same as what you paid", systemImage: "checkmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(.green)
        } else if let onUseTotal {
            Button {
                onUseTotal(total)
            } label: {
                Label("Use \(total.asCurrency) from the receipt", systemImage: "doc.text.viewfinder")
            }
        } else {
            Label("The receipt says \(total.asCurrency)", systemImage: "exclamationmark.circle")
                .font(.subheadline)
                .foregroundStyle(.orange)
        }
    }

    @ViewBuilder
    private func checkRow(_ check: ReceiptBank.Check) -> some View {
        if check == .saysCard || check == .saysCash, let onFixMethod {
            Button(action: onFixMethod) {
                Label(check.text, systemImage: "arrow.left.arrow.right")
            }
        } else {
            Label(check.text, systemImage: check.icon)
                .font(.subheadline)
                .foregroundStyle(check.color)
        }
    }

    @ViewBuilder
    private var untilRows: some View {
        Toggle(isOn: Binding(get: { until != nil }, set: { isOn in
            withAnimation(.budgetChange) {
                until = isOn ? Calendar.current.date(byAdding: .day, value: 30, to: .now) : nil
            }
            if isOn { Task { _ = await Notifications.requestPermission() } }
        })) {
            Label("Return or warranty", systemImage: "arrow.uturn.backward.square")
        }
        if let day = until {
            DatePicker("Until", selection: Binding(get: { day }, set: { until = $0 }), displayedComponents: .date)
            HStack(spacing: 8) {
                chip(L("30 days"), .day, 30)
                chip(L("1 year"), .year, 1)
                chip(L("2 years"), .year, 2)
            }
        }
    }

    private func chip(_ title: String, _ unit: Calendar.Component, _ value: Int) -> some View {
        Button {
            until = Calendar.current.date(byAdding: unit, value: value, to: .now)
            Haptics.selection()
        } label: {
            Text(title)
                .font(.footnote.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(uiColor: .secondarySystemFill), in: Capsule())
        }
        .buttonStyle(PressableStyle())
    }
}

extension [ReceiptDraft] {
    /// Everything that's read, page after page.
    var lines: [String] { flatMap(\.lines) }

    /// The products, with an ID that stays the same when the pages change place.
    var items: [ReceiptText.Item] {
        let places = flatMap { page -> [String] in page.lines.indices.map { "\(page.id)#\($0)" } }
        return ReceiptText.items(in: lines).map { item in
            var copy = item
            if let index = Int(item.id), places.indices.contains(index) { copy.id = places[index] }
            return copy
        }
    }
}

extension ReceiptDraft {
    var lines: [String] { text.split(separator: "\n").map(String.init) }
}

/// The small picture of a page.
struct ReceiptThumbnail: View {
    let draft: ReceiptDraft

    var body: some View {
        // Its top is what you recognise it by.
        Color(uiColor: .secondarySystemFill)
            .overlay(alignment: .top) {
                if let image = UIImage(data: draft.thumbnail ?? draft.image) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
    }
}

/// The products on a receipt, each with its own category. They're all in the main category until you
/// say otherwise; what you move becomes a part of the payment.
enum ReceiptSplit {
    /// The category you chose for a product, by its ID.
    static func choices(in drafts: [PartDraft]) -> [String: BudgetCategory] {
        var result: [String: BudgetCategory] = [:]
        for draft in drafts {
            guard let category = draft.category else { continue }
            for item in draft.items { result[item] = category }
        }
        return result
    }

    /// The payment after choosing. Nil when it can't be: more than you paid, or only a discount.
    static func apply(_ choices: [String: BudgetCategory], items: [ReceiptText.Item], main: BudgetCategory, total: Decimal,
                      drafts: [PartDraft]) -> (main: BudgetCategory, drafts: [PartDraft])? {
        var groups: [(category: BudgetCategory, sum: Decimal, items: Set<String>)] = []
        for item in items {
            guard let category = choices[item.id], category !== main else { continue }
            if let index = groups.firstIndex(where: { $0.category === category }) {
                groups[index].sum += item.amount
                groups[index].items.insert(item.id)
            } else {
                groups.append((category, item.amount, [item.id]))
            }
        }
        guard groups.allSatisfy({ $0.sum > 0 }) else { return nil }
        // Parts you typed yourself stay.
        let typed = drafts.filter { draft in
            draft.items.isEmpty && !draft.isEmpty && draft.category !== main
                && !groups.contains { $0.category === draft.category }
        }
        var newMain = main
        // Nothing left for the main category: the largest one takes its place.
        if typed.isEmpty, groups.reduce(0, { $0 + $1.items.count }) == items.count,
           let largest = groups.indices.max(by: { groups[$0].sum < groups[$1].sum }) {
            newMain = groups.remove(at: largest).category
        }
        let parts = typed + groups.map { group in
            // An amount you changed yourself stays, as long as it's about the same products.
            drafts.first { $0.category === group.category && $0.items == group.items }
                ?? PartDraft(category: group.category, amountText: group.sum.editableAmount, items: group.items)
        }
        guard parts.reduce(Decimal(0), { $0 + ($1.amount ?? 0) }) < total else { return nil }
        return (newMain, parts)
    }
}

struct ReceiptItemsView: View {
    let items: [ReceiptText.Item]
    /// What you paid.
    let total: Decimal
    let categories: [BudgetCategory]
    let drafts: [PartDraft]
    let onDone: (BudgetCategory, [PartDraft]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var main: BudgetCategory?
    @State private var choices: [String: BudgetCategory]

    init(items: [ReceiptText.Item], total: Decimal, main: BudgetCategory?, categories: [BudgetCategory], drafts: [PartDraft],
         onDone: @escaping (BudgetCategory, [PartDraft]) -> Void) {
        self.items = items
        self.total = total
        self.categories = categories
        self.drafts = drafts
        self.onDone = onDone
        _main = State(initialValue: main)
        _choices = State(initialValue: ReceiptSplit.choices(in: drafts))
    }

    private var result: (main: BudgetCategory, drafts: [PartDraft])? {
        main.flatMap { ReceiptSplit.apply(choices, items: items, main: $0, total: total, drafts: drafts) }
    }

    /// What each category gets, the main one first.
    private func sums(_ outcome: (main: BudgetCategory, drafts: [PartDraft])) -> [Sum] {
        let parts = outcome.drafts.compactMap { draft in
            draft.category.map { Sum(category: $0, amount: draft.amount ?? 0) }
        }
        let rest = total - parts.reduce(Decimal(0)) { $0 + $1.amount }
        return [Sum(category: outcome.main, amount: rest)] + parts
    }

    private struct Sum: Identifiable {
        let category: BudgetCategory
        let amount: Decimal
        var id: PersistentIdentifier { category.persistentModelID }
    }

    var body: some View {
        let outcome = result
        NavigationStack {
            List {
                Section {
                    HStack {
                        Text("Everything in")
                        Spacer()
                        CategoryMenu(categories: categories, selection: Binding(get: { main }, set: { if let new = $0 { main = new } }))
                    }
                } footer: {
                    Text("Only choose a category for the products that belong somewhere else.")
                }
                Section("Products") {
                    ForEach(items) { item in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                    .lineLimit(2)
                                Text(item.amount.asCurrency)
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(item.amount < 0 ? Color.green : Color.secondary)
                            }
                            Spacer()
                            CategoryMenu(categories: categories, selection: Binding(
                                get: { choices[item.id] ?? main },
                                set: { choices[item.id] = $0 === main ? nil : $0 }))
                                .opacity(choices[item.id] == nil ? 0.55 : 1)
                        }
                    }
                }
                Section {
                    if let outcome {
                        ForEach(sums(outcome)) { row in
                            HStack(spacing: 10) {
                                CategoryIcon(category: row.category, size: 24)
                                Text(row.category.name)
                                Spacer()
                                Text(row.amount.asCurrency)
                                    .monospacedDigit()
                            }
                        }
                    } else {
                        Label("Together that's more than you paid, or only a discount.", systemImage: "exclamationmark.circle")
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text("Together")
                } footer: {
                    Text("What the receipt doesn't list by product stays in the first category, so it always adds up to \(total.asCurrency).")
                }
            }
            .navigationTitle("Products")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if let outcome { onDone(outcome.main, outcome.drafts) }
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(outcome == nil)
                }
            }
        }
    }
}
