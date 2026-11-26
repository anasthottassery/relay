import SwiftUI
import AVFoundation
import VisionKit

struct RelayScannerScreen: View {
    @ObservedObject var store: RelayDashboardStore
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var allowed = false
    @State private var checking = true
    @State private var manual = false
    @State private var torch = false
    @State private var scanning = false
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if allowed && !manual && !store.pairingInProgress && !store.busy {
                RelayPairingScanner(onCode: store.acceptCode, onError: store.scannerFailed).ignoresSafeArea()
                ScannerSurround().fill(.black.opacity(reduceTransparency ? 0.85 : 0.5), style: FillStyle(eoFill: true))
                    .ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
                VStack { Spacer(); RoundedRectangle(cornerRadius: 24).stroke(.white.opacity(0.9), style: StrokeStyle(lineWidth: 3, dash: [24, 12])).frame(maxWidth: 280, maxHeight: 280); Spacer() }
                    .padding(32).allowsHitTesting(false).accessibilityHidden(true)
                if !reduceMotion {
                    Rectangle().fill(.white.opacity(0.6)).frame(width: 220, height: 2)
                        .offset(y: scanning ? 100 : -100).allowsHitTesting(false).accessibilityHidden(true)
                        .onAppear { withAnimation(.easeInOut(duration: 2).repeatForever(autoreverses: true)) { scanning = true } }
                }
            }
            VStack(spacing: 20) {
                HStack {
                    Button(action: store.cancelScanner) { Image(systemName: "xmark").frame(width: 44, height: 44) }
                        .modifier(RelayGlassControl(reduceTransparency: reduceTransparency)).accessibilityLabel("Close scanner")
                    Spacer()
                    if allowed && !manual && !store.pairingInProgress, AVCaptureDevice.default(for: .video)?.hasTorch == true {
                        Button { setTorch(!torch) } label: { Image(systemName: torch ? "flashlight.on.fill" : "flashlight.off.fill").frame(width: 44, height: 44) }
                            .modifier(RelayGlassControl(reduceTransparency: reduceTransparency)).accessibilityLabel(torch ? "Turn flashlight off" : "Turn flashlight on")
                    }
                }
                Text("Pair your Mac").font(.largeTitle.bold()).foregroundStyle(.white)
                Spacer()
                VStack(spacing: 14) {
                    if checking || store.busy || store.pairingInProgress { ProgressView(store.pairingInProgress ? "Finding and verifying Mac…" : "Checking camera…") }
                    Text(store.pairingMessage).multilineTextAlignment(.center)
                    if manual || !allowed {
                        SecureField("Pairing code", text: $store.pairingText).textFieldStyle(.roundedBorder).textInputAutocapitalization(.never).autocorrectionDisabled()
                        PasteButton(payloadType: String.self) { store.pairingText = String(($0.first ?? "").prefix(2048)) }
                        Button("Pair Mac") { store.acceptCode(store.pairingText) }.buttonStyle(.borderedProminent).disabled(store.pairingText.isEmpty || store.busy || store.pairingInProgress)
                        Link("Open Camera Settings", destination: URL(string: UIApplication.openSettingsURLString)!)
                    }
                    if allowed { Button(manual ? "Use camera" : "Enter code manually") { setTorch(false); manual.toggle() }.disabled(store.pairingInProgress) }
                }.padding(20).background(reduceTransparency ? AnyShapeStyle(Color(uiColor: .systemBackground)) : AnyShapeStyle(.regularMaterial), in: RoundedRectangle(cornerRadius: 24))
            }.padding(20)
        }
        .task {
            guard DataScannerViewController.isSupported else {
                checking = false
                store.scannerFailed("Camera scanning is unavailable on this device. Paste the Mac’s code below.")
                return
            }
            let permission = await AVCaptureDevice.requestAccess(for: .video)
            allowed = permission && DataScannerViewController.isAvailable
            checking = false
            if !allowed { store.scannerFailed("Camera access is off. Open Settings or paste your Mac’s code.") }
        }.onDisappear { setTorch(false) }
            .onChange(of: store.pairingInProgress) { _, pending in if pending { setTorch(false) } }
    }
    private func setTorch(_ enabled: Bool) {
        guard let camera = AVCaptureDevice.default(for: .video), camera.hasTorch else { return }
        do { try camera.lockForConfiguration(); camera.torchMode = enabled ? .on : .off; camera.unlockForConfiguration(); torch = enabled }
        catch { store.scannerFailed("Flashlight unavailable. Move to a brighter area or paste the code.") }
    }
}

private struct ScannerSurround: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        let size = min(280, rect.width - 64)
        path.addRoundedRect(in: CGRect(x: rect.midX - size / 2, y: rect.midY - size / 2, width: size, height: size), cornerSize: CGSize(width: 24, height: 24))
        return path
    }
}
