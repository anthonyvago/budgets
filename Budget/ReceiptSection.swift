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
                } else {
                    emptyRow
                }
            } else {
                pages
                if isReading { readingRow }
                if let total = ReceiptText.total(in: lines), let amount {
                    totalRow(total, amount: amount)
                }
                if amount != nil, ReceiptText.items(in: lines).count > 1 {
                    Button(action: onDivide) {
                        Label("Split by what's on the receipt", systemImage: "checklist")
                    }
                }
                untilRows
            }
        } header: {
            Text("Receipt (optional)")
        } footer: {
            if until != nil {
                Text("You get a reminder a week before.")
            }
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
    var lines: [String] { flatMap { $0.text.split(separator: "\n").map(String.init) } }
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

/// Tap what belongs to another category: together it becomes a part of the payment.
struct ReceiptItemsView: View {
    let items: [ReceiptText.Item]
    /// What you paid: a part has to be less.
    let total: Decimal
    let main: BudgetCategory?
    let categories: [BudgetCategory]
    let onAdd: (BudgetCategory, Decimal) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<Int> = []
    @State private var category: BudgetCategory?

    private var sum: Decimal {
        items.filter { chosen.contains($0.id) }.reduce(0) { $0 + $1.amount }
    }

    private var canAdd: Bool { category != nil && sum > 0 && sum < total }

    private var buttonTitle: String {
        guard let category, sum > 0 else { return L("Choose what goes together") }
        return L("Add ") + sum.asCurrency + L(" to ") + category.name
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Text("Category")
                        Spacer()
                        CategoryMenu(categories: categories.filter { $0.persistentModelID != main?.persistentModelID },
                                     selection: $category)
                    }
                } footer: {
                    if let main {
                        Text("The rest stays in \(main.name).")
                    }
                }
                Section("On the receipt") {
                    ForEach(items) { item in
                        Button {
                            if chosen.contains(item.id) { chosen.remove(item.id) } else { chosen.insert(item.id) }
                            Haptics.selection()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: chosen.contains(item.id) ? "checkmark.circle.fill" : "circle")
                                    .font(.title3)
                                    .foregroundStyle(chosen.contains(item.id) ? Color.accentColor : Color.secondary)
                                Text(item.name)
                                    .lineLimit(2)
                                Spacer()
                                Text(item.amount.asCurrency)
                                    .monospacedDigit()
                                    .foregroundStyle(item.amount < 0 ? Color.green : Color.primary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(chosen.contains(item.id) ? .isSelected : [])
                    }
                }
            }
            .navigationTitle("Split the receipt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                BottomButton(title: buttonTitle, isEnabled: canAdd) {
                    guard let category else { return }
                    onAdd(category, sum)
                    dismiss()
                }
            }
        }
    }
}
