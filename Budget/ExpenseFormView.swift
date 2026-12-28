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
    /// What a receipt filled in for you.
    @State private var filledIn: [String]?
    /// You chose the category yourself, so a receipt doesn't change it.
    @State private var didChooseCategory = false
    /// You chose cash or bank yourself.
    @State private var didChooseMethod = false
    /// Chosen by you or read from the receipt.
    @State private var didSetMethod = false
    @State private var hasBank = false
    /// Your accounts, to recognise them on a receipt.
    @State private var known = ReceiptBank.Known()
    /// The payment a new receipt belongs to: it was in the app already.
    @State private var matched: Expense?
    /// Payments it could be, when it isn't sure.
    @State private var possible: [Expense] = []
    /// You said it's another payment.
    @State private var isOther: Bool
    /// Back to a new payment, when Budget found the wrong one.
    private let onOther: (() -> Void)?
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

    init(expense: Expense? = nil, amountText: String = "", gap: BalanceGap? = nil, receipts: [ReceiptDraft] = [],
         findsPayment: Bool = true, onOther: (() -> Void)? = nil) {
        self.onOther = onOther
        _isOther = State(initialValue: !findsPayment)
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
            PartDraft(category: $0.category, amountText: $0.money.editableAmount,
                      items: Set($0.receiptItems.split(separator: "\n").map(String.init)))
        })
        _also = State(initialValue: expense?.alsoCounted ?? [])
        _subName = State(initialValue: expense?.shownSub ?? "")
        _tripKey = State(initialValue: (expense?.tripKey).flatMap { $0.isEmpty ? nil : $0 })
        let method = expense?.paymentMethod ?? ""
        _paymentMethod = State(initialValue: method == "cash" ? "cash" : "bank")
        isFromBank = expense?.source == "bank"
    }

    private var isEditing: Bool { expense != nil }
    /// One you add yourself, from nothing.
    private var isNew: Bool { !isEditing && gap == nil }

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
        if let matched {
            ExpenseFormView(expense: matched, receipts: receipts, onOther: {
                withAnimation(.budgetChange) {
                    isOther = true
                    self.matched = nil
                }
            })
        } else {
            form
        }
    }

    private var form: some View {
        NavigationStack {
            Form {
                if onOther != nil { matchedSection }
                if isFromBank {
                    bankDetailsSection
                } else {
                    if isNew {
                        methodSection
                        receiptSection
                        if !possible.isEmpty, !receipts.isEmpty { possibleSection }
                    }
                    amountSection
                    if !isEditing, !quickPayments.isEmpty, amountText.isEmpty {
                        quickSection
                    }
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

                if !isNew { receiptSection }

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
                    known = ReceiptBank.known(context: context)
                    if let expense {
                        receipts = Receipts.drafts(of: expense) + receipts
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
                ReceiptItemsView(items: receipts.items, total: amount ?? 0, main: selectedCategory, categories: choices,
                                 drafts: parts, onDone: divide)
            }
            .task {
                if !isEditing {
                    quickPayments = QuickPayment.suggestions(from: (try? context.fetch(FetchDescriptor<Expense>())) ?? [])
                }
                cashOnHand = CashWallet.currentBalance(context: context)
                if !isEditing, gap == nil {
                    // With a bank connected, bank payments come in by themselves: what you add yourself
                    // is usually cash (when you have cash). Without a bank, it's usually a bank payment.
                    hasBank = ((try? context.fetch(FetchDescriptor<BankConnection>())) ?? []).contains(where: \.isValid)
                    if !didSetMethod {
                        paymentMethod = hasBank && (cashOnHand ?? 0) > 0 ? "cash" : "bank"
                    }
                }
                if selectedCategory == nil {
                    selectedCategory = choices.first { $0.name == lastCategoryName } ?? choices.first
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
            }
            .padding(.vertical, 4)
        } header: {
            if isNew {
                Text(receipts.isEmpty ? "Or fill it in yourself" : "Amount")
            }
        }
    }

    /// Cash or bank: the first thing to say about a payment you add yourself.
    private var methodSection: some View {
        Section {
            methodPicker
        } header: {
            Text("How did you pay?")
        } footer: {
            if paymentMethod == "cash" {
                cashText
            } else if hasBank {
                Text("Your bank sends this payment by itself. If you add it now, the bank's payment takes its place later and keeps your category and receipt.")
            }
        }
    }

    private var methodPicker: some View {
        Picker("Paid with", selection: Binding(get: { paymentMethod }, set: { new in
            paymentMethod = new
            didChooseMethod = true
            didSetMethod = true
        })) {
            Text("Cash").tag("cash")
            Text("Bank").tag("bank")
        }
        .pickerStyle(.segmented)
    }

    private var cashText: Text {
        if let cashOnHand { return Text("Comes off your cash (\(cashOnHand.asCurrency) now).") }
        return Text("Comes off your cash.")
    }

    private var receiptSection: some View {
        ReceiptSection(drafts: $receipts, until: $receiptUntil, amount: amount, isReading: readingCount > 0,
                       isProminent: isNew, filledIn: filledIn, productsText: productsText,
                       check: bankCheck, onFixMethod: {
                           withAnimation(.budgetChange) { paymentMethod = paymentMethod == "cash" ? "bank" : "cash" }
                           didSetMethod = true
                           Haptics.selection()
                       },
                       onUseTotal: isFromBank ? nil : { amountText = $0.editableAmount },
                       onAdd: { source in
                           Keyboard.dismiss()
                           receiptSource = source
                       }, onOpen: { viewing = $0 }, onDivide: { dividing = true })
    }

    /// Whether your bank has it too.
    private var bankCheck: ReceiptBank.Check? {
        guard !receipts.isEmpty, gap == nil else { return nil }
        let subject = ReceiptBank.Subject(lines: receipts.lines, amount: amount, date: date, isCash: paymentMethod == "cash",
                                          isFromBank: isFromBank && expense?.isFromGap != true,
                                          accountName: expense?.accountName ?? "", createdAt: expense?.createdAt)
        return ReceiptBank.check(subject, known: known, sent: BankReport.shared.lines, lastSync: BankSync.lastSync)
    }

    /// The receipt you scanned is of a payment that was there already.
    private var matchedSection: some View {
        Section {
            Label("This payment was already in Budget. The receipt goes with it.", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Button("No, it's another payment") { onOther?() }
        }
    }

    private var possibleSection: some View {
        Section {
            ForEach(possible) { expense in
                Button {
                    withAnimation(.budgetChange) { matched = expense }
                } label: {
                    ExpenseRow(expense: expense, showDate: true)
                }
                .buttonStyle(.plain)
            }
        } header: {
            Text("Is it one of these?")
        } footer: {
            Text("They cost the same. Tap one to add the receipt to it, so it isn't counted twice.")
        }
    }

    /// Looks for the payment of this receipt, so it isn't added twice.
    private func findPayment() {
        guard isNew, !isOther, let amount else { return }
        let lines = receipts.lines
        let expenses = (try? context.fetch(FetchDescriptor<Expense>())) ?? []
        if let match = Receipts.match(total: amount, lines: lines, in: expenses, known: known) {
            withAnimation(.budgetChange) { matched = match }
        } else {
            let found = Receipts.matches(total: amount, date: ReceiptText.date(in: lines) ?? date, text: lines.joined(separator: " "),
                                         in: expenses, payment: ReceiptPayment(lines: lines), known: known)
            withAnimation(.budgetChange) { possible = Array(found.prefix(3)) }
        }
    }

    /// "8, all in Groceries" or "8, in 3 categories".
    private var productsText: String {
        let count = receipts.items.count
        let others = parts.filter { !$0.items.isEmpty }.count
        if others > 0 { return L("\(count), in \(others + 1) categories") }
        return selectedCategory.map { L("\(count), all in \($0.name)") } ?? String(count)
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
            if !isEditing, !added.isEmpty { fillIn(from: added.lines) }
        }
    }

    /// What you didn't fill in yourself: the total, the day and the shop.
    private func fillIn(from lines: [String]) {
        var found: [String] = []
        defer {
            // A second page can add to it, but doesn't take it back.
            withAnimation(.budgetChange) {
                filledIn = (filledIn ?? []) + found.filter { filledIn?.contains($0) != true }
            }
            if !found.isEmpty { Haptics.success() }
        }
        if amount == nil, let total = ReceiptText.total(in: lines) {
            amountText = total.editableAmount
            amountFocused = false
            found.append(L("the amount"))
        }
        guard gap == nil else { return }
        let payment = ReceiptPayment(lines: receipts.lines)
        let isCard = payment.method == .card || known.account(of: payment) != nil
        if !didChooseMethod, isCard || payment.method == .cash {
            paymentMethod = isCard ? "bank" : "cash"
            didSetMethod = true
            found.append(L("how you paid"))
        }
        if note.isEmpty, let shop = ReceiptText.shop(in: lines) {
            note = shop
            found.append(L("the shop"))
            if !didChooseCategory, let category = usualCategory(for: shop) { selectedCategory = category }
        }
        if Calendar.current.isDateInToday(date), let day = ReceiptText.date(in: lines), !Calendar.current.isDateInToday(day),
           day > Date.now.addingTimeInterval(-60 * 86_400) {
            date = day
            found.append(L("the day"))
        }
        let products = receipts.items.count
        if products > 0 { found.append(products == 1 ? L("1 product") : L("\(products) products")) }
        findPayment()
    }

    /// The category you use for this shop, or what kind of shop it is.
    private func usualCategory(for shop: String) -> BudgetCategory? {
        let key = MerchantKey.make(shop)
        let earlier = ((try? context.fetch(FetchDescriptor<Expense>(sortBy: [SortDescriptor(\.date, order: .reverse)]))) ?? [])
            .first { !$0.needsReview && $0.category != nil && !key.isEmpty && MerchantKey.make($0.note) == key }?.category
        let rules = (try? context.fetch(FetchDescriptor<CategoryRule>())) ?? []
        let found = earlier ?? AutoCategory.suggest(for: shop, amount: amount, in: choices, rules: rules)
        return found.flatMap { category in choices.first { $0 === category } }
    }

    /// The categories you chose for the products on the receipt.
    private func divide(_ main: BudgetCategory, _ drafts: [PartDraft]) {
        withAnimation(.budgetChange) {
            selectedCategory = main
            didChooseCategory = true
            parts = drafts
            let taken = Set(([main] + drafts.compactMap(\.category)).map(\.persistentModelID))
            also.removeAll { taken.contains($0.persistentModelID) }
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
            if isEditing {
                HStack(spacing: 12) {
                    fieldIcon(paymentMethod == "cash" ? "banknote" : "creditcard")
                    methodPicker
                }
            }
        } header: {
            Text("Details")
        } footer: {
            if gap != nil {
                Text("Your bank hasn't booked it yet. Once it does, this becomes that payment, with your name and category.")
            } else if isEditing, paymentMethod == "cash" {
                cashText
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
            didChooseCategory = true
            // Products you gave this category are in the main one now.
            parts.removeAll { $0.category === category && !$0.items.isEmpty }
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

        let filled = parts.filter { $0.category != nil && $0.amount != nil }
        let newParts = filled.compactMap { draft -> (category: BudgetCategory, amount: Decimal)? in
            guard let category = draft.category, let amount = draft.amount else { return nil }
            return (category, amount)
        }
        let products = filled.map { $0.items.sorted().joined(separator: "\n") }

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
                expense.setParts(newParts, receiptItems: products, context: context)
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
                newExpense.setParts(newParts, receiptItems: products, context: context)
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
            if !isEditing, paymentMethod == "bank", !receipts.isEmpty, !known.names.isEmpty {
                // Maybe your bank has it already.
                Task { _ = await BankSync.syncIfNeeded(context: context) }
            }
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
