import SwiftUI
import AVFoundation
import VisionKit

struct RelayScannerScreen: View {
    @ObservedObject var store: RelayDashboardStore
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var allowed = false
    @State private var checking = true
    @State private var manual = false
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if allowed && !manual && !store.pairingInProgress && !store.busy {
                RelayPairingScanner(onCode: store.acceptCode, onError: store.scannerFailed).ignoresSafeArea()
            }
            VStack(spacing: 20) {
                HStack {
                    Button(action: store.cancelScanner) { Image(systemName: "xmark").frame(width: 44, height: 44) }
                        .modifier(RelayGlassControl(reduceTransparency: reduceTransparency)).accessibilityLabel("Close scanner")
                    Spacer()
                    Button { manual = true } label: {
                        Image(systemName: "keyboard").frame(width: 44, height: 44)
                    }
                    .modifier(RelayGlassControl(reduceTransparency: reduceTransparency))
                    .accessibilityLabel("Enter pairing code manually")
                    .disabled(store.pairingInProgress || store.busy)
                }
                Spacer()
                VStack(spacing: 14) {
                    if checking || store.busy || store.pairingInProgress { ProgressView(store.pairingInProgress ? "Finding and verifying Mac…" : "Checking camera…") }
                    Text(store.pairingMessage).multilineTextAlignment(.center)
                    if !allowed && !checking {
                        Button("Enter code manually") { manual = true }.buttonStyle(.borderedProminent)
                        Link("Open Camera Settings", destination: URL(string: UIApplication.openSettingsURLString)!)
                    }
                }.padding(20).background(reduceTransparency ? AnyShapeStyle(Color(uiColor: .systemBackground)) : AnyShapeStyle(.regularMaterial), in: RoundedRectangle(cornerRadius: 24))
            }.padding(20)
        }
        .sheet(isPresented: $manual) {
            NavigationStack {
                Form {
                    Section {
                        SecureField("Pairing code", text: $store.pairingText)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        PasteButton(payloadType: String.self) { store.pairingText = String(($0.first ?? "").prefix(2048)) }
                        Button("Pair Mac") {
                            store.acceptCode(store.pairingText)
                            if store.pairingInProgress { manual = false }
                        }.disabled(store.pairingText.isEmpty || store.pairingInProgress || store.busy)
                    } footer: { Text(store.pairingMessage) }
                }
                .navigationTitle("Enter pairing code").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { manual = false } } }
            }
            .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        }
        .task {
            guard DataScannerViewController.isSupported else {
                checking = false
                store.scannerFailed("Camera scanning is unavailable on this device. Tap Enter code manually to pair your Mac.")
                return
            }
            let permission = await AVCaptureDevice.requestAccess(for: .video)
            guard !Task.isCancelled else { return }
            allowed = permission && DataScannerViewController.isAvailable
            checking = false
            if !allowed { store.scannerFailed("Camera access is off. Open Settings or paste your Mac’s code.") }
        }
    }
}
