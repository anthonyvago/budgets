import SwiftUI
import SwiftData
import UIKit

/// All your receipts together: look for one, see what you can still return, or scan one and let
/// Budget find the payment it belongs to.
struct ReceiptsView: View {
    @Environment(\.modelContext) private var context
    @Query(filter: #Predicate<Expense> { $0.hasReceipt == true }, sort: \Expense.date, order: .reverse)
    private var expenses: [Expense]

    @State private var searchText = ""
    @State private var viewing: Expense?
    @State private var editing: Expense?
    @State private var source: ReceiptSource?
    @State private var incoming: ReceiptInbox.Item?
    /// Not found at your bank (yet).
    @State private var open: [ReceiptBank.Open] = []

    private struct Month: Identifiable {
        let id: Date
        let expenses: [Expense]
    }

    private var found: [Expense] { expenses.filter { $0.matches(searchText) } }

    private var months: [Month] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: found) { expense in
            calendar.date(from: calendar.dateComponents([.year, .month], from: expense.date)) ?? expense.date
        }
        return grouped.map { Month(id: $0.key, expenses: $0.value) }.sorted { $0.id > $1.id }
    }

    /// The ones you can still return or use the warranty of, the first to end on top.
    private var inTime: [Expense] {
        let today = Calendar.current.startOfDay(for: .now)
        return expenses.filter { ($0.receiptUntil ?? .distantPast) >= today }
            .sorted { ($0.receiptUntil ?? .now) < ($1.receiptUntil ?? .now) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 24) {
                if searchText.isEmpty, !open.isEmpty {
                    openSection
                }
                if searchText.isEmpty, !inTime.isEmpty {
                    inTimeSection
                }
                ForEach(months) { month in
                    VStack(alignment: .leading, spacing: 12) {
                        Text(month.id.formatted(.dateTime.month(.wide).year()))
                            .font(.headline)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 104), spacing: 12, alignment: .top)], spacing: 16) {
                            ForEach(month.expenses) { card($0) }
                        }
                    }
                }
            }
            .padding()
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .overlay {
            if expenses.isEmpty {
                ContentUnavailableView {
                    Label("No receipts yet", systemImage: "doc.text.image")
                } description: {
                    Text("Scan one, and Budget finds the payment it belongs to.")
                } actions: {
                    Button(ReceiptSource.best == .photos ? "Choose photos" : "Scan receipt") { source = .best }
                        .buttonStyle(.borderedProminent)
                }
            } else if months.isEmpty {
                ContentUnavailableView.search(text: searchText)
            }
        }
        .navigationTitle("Receipts")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always),
                    prompt: L("Shop, amount or what's on it"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    ReceiptSourceButtons { source = $0 }
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel("Add a receipt")
            }
        }
        .receiptSource($source) { images in
            Task {
                // Once the scanner is gone.
                try? await Task.sleep(for: .milliseconds(600))
                incoming = ReceiptInbox.Item(images: images)
            }
        }
        .task(id: BankReport.shared.updatedAt) { check() }
        .sheet(item: $incoming, onDismiss: check) { item in
            ReceiptMatchView(images: item.images)
        }
        .fullScreenCover(item: $viewing) { expense in
            SavedReceiptViewer(expense: expense)
        }
        .sheet(item: $editing, onDismiss: check) { expense in
            ExpenseFormView(expense: expense)
        }
    }

    private func check() { open = ReceiptBank.open(context: context) }

    private var openSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Not found at your bank yet")
                .font(.headline)
            VStack(spacing: 0) {
                ForEach(open) { item in
                    Button {
                        editing = item.expense
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(item.expense.title)
                                    .lineLimit(1)
                                Spacer()
                                Text(item.expense.money.asCurrency)
                                    .monospacedDigit()
                            }
                            Label(item.check.text, systemImage: item.check.icon)
                                .font(.caption)
                                .foregroundStyle(item.check.color)
                                .multilineTextAlignment(.leading)
                        }
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if item.id != open.last?.id { Divider() }
                }
            }
            .padding(.horizontal, 14)
            .background(Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private var inTimeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Return or warranty")
                .font(.headline)
            VStack(spacing: 0) {
                ForEach(inTime) { expense in
                    Button {
                        viewing = expense
                    } label: {
                        HStack {
                            Text(expense.title)
                                .lineLimit(1)
                            Spacer()
                            Text("until \((expense.receiptUntil ?? .now).shortDayTitle)")
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 12)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if expense.persistentModelID != inTime.last?.persistentModelID { Divider() }
                }
            }
            .padding(.horizontal, 14)
            .background(Color(uiColor: .secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private func card(_ expense: Expense) -> some View {
        let pages = Receipts.pages(of: expense)
        return Button {
            viewing = expense
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                picture(pages.first)
                    .frame(height: 138)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(alignment: .topTrailing) {
                        if pages.count > 1 {
                            Text("\(pages.count)")
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.regularMaterial, in: Capsule())
                                .padding(6)
                        }
                    }
                Text(expense.title)
                    .font(.subheadline)
                    .lineLimit(1)
                Text(expense.money.asCurrency)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Open the payment", systemImage: "square.and.pencil") { editing = expense }
        }
    }

    private func picture(_ page: ReceiptPage?) -> some View {
        Color(uiColor: .secondarySystemFill)
            .overlay(alignment: .top) {
                if let data = page?.thumbnail ?? page?.image, let image = UIImage(data: data) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            .clipped()
    }
}

/// The way to your receipts, with how many you should look at.
struct ReceiptsLink: View {
    @Environment(\.modelContext) private var context
    @State private var problems = 0

    var body: some View {
        NavigationLink {
            ReceiptsView()
        } label: {
            Label("Receipts", systemImage: "doc.text.image")
        }
        .badge(problems)
        .task(id: BankReport.shared.updatedAt) { count() }
        .onAppear(perform: count)
    }

    private func count() { problems = ReceiptBank.open(context: context).filter(\.check.isProblem).count }
}

/// A receipt without a payment: Budget reads it and shows which payment it's probably for.
struct ReceiptMatchView: View {
    let images: [UIImage]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \Expense.date, order: .reverse) private var expenses: [Expense]
    @State private var drafts: [ReceiptDraft] = []
    @State private var isReading = true
    @State private var searchText = ""
    @State private var viewing: ReceiptDraft?
    @State private var known = ReceiptBank.Known()
    /// It isn't in the app yet.
    @State private var makesNew = false

    init(images: [UIImage], drafts: [ReceiptDraft] = []) {
        self.images = images
        _drafts = State(initialValue: drafts)
    }

    var body: some View {
        if makesNew {
            ExpenseFormView(receipts: drafts, findsPayment: false)
        } else {
            NavigationStack { list }
        }
    }

    private var list: some View {
        let lines = drafts.lines
        let total = ReceiptText.total(in: lines)
        let likely = isReading || !searchText.isEmpty ? [] : Array(Receipts.matches(
            total: total, date: ReceiptText.date(in: lines), text: lines.joined(separator: " "), in: expenses,
            payment: ReceiptPayment(lines: lines), known: known).prefix(5))
        let ids = Set(likely.map(\.persistentModelID))
        let others = expenses.lazy
            .filter { $0.source != "refund" && $0.money > 0 && !ids.contains($0.persistentModelID) && $0.matches(searchText) }
            .prefix(searchText.isEmpty ? 15 : 40)

        return List {
            Section {
                HStack(spacing: 12) {
                    if let first = drafts.first {
                        Button {
                            viewing = first
                        } label: {
                            ReceiptThumbnail(draft: first)
                                .frame(width: 60, height: 80)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("View receipt")
                    }
                    if isReading {
                        ProgressView()
                        Text("Reading the receipt…")
                            .foregroundStyle(.secondary)
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ReceiptText.shop(in: lines) ?? L("Receipt"))
                                .fontWeight(.medium)
                                .lineLimit(1)
                            if let day = ReceiptText.date(in: lines) {
                                Text(day.dayTitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if let total {
                            Text(total.asCurrency)
                                .monospacedDigit()
                                .fontWeight(.medium)
                        }
                    }
                }
            }
            if !likely.isEmpty {
                Section("Probably this one") {
                    ForEach(likely) { row($0) }
                }
            }
            if !isReading {
                Section {
                    Button {
                        makesNew = true
                    } label: {
                        Label("New payment", systemImage: "plus.circle")
                    }
                } footer: {
                    Text("Paid by card? The payment from your bank takes its place later, and keeps the receipt.")
                }
            }
            Section("Another payment") {
                ForEach(Array(others)) { row($0) }
            }
        }
        .navigationTitle("Which payment?")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $searchText, prompt: L("Name, category, note or amount"))
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
        }
        .fullScreenCover(item: $viewing) { draft in
            ReceiptViewer(drafts: $drafts, title: L("Receipt"), current: draft.id)
        }
        .task {
            known = ReceiptBank.known(context: context)
            guard isReading else { return }
            for image in images.prefix(Receipts.maxPages) {
                if let draft = await ReceiptImage.draft(from: image) { drafts.append(draft) }
            }
            withAnimation(.budgetChange) { isReading = false }
        }
        .onChange(of: drafts.isEmpty) { _, isEmpty in
            if isEmpty, !isReading { dismiss() }
        }
    }

    private func row(_ expense: Expense) -> some View {
        Button {
            Receipts.add(drafts, to: expense, context: context)
            Haptics.success()
            Toast.shared.show(L("Receipt added to \(expense.title)"), icon: "paperclip")
            dismiss()
        } label: {
            ExpenseRow(expense: expense, showDate: true)
        }
        .buttonStyle(.plain)
        .disabled(isReading || drafts.isEmpty)
    }
}

/// What you want with the receipt of a payment in a list.
struct ReceiptTask: Identifiable {
    let expense: Expense
    /// Where a new page comes from; nil = look at what's there.
    var source: ReceiptSource?
    var id: String { "\(expense.persistentModelID.hashValue)-\(source?.rawValue ?? "")" }
}

extension View {
    /// "View receipt" and "Add a receipt" from a list, without opening the payment.
    func receiptTasks(_ task: Binding<ReceiptTask?>) -> some View {
        modifier(ReceiptTasks(task: task))
    }
}

private struct ReceiptTasks: ViewModifier {
    @Binding var task: ReceiptTask?
    @Environment(\.modelContext) private var context
    /// Still known after the scanner closed.
    @State private var target: Expense?

    func body(content: Content) -> some View {
        content
            .onChange(of: task?.id) { _, _ in
                if let task, task.source != nil { target = task.expense }
            }
            .fullScreenCover(item: Binding(get: { task?.source == nil ? task : nil }, set: { _ in task = nil })) { task in
                SavedReceiptViewer(expense: task.expense)
            }
            .receiptSource(Binding(get: { task?.source }, set: { if $0 == nil { task = nil } })) { images in
                guard let target else { return }
                Task {
                    var drafts: [ReceiptDraft] = []
                    for image in images {
                        if let draft = await ReceiptImage.draft(from: image) { drafts.append(draft) }
                    }
                    guard !drafts.isEmpty, target.modelContext != nil else { return }
                    Receipts.add(drafts, to: target, context: context)
                    Haptics.success()
                    Toast.shared.show(L("Receipt added to \(target.title)"), icon: "paperclip")
                }
            }
    }
}

/// In the menu of a payment in a list.
struct ReceiptMenuItems: View {
    let expense: Expense
    @Binding var task: ReceiptTask?

    var body: some View {
        if expense.hasReceipt {
            Button("View receipt", systemImage: "paperclip") { task = ReceiptTask(expense: expense) }
        }
        Menu {
            ReceiptSourceButtons { task = ReceiptTask(expense: expense, source: $0) }
        } label: {
            Label(expense.hasReceipt ? "Add a page" : "Add a receipt", systemImage: "doc.badge.plus")
        }
    }
}
