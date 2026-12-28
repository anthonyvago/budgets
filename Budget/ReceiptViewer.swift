import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A receipt over the whole screen: pinch or double-tap to zoom in, swipe to the next page, and
/// turn, crop, improve, share or remove a page.
struct ReceiptViewer: View {
    @Binding var drafts: [ReceiptDraft]
    /// For the name of a file you share.
    let title: String
    /// The page you're looking at.
    @State var current: String

    @Environment(\.dismiss) private var dismiss
    /// How it was before each change, since you opened this screen.
    @State private var history: [[ReceiptDraft]] = []
    @State private var isWorking = false
    @State private var cropping: ReceiptDraft?
    @State private var showingText = false
    @State private var confirmDelete = false

    private var index: Int? { drafts.firstIndex { $0.id == current } }
    private var page: ReceiptDraft? { index.map { drafts[$0] } }

    var body: some View {
        NavigationStack {
            TabView(selection: $current) {
                ForEach(drafts) { draft in
                    ZoomableImage(data: draft.image)
                        .ignoresSafeArea(edges: .horizontal)
                        .tag(draft.id)
                        .accessibilityLabel("Receipt")
                }
            }
            .tabViewStyle(.page(indexDisplayMode: drafts.count > 1 ? .always : .never))
            .background(Color.black.ignoresSafeArea())
            .overlay {
                if isWorking {
                    ProgressView()
                        .controlSize(.large)
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { tools }
            .navigationTitle(drafts.count > 1 ? L("\((index ?? 0) + 1) of \(drafts.count)") : L("Receipt"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { menu }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .toolbarBackground(.visible, for: .navigationBar)
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(isWorking)
        .fullScreenCover(item: $cropping) { draft in
            ReceiptCropView(draft: draft) { corners in change(.crop(corners)) }
        }
        .sheet(isPresented: $showingText) {
            ReceiptTextView(text: page?.text ?? "")
        }
        .confirmationDialog("Remove this page?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { remove() }
            Button("Cancel", role: .cancel) {}
        }
    }

    // MARK: Buttons

    private var tools: some View {
        HStack(spacing: 0) {
            tool("Rotate", "rotate.right") { change(.rotate) }
            tool("Crop", "crop") { cropping = page }
            tool("Sharper", "wand.and.stars") { change(.enhance) }
            if let page {
                ShareLink(item: ReceiptPhotoFile(name: title, data: page.image),
                          preview: SharePreview(title, image: Image(systemName: "doc.text.image"))) {
                    toolLabel("Share", "square.and.arrow.up")
                }
            }
            tool("Remove", "trash") { confirmDelete = true }
        }
        .disabled(isWorking || page == nil)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .background(.bar)
    }

    private func tool(_ title: LocalizedStringKey, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { toolLabel(title, icon) }
    }

    private func toolLabel(_ title: LocalizedStringKey, _ icon: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: icon)
                .font(.title3)
                .frame(height: 24)
            Text(title)
                .font(.caption2)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    private var menu: some View {
        Menu {
            Button("Undo", systemImage: "arrow.uturn.backward") { undo() }
                .disabled(history.isEmpty)
            if let page, !page.text.isEmpty {
                Button("Show the text", systemImage: "text.viewfinder") { showingText = true }
            }
            if drafts.count > 1 {
                ShareLink(item: ReceiptPDFFile(name: title, pages: drafts.map(\.image)),
                          preview: SharePreview(title, image: Image(systemName: "doc.richtext"))) {
                    Label("Share all pages as PDF", systemImage: "doc.richtext")
                }
                Divider()
                Button("Move forward", systemImage: "arrow.left") { move(-1) }
                    .disabled(index == 0)
                Button("Move back", systemImage: "arrow.right") { move(1) }
                    .disabled(index == drafts.count - 1)
            } else if let page {
                ShareLink(item: ReceiptPDFFile(name: title, pages: [page.image]),
                          preview: SharePreview(title, image: Image(systemName: "doc.richtext"))) {
                    Label("Share as PDF", systemImage: "doc.richtext")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("More")
        .disabled(isWorking)
    }

    // MARK: Changing it

    private func change(_ edit: ReceiptImage.Edit) {
        guard let page, !isWorking else { return }
        isWorking = true
        Task {
            let result = await ReceiptImage.edit(page, edit)
            isWorking = false
            guard let result, let index = drafts.firstIndex(where: { $0.id == page.id }) else {
                Toast.shared.show(L("That didn't work with this picture"), icon: "exclamationmark.triangle.fill", color: .orange)
                return
            }
            history.append(drafts)
            drafts[index] = result
            current = result.id
            Haptics.success()
        }
    }

    private func undo() {
        guard let last = history.popLast() else { return }
        let place = index ?? 0
        drafts = last
        if !drafts.contains(where: { $0.id == current }) {
            current = drafts[min(place, drafts.count - 1)].id
        }
    }

    private func move(_ step: Int) {
        guard let index, drafts.indices.contains(index + step) else { return }
        history.append(drafts)
        drafts.swapAt(index, index + step)
        Haptics.selection()
    }

    private func remove() {
        guard let index else { return }
        history.append(drafts)
        drafts.remove(at: index)
        if drafts.isEmpty {
            dismiss()
        } else {
            current = drafts[min(index, drafts.count - 1)].id
        }
    }
}

/// The receipt of a payment that isn't open: what you change is stored when you close it.
struct SavedReceiptViewer: View {
    let expense: Expense

    @Environment(\.modelContext) private var context
    @State private var drafts: [ReceiptDraft]
    private let original: [ReceiptDraft]

    init(expense: Expense) {
        self.expense = expense
        original = Receipts.drafts(of: expense)
        _drafts = State(initialValue: original)
    }

    var body: some View {
        ReceiptViewer(drafts: $drafts, title: expense.title, current: original.first?.id ?? "")
            .onDisappear {
                guard drafts != original, expense.modelContext != nil else { return }
                Receipts.save(drafts, to: expense, context: context)
                context.saveOrReport()
            }
    }
}

/// What's read from the receipt, to select and copy.
struct ReceiptTextView: View {
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle("Text on the receipt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Copy") {
                        UIPasteboard.general.string = text
                        Haptics.success()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

// MARK: - Zooming

/// Pinch to zoom, double-tap to zoom in there and out again, and drag to look around.
struct ZoomableImage: UIViewRepresentable {
    let data: Data

    func makeUIView(context: Context) -> ZoomView { ZoomView() }

    func updateUIView(_ view: ZoomView, context: Context) { view.show(data) }
}

final class ZoomView: UIScrollView, UIScrollViewDelegate {
    private let imageView = UIImageView()
    private var shown: Data?
    private var fittedSize = CGSize.zero

    init() {
        super.init(frame: .zero)
        delegate = self
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .fast
        backgroundColor = .clear
        addSubview(imageView)
        let tap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped))
        tap.numberOfTapsRequired = 2
        addGestureRecognizer(tap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Not used") }

    func show(_ data: Data) {
        guard data != shown else { return }
        shown = data
        let image = UIImage(data: data)
        zoomScale = 1
        imageView.image = image
        imageView.frame = CGRect(origin: .zero, size: image?.size ?? .zero)
        contentSize = imageView.frame.size
        fittedSize = .zero
        setNeedsLayout()
    }

    /// The scale at which the whole picture fits.
    static func fit(_ image: CGSize, in view: CGSize) -> CGFloat {
        guard image.width > 0, image.height > 0, view.width > 0, view.height > 0 else { return 1 }
        return min(view.width / image.width, view.height / image.height)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != fittedSize, let image = imageView.image, bounds.width > 0 {
            fittedSize = bounds.size
            let fit = Self.fit(image.size, in: bounds.size)
            minimumZoomScale = fit
            // Far enough for the small print, also of a long receipt.
            maximumZoomScale = max(fit * 8, 2)
            zoomScale = fit
        }
        center()
    }

    /// In the middle while it's smaller than the screen.
    private func center() {
        let x = max(0, (bounds.width - contentSize.width) / 2), y = max(0, (bounds.height - contentSize.height) / 2)
        let inset = UIEdgeInsets(top: y, left: x, bottom: y, right: x)
        if contentInset != inset { contentInset = inset }
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { center() }

    @objc private func doubleTapped(_ tap: UITapGestureRecognizer) {
        guard let image = imageView.image else { return }
        if zoomScale > minimumZoomScale * 1.05 {
            setZoomScale(minimumZoomScale, animated: true)
            return
        }
        // A long receipt becomes as wide as the screen, anything else three times as large.
        let wide = bounds.width / max(image.size.width, 1)
        let scale = min(max(wide, minimumZoomScale * 3), maximumZoomScale)
        let point = tap.location(in: imageView)
        let size = CGSize(width: bounds.width / scale, height: bounds.height / scale)
        zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2, width: size.width, height: size.height),
             animated: true)
    }
}

// MARK: - Cropping

/// Drag the corners to the corners of the paper: it's cut out and made straight.
struct ReceiptCropView: View {
    let draft: ReceiptDraft
    let onCrop: (ReceiptCorners) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var corners = ReceiptCorners.whole

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                if let image = UIImage(data: draft.image) {
                    let area = Self.area(of: image.size, in: geometry.size)
                    ZStack(alignment: .topLeading) {
                        Image(uiImage: image)
                            .resizable()
                            .frame(width: area.width, height: area.height)
                            .offset(x: area.minX, y: area.minY)
                        frame(in: area)
                        ForEach(0..<ReceiptCorners.all.count, id: \.self) { index in
                            handle(ReceiptCorners.all[index], in: area)
                        }
                    }
                    .coordinateSpace(name: "crop")
                }
            }
            .padding(20)
            .background(Color.black.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                Text("Drag the corners to the corners of the receipt.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 8)
            }
            .navigationTitle("Crop")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Crop") {
                        dismiss()
                        onCrop(corners)
                    }
                    .fontWeight(.semibold)
                    .disabled(corners == .whole)
                }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            // Usually already right.
            if let found = await ReceiptImage.paper(in: draft.image), corners == .whole {
                withAnimation(.budgetChange) { corners = found }
            }
        }
    }

    /// Where the picture is on the screen.
    static func area(of image: CGSize, in size: CGSize) -> CGRect {
        let scale = ZoomView.fit(image, in: size)
        let shown = CGSize(width: image.width * scale, height: image.height * scale)
        return CGRect(x: (size.width - shown.width) / 2, y: (size.height - shown.height) / 2,
                      width: shown.width, height: shown.height)
    }

    private func position(_ corner: CGPoint, in area: CGRect) -> CGPoint {
        CGPoint(x: area.minX + corner.x * area.width, y: area.minY + corner.y * area.height)
    }

    private func outline(in area: CGRect) -> Path {
        Path { path in
            path.addLines(ReceiptCorners.all.map { position(corners[keyPath: $0], in: area) })
            path.closeSubpath()
        }
    }

    private func frame(in area: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            // What's cut off is darker.
            Path { path in
                path.addRect(area)
                path.addPath(outline(in: area))
            }
            .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
            outline(in: area)
                .stroke(Color.accentColor, lineWidth: 2)
        }
        .allowsHitTesting(false)
    }

    private func handle(_ corner: WritableKeyPath<ReceiptCorners, CGPoint>, in area: CGRect) -> some View {
        Circle()
            .fill(Color.white)
            .frame(width: 22, height: 22)
            .overlay(Circle().stroke(Color.accentColor, lineWidth: 3))
            .frame(width: 48, height: 48)
            .contentShape(Circle())
            .position(position(corners[keyPath: corner], in: area))
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("crop"))
                    .onChanged { value in
                        corners.move(corner, to: CGPoint(x: (value.location.x - area.minX) / max(area.width, 1),
                                                         y: (value.location.y - area.minY) / max(area.height, 1)))
                    }
            )
    }
}

// MARK: - Sharing

private func receiptFile(_ name: String, _ kind: String, _ data: Data) throws -> SentTransferredFile {
    let clean = name.components(separatedBy: CharacterSet(charactersIn: "/\\:?*\"<>|\n")).joined(separator: " ")
        .trimmingCharacters(in: .whitespaces)
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent((clean.isEmpty ? "Receipt" : String(clean.prefix(60))) + "." + kind)
    try data.write(to: url)
    return SentTransferredFile(url)
}

struct ReceiptPhotoFile: Transferable {
    let name: String
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .jpeg) { try receiptFile($0.name, "jpg", $0.data) }
    }
}

struct ReceiptPDFFile: Transferable {
    let name: String
    let pages: [Data]

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .pdf) { try receiptFile($0.name, "pdf", ReceiptImage.pdf(of: $0.pages)) }
    }
}
