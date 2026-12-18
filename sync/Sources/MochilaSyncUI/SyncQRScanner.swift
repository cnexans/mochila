#if os(iOS)
import AVFoundation
import SwiftUI
import VisionKit

/// The camera QR scanner of the iPad (VisionKit DataScanner). Falls back to a message when the device or the
/// simulator cannot scan (no camera, camera access denied). On first use it asks for camera access, then checks
/// availability again (DataScanner reports unavailable while access is undecided).
struct SyncQRScanner: View {
    let onScan: (String) -> Void
    @State private var available = SyncQRScanner.canScan

    private static var canScan: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

    var body: some View {
        content.task {
            if AVCaptureDevice.authorizationStatus(for: .video) == .notDetermined {
                _ = await AVCaptureDevice.requestAccess(for: .video)
            }
            available = Self.canScan
        }
    }

    @ViewBuilder private var content: some View {
        if available {
            ScannerRepresentable(onScan: onScan)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .accessibilityLabel("Cámara para escanear el código QR")
        } else {
            VStack(spacing: 10) {
                Image(systemName: "camera.metering.unknown").font(.largeTitle).foregroundStyle(.secondary)
                Text(DataScannerViewController.isSupported
                     ? "Permití el acceso a la cámara en Ajustes para escanear el código."
                     : "Este dispositivo no puede escanear códigos QR.")
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.secondary.opacity(0.1)))
        }
    }
}

private struct ScannerRepresentable: UIViewControllerRepresentable {
    let onScan: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onScan: onScan) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let vc = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                           qualityLevel: .balanced, isHighlightingEnabled: true)
        vc.delegate = context.coordinator
        try? vc.startScanning()
        return vc
    }

    func updateUIViewController(_ vc: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ vc: DataScannerViewController, coordinator: Coordinator) {
        vc.stopScanning()
    }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onScan: (String) -> Void
        private var done = false
        init(onScan: @escaping (String) -> Void) { self.onScan = onScan }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            guard !done else { return }
            for case .barcode(let code) in items {
                guard let text = code.payloadStringValue else { continue }
                done = true
                scanner.stopScanning()
                onScan(text)
                return
            }
        }
    }
}
#endif
