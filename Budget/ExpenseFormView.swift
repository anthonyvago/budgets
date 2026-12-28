import SwiftUI
import SwiftData
import UIKit

/// Quickly add an expense, or edit an existing one.
struct ExpenseFormView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \BudgetCategory.sortOrder) private var categories: [BudgetCategory]
    @AppStorage("lastCategoryName") private var lastCategoryName = ""

    private let expense: Expense?
    /// Money that left your account; this is the payment it was for.
    private let gap: BalanceGap?

    @State private var amountText: String
    @State private var date: Date
    @State private var note: String
    /// Your own note with a bank payment.
    @State private var memo: String
    /// What the shop is called in the app.
    @State private var shownName: String
    @State private var quickPayments: [QuickPayment] = []
    @State private var selectedCategory: BudgetCategory?
    /// Other categories a part of it goes to.
    @State private var parts: [PartDraft]
    /// Other categories it counts for in full.
    @State private var also: [BudgetCategory]
    @State private var subName: String
    @Query private var periods: [BudgetPeriod]
    @Query(sort: \TripBudget.startDate, order: .reverse) private var trips: [TripBudget]
    /// The trip you chose; nil = as its date says.
    @State private var tripKey: String?
    @State private var receipts: [ReceiptDraft]
    @State private var receiptUntil: Date?
    @State private var didLoadReceipt = false
    /// Pages that are still being read.
    @State private var readingCount = 0
    @State private var receiptSource: ReceiptSource?
    @State private var viewing: ReceiptDraft?
    @State private var dividing = false
    @State private var confirmDelete = false
    @State private var addingCategory = false
    @State private var paymentMethod: String
    /// Cash in your wallet (nil when you haven't counted it).
    @State private var cashOnHand: Decimal?
    @State private var classifying: Expense?
    @State private var ruleOffer: RuleOffer?
    @FocusState private var amountFocused: Bool
    /// Imported from the bank, so it was paid from a bank account. Kept here, so the screen
    /// still works while the payment is being turned into something else (and deleted).
    private let isFromBank: Bool
    /// The bank didn't say who was paid, so you can.
    private let isNameless: Bool

    init(expense: Expense? = nil, amountText: String = "", gap: BalanceGap? = nil, receipts: [ReceiptDraft] = []) {
        self.expense = expense
        self.gap = gap
        _amountText = State(initialValue: expense?.money.editableAmount ?? gap?.amount.editableAmount ?? amountText)
        _receipts = State(initialValue: receipts)
        _receiptUntil = State(initialValue: expense?.receiptUntil)
        _date = State(initialValue: expense?.date ?? gap?.date ?? .now)
        _note = State(initialValue: expense?.note ?? "")
        _memo = State(initialValue: expense?.memo ?? "")
        _shownName = State(initialValue: expense?.title ?? "")
        isNameless = expense?.source == "bank"
            && (expense?.namedByYou == true || MerchantKey.make(expense?.note ?? "").isEmpty)
        _selectedCategory = State(initialValue: expense?.category)
        _parts = State(initialValue: (expense?.sortedParts ?? []).map {
            PartDraft(category: $0.category, amountText: $0.money.editableAmount)
        })
        _also = State(initialValue: expense?.alsoCounted ?? [])
        _subName = State(initialValue: expense?.shownSub ?? "")
        _tripKey = State(initialValue: (expense?.tripKey).flatMap { $0.isEmpty ? nil : $0 })
        let method = expense?.paymentMethod ?? ""
        _paymentMethod = State(initialValue: method == "cash" ? "cash" : "bank")
        isFromBank = expense?.source == "bank"
    }

    private var isEditing: Bool { expense != nil }

    /// Without the categories that were for another period only, unless this payment has them.
    private var choices: [BudgetCategory] {
        let used = [selectedCategory].compactMap { $0 } + parts.compactMap(\.category) + also
        let ids = Set(used.map(\.persistentModelID))
        return categories.filter { $0.fits(date, in: periods) || ids.contains($0.persistentModelID) }
    }

    private var amount: Decimal? { amountText.parsedAmount }
    private var canSave: Bool {
        amount != nil && selectedCategory != nil && readingCount == 0
            && CategoryPartsSection.isValid(total: amount, main: selectedCategory, drafts: parts)
    }

    var body: some View {
        NavigationStack {
            Form {
                if isFromBank {
                    bankDetailsSection
                } else {
                    if !isEditing, !quickPayments.isEmpty, amountText.isEmpty {
                        quickSection
                    }
                    amountSection
                }

                // Category
                Section {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 8)], spacing: 8) {
                        ForEach(choices) { category in
                            categoryChip(category)
                        }
                        newCategoryChip
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text(parts.isEmpty ? "Category" : "Main category")
                }
                extrasSection

                if !isFromBank {
                    manualDetailsSection
                }

                CategoryPartsSection(total: amount, main: selectedCategory, categories: choices,
                                     drafts: $parts, also: $also)

                if let expense, expense.money > 0 {
                    sharedSection(expense)
                }

                ReceiptSection(drafts: $receipts, until: $receiptUntil, amount: amount, isReading: readingCount > 0,
                               onUseTotal: isFromBank ? nil : { amountText = $0.editableAmount },
                               onAdd: { source in
                                   Keyboard.dismiss()
                                   receiptSource = source
                               }, onOpen: { viewing = $0 }, onDivide: { dividing = true })

                if isEditing {
                    Section {
                        if isFromBank {
                            Button {
                                classifying = expense
                            } label: {
                                Label("Not spending? Fixed cost, planned payment, cash…", systemImage: "questionmark.circle")
                            }
                        }
                        Button("Delete payment", role: .destructive) {
                            confirmDelete = true
                        }
                    }
                }
            }
            .navigationTitle(navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .fontWeight(.semibold)
                        .disabled(!canSave)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !isEditing {
                    BottomButton(title: addTitle, isEnabled: canSave) { save() }
                }
            }
            .newCategorySheet(isPresented: $addingCategory) { category in
                selectedCategory = category
            }
            .deletePaymentDialog(Binding(get: { confirmDelete ? expense : nil }, set: { if $0 == nil { confirmDelete = false } }),
                                 onDeleted: { dismiss() })
            .transactionKindActions(for: $classifying, onDone: { dismiss() })
            .ruleOfferDialog($ruleOffer, onDone: { dismiss() })
            .onAppear {
                if !didLoadReceipt {
                    didLoadReceipt = true
                    if let expense {
                        receipts = Receipts.drafts(of: expense)
                    } else if !receipts.isEmpty {
                        fillIn(from: receipts.lines)
                    }
                }
            }
            .receiptSource($receiptSource, limit: Receipts.maxPages - receipts.count) { add($0) }
            .fullScreenCover(item: $viewing) { draft in
                ReceiptViewer(drafts: $receipts, title: receiptTitle, current: draft.id)
            }
            .sheet(isPresented: $dividing) {
                ReceiptItemsView(items: ReceiptText.items(in: receipts.lines), total: amount ?? 0, main: selectedCategory,
                                 categories: choices, onAdd: addPart)
            }
            .task {
                if !isEditing {
                    quickPayments = QuickPayment.suggestions(from: (try? context.fetch(FetchDescriptor<Expense>())) ?? [])
                }
                cashOnHand = CashWallet.currentBalance(context: context)
                if !isEditing, gap == nil {
                    // With a bank connected, bank payments come in by themselves: what you add yourself
                    // is usually cash (when you have cash). Without a bank, it's usually a bank payment.
                    let hasBank = ((try? context.fetch(FetchDescriptor<BankConnection>())) ?? []).contains(where: \.isValid)
                    paymentMethod = hasBank && (cashOnHand ?? 0) > 0 ? "cash" : "bank"
                }
                if selectedCategory == nil {
                    selectedCategory = choices.first { $0.name == lastCategoryName } ?? choices.first
                }
                if !isEditing, gap == nil {
                    // Small delay so the keyboard opens cleanly after the sheet animation.
                    try? await Task.sleep(for: .milliseconds(350))
                    amountFocused = receipts.isEmpty
                }
            }
        }
    }

    private var tripChoices: [TripBudget] {
        let recent = Calendar.current.date(byAdding: .day, value: -60, to: .now) ?? .now
        return trips.filter { $0.key == tripKey || $0.endDate > recent || $0.contains(date) }
    }

    /// What belongs to its day, unless you chose something else.
    private var shownTrip: Binding<String> {
        Binding(get: {
            tripKey ?? trips.first { $0.countsAll && $0.contains(date) }?.key ?? Trips.none
        }, set: { tripKey = $0 })
    }

    /// Subcategory and trip, only when you use them.
    @ViewBuilder
    private var extrasSection: some View {
        let subs = selectedCategory?.subList ?? []
        let choices = tripChoices
        if !subs.isEmpty || !choices.isEmpty {
            Section {
                if !subs.isEmpty {
                    Picker("Subcategory", selection: Binding(get: { subs.contains(subName) ? subName : "" }, set: { subName = $0 })) {
                        Text("None").tag("")
                        ForEach(subs, id: \.self) { Text($0).tag($0) }
                    }
                }
                if !choices.isEmpty {
                    Picker("Trip or project", selection: shownTrip) {
                        Text("None").tag(Trips.none)
                        ForEach(choices) { Text($0.name).tag($0.key) }
                    }
                }
            }
        }
    }

    private func saveExtras(_ target: Expense) {
        let sub = selectedCategory?.subList.contains(subName) == true ? subName : ""
        Subcategories.set(sub, for: target, context: context)
        guard let tripKey else { return }
        // "None" only has to be kept when its date says otherwise.
        let isAutomatic = trips.contains { $0.countsAll && $0.contains(date) }
        target.tripKey = tripKey == Trips.none && !isAutomatic ? "" : tripKey
    }

    /// "Add $12.50 to Groceries": what the button at the bottom does.
    private var addTitle: String {
        guard let amount else { return L("Add payment") }
        guard let selectedCategory else { return L("Add ") + amount.asCurrency }
        return L("Add ") + amount.asCurrency + L(" to ") + selectedCategory.name
    }

    private var navigationTitle: String {
        if isFromBank { return L("Payment") }
        return isEditing ? L("Edit payment") : L("New payment")
    }

    /// Paid for others too? Who paid back is on its own screen.
    private func sharedSection(_ expense: Expense) -> some View {
        Section {
            NavigationLink {
                SplitExpenseView(expense: expense)
            } label: {
                HStack {
                    Label("Shared with others", systemImage: "person.2")
                    Spacer()
                    if let text = expense.sharedText {
                        Text(text).foregroundStyle(.secondary)
                    }
                }
            }
        } footer: {
            if expense.repaidMoney != 0 {
                Text("\(expense.repaidMoney.asCurrency) paid back, so it costs you \(expense.netMoney.asCurrency). That comes off the main category first.")
            } else {
                Text("Paid for a group? Link the money you get back, and only your own part counts.")
            }
        }
    }

    /// Name, amount and date come from the bank and can't be changed here.
    private var bankDetailsSection: some View {
        Section {
            if isNameless {
                HStack(spacing: 12) {
                    fieldIcon("square.and.pencil")
                    TextField("What was it?", text: Binding(
                        get: { note == MerchantKey.namelessTitle ? "" : note },
                        set: { note = $0.isEmpty ? MerchantKey.namelessTitle : $0 }))
                        .submitLabel(.done)
                }
            } else {
                HStack(spacing: 12) {
                    Text("Name")
                    TextField("Name", text: $shownName)
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(.secondary)
                        .submitLabel(.done)
                }
            }
            LabeledContent("Amount", value: amount.map { $0.asCurrency } ?? "")
            if let expense, !expense.originalCurrency.isEmpty {
                LabeledContent("Paid", value: expense.originalMoney.formatted(currency: expense.originalCurrency))
            }
            LabeledContent("Date", value: date.dayTitle)
            if let expense, !expense.accountName.isEmpty {
                LabeledContent("From", value: expense.accountName)
            }
            if !isNameless {
                HStack(spacing: 12) {
                    fieldIcon("square.and.pencil")
                    TextField("Add a note (optional)", text: $memo)
                        .submitLabel(.done)
                }
            }
        } footer: {
            Text(isNameless ? "This bank only gives the amount and the day, not who you paid."
                 : "A name you change counts for every payment to this shop. Your bank calls it \"\(note)\".")
        }
    }

    private var amountSection: some View {
        // Amount
        Section {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(AppFormat.currencySymbol)
                    .font(.system(size: 34, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                TextField(Decimal(0).editableAmount, text: $amountText)
                    .keyboardType(.decimalPad)
                    .font(.system(size: 44, weight: .bold, design: .rounded))
                    .focused($amountFocused)
                    .minimumScaleFactor(0.5)
                if !isEditing, ReceiptSource.best != .photos {
                    Button {
                        Keyboard.dismiss()
                        receiptSource = .best
                    } label: {
                        Image(systemName: "doc.text.viewfinder")
                            .font(.title2)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Scan a receipt")
                }
            }
            .padding(.vertical, 4)
        }
    }

    /// The same payment again: one tap fills everything in.
    private var quickSection: some View {
        Section {
            QuickPaymentRow(items: quickPayments) { item in
                amountText = item.amount.editableAmount
                note = item.note
                selectedCategory = item.category
                paymentMethod = item.isCash ? "cash" : "bank"
                Keyboard.dismiss()
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
        } header: {
            Text("Again")
        }
    }

    /// Adds photos to the receipt, one after the other, and reads them.
    private func add(_ images: [UIImage]) {
        readingCount += 1
        Task {
            var added: [ReceiptDraft] = []
            for image in images where receipts.count < Receipts.maxPages {
                guard let draft = await ReceiptImage.draft(from: image) else { continue }
                withAnimation(.budgetChange) { receipts.append(draft) }
                added.append(draft)
            }
            readingCount -= 1
            if !isEditing { fillIn(from: added.lines) }
        }
    }

    /// What you didn't fill in yourself: the total, the day and the shop.
    private func fillIn(from lines: [String]) {
        if amount == nil, let total = ReceiptText.total(in: lines) {
            amountText = total.editableAmount
            amountFocused = false
            Haptics.success()
        }
        guard gap == nil else { return }
        if Calendar.current.isDateInToday(date), let day = ReceiptText.date(in: lines), !Calendar.current.isDateInToday(day),
           day > Date.now.addingTimeInterval(-60 * 86_400) {
            date = day
        }
        if note.isEmpty, let shop = ReceiptText.shop(in: lines) { note = shop }
    }

    /// Something on the receipt goes to another category.
    private func addPart(_ category: BudgetCategory, _ part: Decimal) {
        parts.removeAll(where: \.isEmpty)
        also.removeAll { $0.persistentModelID == category.persistentModelID }
        if let index = parts.firstIndex(where: { $0.category?.persistentModelID == category.persistentModelID }) {
            parts[index].amountText = ((parts[index].amount ?? 0) + part).editableAmount
        } else {
            parts.append(PartDraft(category: category, amountText: part.editableAmount))
        }
        Haptics.success()
    }

    /// The name of a file you share.
    private var receiptTitle: String {
        let name = isFromBank ? shownName : note
        return (name.isEmpty ? L("Receipt") : name) + " " + date.formatted(.iso8601.year().month().day())
    }

    private func saveReceipt(_ target: Expense) {
        Receipts.save(receipts, to: target, context: context)
        target.receiptUntil = receipts.isEmpty ? nil : receiptUntil
        Receipts.scheduleReminders(context: context)
    }

    /// Note, date and paid with, together: only for expenses you add yourself.
    private var manualDetailsSection: some View {
        Section {
            HStack(spacing: 12) {
                fieldIcon("square.and.pencil")
                TextField("What was it? (optional)", text: $note)
                    .submitLabel(.done)
                    .onSubmit { if canSave { save() } }
            }
            // Date (defaults to today)
            HStack(spacing: 6) {
                fieldIcon("calendar")
                    .padding(.trailing, 6)
                dayChip(L("Today"), daysAgo: 0)
                dayChip(L("Yesterday"), daysAgo: 1)
                Spacer(minLength: 0)
                DatePicker("Date", selection: $date, displayedComponents: .date)
                    .labelsHidden()
            }
            if gap == nil {
                HStack(spacing: 12) {
                    fieldIcon(paymentMethod == "cash" ? "banknote" : "creditcard")
                    Picker("Paid with", selection: $paymentMethod) {
                        Text("Bank").tag("bank")
                        Text("Cash").tag("cash")
                    }
                    .pickerStyle(.segmented)
                }
            }
        } header: {
            Text("Details")
        } footer: {
            if gap != nil {
                Text("Your bank hasn't booked it yet. Once it does, this becomes that payment, with your name and category.")
            } else if paymentMethod == "cash" {
                if let cashOnHand {
                    Text("Comes off your cash (\(cashOnHand.asCurrency) now).")
                } else {
                    Text("Comes off your cash.")
                }
            }
        }
    }

    private func fieldIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .foregroundStyle(.secondary)
            .contentTransition(.symbolEffect(.replace))
            .frame(width: 24)
            .accessibilityHidden(true)
    }

    // MARK: - Parts

    private func categoryChip(_ category: BudgetCategory) -> some View {
        let isSelected = selectedCategory?.persistentModelID == category.persistentModelID
        return Button {
            selectedCategory = category
            Haptics.selection()
        } label: {
            VStack(spacing: 6) {
                CategoryIcon(category: category, size: 40)
                Text(category.name)
                    .font(.caption)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background(isSelected ? category.color.opacity(0.18) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(isSelected ? category.color : Color.clear, lineWidth: 2)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
        .animation(.budgetTap, value: isSelected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var newCategoryChip: some View {
        Button {
            Keyboard.dismiss()
            addingCategory = true
        } label: {
            VStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(.system(size: 18, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .background(Color(uiColor: .secondarySystemFill),
                                in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                Text("New")
                    .font(.caption)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .foregroundStyle(Color.accentColor)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("New category")
    }

    private func dayChip(_ title: String, daysAgo: Int) -> some View {
        let calendar = Calendar.current
        let target = calendar.date(byAdding: .day, value: -daysAgo, to: .now) ?? .now
        let isSelected = calendar.isDate(date, inSameDayAs: target)
        return Button {
            date = target
            Haptics.selection()
        } label: {
            Text(title)
                .font(.footnote.weight(.medium))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .background(isSelected ? Color.accentColor : Color(uiColor: .secondarySystemFill),
                            in: Capsule())
        }
        .buttonStyle(PressableStyle())
        .animation(.budgetTap, value: isSelected)
    }

    // MARK: - Actions

    private func save() {
        guard let amount, let selectedCategory else { return }
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)

        let newParts = parts.compactMap { draft -> (category: BudgetCategory, amount: Decimal)? in
            guard let category = draft.category, let amount = draft.amount else { return nil }
            return (category, amount)
        }

        // Not the ones that are its own category or a part now.
        let taken = Set(([selectedCategory] + newParts.map { $0.category }).map(\.persistentModelID))
        let newAlso = also.filter { !taken.contains($0.persistentModelID) }

        var offer: RuleOffer?
        var trust: ShopTrust.Offer?
        if let expense {
            let wasToCheck = expense.needsReview
            if !newAlso.isEmpty || expense.hasAlso {
                expense.setAlso(newAlso)
            }
            if !newParts.isEmpty || expense.hasParts {
                expense.setParts(newParts, context: context)
            }
            if isFromBank, expense.category?.persistentModelID != selectedCategory.persistentModelID {
                offer = PaymentActions.ruleOffer(for: expense, category: selectedCategory, context: context)
            }
            expense.money = amount
            expense.date = date
            expense.note = trimmedNote
            expense.namedByYou = isNameless
            expense.memo = memo.trimmingCharacters(in: .whitespacesAndNewlines)
            expense.category = selectedCategory
            expense.needsReview = false
            if isFromBank, !isNameless {
                PaymentActions.rename(expense, to: shownName, context: context)
            }
            saveExtras(expense)
            if wasToCheck, offer == nil {
                trust = ShopTrust.offer(after: expense, context: context)
            }
            saveReceipt(expense)
            if !isFromBank {
                expense.paymentMethod = paymentMethod
            }
        } else {
            let newExpense = Expense(amount: amount, date: date, note: trimmedNote, category: nil)
            context.insert(newExpense)
            newExpense.category = selectedCategory
            if !newParts.isEmpty {
                newExpense.setParts(newParts, context: context)
            }
            if !newAlso.isEmpty {
                newExpense.setAlso(newAlso)
            }
            saveReceipt(newExpense)
            newExpense.paymentMethod = paymentMethod
            if let gap { BalanceGaps.shared.assign(gap, to: newExpense) }
            saveExtras(newExpense)
        }
        context.saveOrReport()
        Notifications.checkBudgets(context: context)
        lastCategoryName = selectedCategory.name
        Haptics.success()
        Toast.shared.show(isEditing ? L("Payment saved") : amount.asCurrency + L(" added to ") + selectedCategory.name,
                          icon: isEditing ? "checkmark.circle.fill" : selectedCategory.icon,
                          color: isEditing ? .green : selectedCategory.color)
        if let offer {
            ruleOffer = offer  // closes the screen after you answer
        } else {
            dismiss()
            if let trust {
                // Asked by the whole app, once this screen is gone.
                Task {
                    try? await Task.sleep(for: .milliseconds(700))
                    ShopTrust.shared.offer = trust
                }
            }
        }
    }
}
