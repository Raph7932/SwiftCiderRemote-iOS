import SwiftUI
import AVFoundation
import VisionKit

@main
struct CiderRemoteApp: App {
    var body: some Scene {
        WindowGroup { Root() }
    }
}

private struct Root: View {
    @State private var remote = Remote()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if remote.paired {
                Immersive(remote: remote)
            } else {
                PairScreen(remote: remote)
            }
            if phase != .active {
                Color.black.ignoresSafeArea()
            }
        }
        .preferredColorScheme(.dark)
        .tint(.white)
        .onChange(of: phase, initial: true) { _, value in
            // A network permission prompt briefly makes the scene inactive.
            // Only a real background transition should cancel an in-flight claim.
            if value == .inactive && remote.connecting { return }
            remote.foreground(value == .active)
            if value == .active { remote.restore() }
        }
    }
}

private struct PairScreen: View {
    let remote: Remote
    @State private var scanning = false
    @State private var pending: Pairing?
    @State private var error: String?

    var body: some View {
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            ScrollView {
                VStack(spacing: 20) {
                    Image("Mark").resizable().frame(width: 112, height: 112)
                        .clipShape(.rect(cornerRadius: 26))
                        .shadow(color: .black.opacity(0.24), radius: 18)
                        .accessibilityHidden(true)
                    Text("Swift Cider").font(.largeTitle.bold())
                    if remote.connecting {
                        ProgressView("Pairing with Cider…")
                        Button("Cancel") { remote.disconnect() }
                    } else if let code = pending {
                        Text("Check that this matches the address below the QR code on your PC.")
                            .foregroundStyle(.secondary)
                        Text(verbatim: code.origin.absoluteString + "/")
                            .font(.callout.monospaced()).privacySensitive()
                        if code.remember {
                            Text("Save this PC in Keychain and reconnect automatically when you open Swift Cider.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Button(code.remember ? "Pair and remember PC" : "Connect to Cider") {
                            pending = nil
                            remote.connect(code)
                        }.buttonStyle(.glassProminent).tint(.pink)
                        Button("Scan again") { pending = nil; scanning = true }
                    } else {
                        Text("Play on your PC. Control it here.")
                            .foregroundStyle(.secondary)
                        Button {
                            Task {
                                error = nil
                                remote.notice = nil
                                guard DataScannerViewController.isSupported else {
                                    error = "This device doesn’t support the camera scanner."
                                    return
                                }
                                guard await AVCaptureDevice.requestAccess(for: .video),
                                      DataScannerViewController.isAvailable else {
                                    error = "Check camera access in Settings, then try again."
                                    return
                                }
                                scanning = true
                            }
                        } label: {
                            Label("Scan PC code", systemImage: "qrcode.viewfinder")
                                .font(.headline).padding(.horizontal, 14).padding(.vertical, 6)
                        }
                        .buttonStyle(.glassProminent).tint(.pink)
                        Text("Connect this device and your PC to Tailscale. Choose Pair device on the PC. Use a new code for each iPhone or iPad.")
                            .font(.footnote).foregroundStyle(.secondary)
                        HandoffButton(remote: remote).buttonStyle(.glass)
                        if remote.storageIssue {
                            Button("Retry Keychain") { remote.restore() }
                            Button("Clear saved PC", role: .destructive) { remote.forget() }
                        }
                        if let message = error ?? remote.notice {
                            Text(message).font(.callout).foregroundStyle(.orange)
                        }
                    }
                }
                .multilineTextAlignment(.center).padding(28).frame(maxWidth: 420)
                .frame(maxWidth: .infinity)
                .containerRelativeFrame(.vertical, alignment: .center) { length, _ in max(length, 540) }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .sheet(isPresented: $scanning) {
            NavigationStack {
                Scanner { value in
                    scanning = false
                    pending = value
                    if value == nil { error = "Couldn’t read a private Cider code. Check the PC display." }
                }
                .navigationTitle("Scan PC code").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Cancel") { scanning = false } }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
            pending = nil
            scanning = false
        }
    }
}

private struct Scanner: UIViewControllerRepresentable {
    let finish: (Pairing?) -> Void

    @MainActor final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        var finish: ((Pairing?) -> Void)?
        init(_ finish: @escaping (Pairing?) -> Void) { self.finish = finish }

        func complete(_ result: Pairing?) {
            let callback = finish
            finish = nil
            callback?(result)
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for item in addedItems {
                if case .barcode(let code) = item, let raw = code.payloadStringValue {
                    dataScanner.stopScanning()
                    complete(Pairing(raw))
                    return
                }
            }
        }

        func dataScanner(_ dataScanner: DataScannerViewController,
                         becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            complete(nil)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(finish) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
                                                recognizesMultipleItems: false, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        let delegate = context.coordinator
        Task { @MainActor in
            do { try scanner.startScanning() } catch { delegate.complete(nil) }
        }
        return scanner
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        coordinator.finish = nil
        controller.stopScanning()
    }
}
