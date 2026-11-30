import AVFoundation
import SwiftUI
import VisionKit

/// Scans another person's RescueMate code with the system scanner. Explains the camera first, and falls
/// back to entering the details by hand when the camera is off or this iPhone can't scan.
struct CodeScannerSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    /// Called with a validated code, just before the sheet closes itself.
    let onScan: (ContactCode) -> Void
    let onEnterByHand: () -> Void

    private enum Stage { case explain, scanning, denied, unavailable }
    @State private var stage: Stage = .explain
    @State private var scanError: String?
    @State private var accepted = false

    var body: some View {
        NavigationStack {
            Group {
                if stage == .scanning {
                    scanner
                } else {
                    ScreenScaffold(title: "Scan their code") {
                        message
                    } bottomBar: {
                        actions
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
            }
        }
        .presentationBackground(Color.rm.ink)
    }

    private var message: some View {
        Text(messageText)
            .textStyle(.callout)
            .foregroundStyle(Color.rm.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var messageText: String {
        switch stage {
        case .explain, .scanning:
            "Ask them to open Circle in RescueMate and tap Share my code. Scan it to add them and, "
                + "if they're signed in, send them your alerts in the app too."
        case .denied:
            "Camera access is off for RescueMate. Turn it on in Settings, or enter their details yourself."
        case .unavailable:
            "This iPhone can't scan codes right now. Enter their details yourself instead."
        }
    }

    @ViewBuilder private var actions: some View {
        switch stage {
        case .explain, .scanning:
            PrimaryButton("Use the camera", systemImage: "camera.viewfinder") { Task { await start() } }
        case .denied:
            SecondaryButton("Open Settings", systemImage: "gear") {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }
        case .unavailable:
            EmptyView()
        }
        QuietButton("Enter their details", systemImage: "keyboard") {
            onEnterByHand()
            dismiss()
        }
    }

    private var scanner: some View {
        DataScanner { text in
            readCode(text)
        }
        .ignoresSafeArea()
        .overlay(alignment: .bottom) {
            Text(scanError ?? "Point the camera at their code.")
                .textStyle(.callout)
                .foregroundStyle(scanError != nil ? Color.rm.amber : Color.rm.textPrimary)
                .multilineTextAlignment(.center)
                .padding(Spacing.l)
                .frame(maxWidth: .infinity)
                // A rejected code rings the edge amber as well as saying why (DESIGN.md §4).
                .glassSurface(cornerRadius: Radius.card, edgeTint: scanError != nil ? Color.rm.amber : nil)
                .padding(Spacing.gutter)
        }
    }

    private func readCode(_ text: String) {
        guard !accepted else { return }
        guard let code = ContactCode(scanned: text) else {
            reject("That isn't a RescueMate code. Ask them to tap Share my code in Circle.")
            return
        }
        if case .signedIn(let account) = model.session, code.uid == account.id {
            reject("That's your code. Ask them to show you theirs.")
            return
        }
        accepted = true
        onScan(code)
        dismiss()
    }

    private func reject(_ message: String) {
        guard scanError != message else { return }
        scanError = message
        Haptics.shared.error()
    }

    private func start() async {
        // Without a camera usage description iOS ends the app on first camera use, so treat it as unavailable.
        guard Bundle.main.object(forInfoDictionaryKey: "NSCameraUsageDescription") != nil,
              DataScannerViewController.isSupported else {
            stage = .unavailable
            return
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: break
        case .notDetermined:
            guard await AVCaptureDevice.requestAccess(for: .video) else { stage = .denied; return }
        default:
            stage = .denied
            return
        }
        stage = DataScannerViewController.isAvailable ? .scanning : .unavailable
    }
}

/// VisionKit's data scanner, QR codes only.
private struct DataScanner: UIViewControllerRepresentable {
    let onText: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let controller = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                   qualityLevel: .balanced, isHighlightingEnabled: true)
        controller.delegate = context.coordinator
        try? controller.startScanning()
        return controller
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {
        context.coordinator.onText = onText
    }

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onText: onText) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var onText: (String) -> Void
        init(onText: @escaping (String) -> Void) { self.onText = onText }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for case .barcode(let barcode) in addedItems {
                if let text = barcode.payloadStringValue { onText(text) }
            }
        }
    }
}

#Preview {
    Color.clear.sheet(isPresented: .constant(true)) {
        CodeScannerSheet(onScan: { _ in }, onEnterByHand: {})
    }
    .previewApp(.circle)
}
