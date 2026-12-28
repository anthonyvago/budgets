import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import VisionKit

/// Where a receipt comes from.
enum ReceiptSource: String, Identifiable {
    case scan, camera, photos, files, paste

    var id: String { rawValue }

    /// The scanner finds the edges and makes it straight; it takes several pages in a row.
    @MainActor static var canScan: Bool { VNDocumentCameraViewController.isSupported }
    @MainActor static var hasCamera: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    /// What the scan button uses.
    @MainActor static var best: ReceiptSource { canScan ? .scan : hasCamera ? .camera : .photos }
}

/// The choices in a menu.
struct ReceiptSourceButtons: View {
    let choose: (ReceiptSource) -> Void

    var body: some View {
        if ReceiptSource.canScan {
            Button("Scan", systemImage: "doc.viewfinder") { choose(.scan) }
        }
        if ReceiptSource.hasCamera {
            Button("Take photo", systemImage: "camera") { choose(.camera) }
        }
        Button("Choose photos", systemImage: "photo.on.rectangle") { choose(.photos) }
        Button("File or PDF", systemImage: "folder") { choose(.files) }
        Button("Paste", systemImage: "doc.on.clipboard") { choose(.paste) }
    }
}

extension View {
    /// Shows the scanner, camera, photos or files, and gives back what you chose.
    func receiptSource(_ source: Binding<ReceiptSource?>, limit: Int = Receipts.maxPages,
                       onImages: @escaping ([UIImage]) -> Void) -> some View {
        modifier(ReceiptSourcePicker(source: source, limit: limit, onImages: onImages))
    }
}

private struct ReceiptSourcePicker: ViewModifier {
    @Binding var source: ReceiptSource?
    let limit: Int
    let onImages: ([UIImage]) -> Void

    @State private var photos: [PhotosPickerItem] = []

    private func isShown(_ wanted: [ReceiptSource]) -> Binding<Bool> {
        Binding(get: { source.map(wanted.contains) ?? false },
                set: { if !$0, source.map(wanted.contains) == true { source = nil } })
    }

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: isShown([.scan, .camera])) {
                Group {
                    if source == .camera {
                        CameraPicker(onImage: { finish([$0]) }, onFinish: { source = nil })
                    } else {
                        DocumentScanner(onImages: finish, onFinish: { source = nil })
                    }
                }
                .ignoresSafeArea()
            }
            .photosPicker(isPresented: isShown([.photos]), selection: $photos, maxSelectionCount: max(limit, 1),
                          selectionBehavior: .ordered, matching: .images)
            .onChange(of: photos) { _, items in
                guard !items.isEmpty else { return }
                photos = []
                Task {
                    var images: [UIImage] = []
                    for item in items {
                        if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                            images.append(image)
                        }
                    }
                    finish(images)
                }
            }
            .fileImporter(isPresented: isShown([.files]), allowedContentTypes: [.image, .pdf],
                          allowsMultipleSelection: true) { result in
                guard case .success(let urls) = result else { return }
                finish(urls.flatMap { url -> [UIImage] in
                    let accessing = url.startAccessingSecurityScopedResource()
                    defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                    return ReceiptImage.images(in: url)
                })
            }
            .onChange(of: source) { _, new in
                guard new == .paste else { return }
                source = nil
                let board = UIPasteboard.general
                var images = board.images ?? []
                if images.isEmpty, let pdf = board.data(forPasteboardType: UTType.pdf.identifier) {
                    images = ReceiptImage.images(in: pdf)
                }
                finish(images, problem: L("There's no picture to paste. Copy one first."))
            }
    }

    private func finish(_ images: [UIImage]) {
        finish(images, problem: L("Budget can't read this file"))
    }

    private func finish(_ images: [UIImage], problem: String) {
        if images.isEmpty {
            Toast.shared.show(problem, icon: "exclamationmark.triangle.fill", color: .orange)
        } else {
            onImages(Array(images.prefix(max(limit, 1))))
        }
    }
}

/// Apple's document scanner.
private struct DocumentScanner: UIViewControllerRepresentable {
    let onImages: ([UIImage]) -> Void
    let onFinish: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onImages: onImages, onFinish: onFinish) }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let scanner = VNDocumentCameraViewController()
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        let onImages: ([UIImage]) -> Void
        let onFinish: () -> Void

        init(onImages: @escaping ([UIImage]) -> Void, onFinish: @escaping () -> Void) {
            self.onImages = onImages
            self.onFinish = onFinish
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController,
                                          didFinishWith scan: VNDocumentCameraScan) {
            let images = (0..<scan.pageCount).map { scan.imageOfPage(at: $0) }
            if !images.isEmpty { onImages(images) }
            onFinish()
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) { onFinish() }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            onFinish()
        }
    }
}
