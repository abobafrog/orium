import SwiftUI
import VisionKit

struct PairingScanner: UIViewControllerRepresentable {
    var scanned: (String) -> Void
    var failed: () -> Void
    static var supported: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }
    func makeCoordinator() -> Coordinator { Coordinator(scanned: scanned, failed: failed) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], qualityLevel: .balanced, recognizesMultipleItems: false, isGuidanceEnabled: true, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        do { try scanner.startScanning() } catch { DispatchQueue.main.async { failed() } }
        return scanner
    }
    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}
    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) { controller.stopScanning(); controller.delegate = nil }
    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var scanned: (String) -> Void
        var done = false
        var failed: () -> Void
        init(scanned: @escaping (String) -> Void, failed: @escaping () -> Void) { self.scanned = scanned; self.failed = failed }
        func dataScanner(_ scanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) { scanner.stopScanning(); failed() }
        func dataScanner(_ scanner: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            guard !done else { return }
            for item in addedItems {
                if case .barcode(let barcode) = item, let payload = barcode.payloadStringValue, payload.hasPrefix(PairingInvitation.prefix) {
                    done = true; scanner.stopScanning(); scanned(payload); return
                }
            }
        }
    }
}
