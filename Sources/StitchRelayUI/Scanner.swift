#if os(iOS) && !targetEnvironment(macCatalyst)
import SwiftUI
import VisionKit
import AVFoundation

/// Present in a sheet. The caller dismisses the sheet on success or cancellation.
public struct RelayScannerView: View {
    @State private var authorized = false
    @State private var failure: String?
    @State private var finished = false
    private let completion: (String?) -> Void

    public init(completion: @escaping (String?) -> Void) { self.completion = completion }

    public var body: some View {
        NavigationStack {
            Group {
                if let failure {
                    VStack(spacing: 16) {
                        Image(systemName: "camera.fill").font(.largeTitle)
                        Text(failure)
                        Button("Return to link entry") { finish(nil) }
                    }.multilineTextAlignment(.center).padding()
                } else if authorized {
                    Camera { result in
                        if let result { finish(result) }
                        else { failure = "Scanning stopped. Try again or paste the invitation." }
                    }
                } else { ProgressView("Preparing camera") }
            }
            .navigationTitle("Scan QR code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { finish(nil) } }
            }
            .task {
                guard DataScannerViewController.isSupported,
                      let description = Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") as? String,
                      !description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    failure = "Camera scanning is unavailable. Paste the invitation instead."
                    return
                }
                guard await AVCaptureDevice.requestAccess(for: .video),
                      DataScannerViewController.isAvailable else {
                    failure = "Enable camera access in Settings or paste the invitation."
                    return
                }
                if !Task.isCancelled { authorized = true }
            }
        }
    }

    private func finish(_ result: String?) {
        guard !finished else { return }
        finished = true
        completion(result)
    }
}

private struct Camera: UIViewControllerRepresentable {
    let completion: (String?) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(completion) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])])
        let coordinator = context.coordinator
        scanner.delegate = coordinator
        Task { @MainActor in
            guard coordinator.callback != nil else { return }
            do { try scanner.startScanning() } catch { coordinator.finish(nil) }
        }
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        coordinator.callback = nil
        scanner.stopScanning()
    }

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var callback: ((String?) -> Void)?
        init(_ callback: @escaping (String?) -> Void) { self.callback = callback }

        func finish(_ result: String?) {
            let receive = callback
            callback = nil
            receive?(result)
        }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let item) in items {
                if let value = item.payloadStringValue {
                    scanner.stopScanning()
                    finish(value)
                    return
                }
            }
        }

        func dataScanner(_ scanner: DataScannerViewController,
                         becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            finish(nil)
        }
    }
}
#endif
