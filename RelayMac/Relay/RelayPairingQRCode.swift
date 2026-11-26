import SwiftUI
import CoreImage.CIFilterBuiltins
import RelaySecurity

struct RelayPairingQRCode: View {
    let code: String
    @State private var image: NSImage?
    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).interpolation(.none).resizable().scaledToFit()
                    .frame(width: 220, height: 220).padding(24).background(.white)
                    .accessibilityLabel("Secret Relay pairing QR code. Scan using Relay on your iPhone.")
            } else { Text("Use Copy Pairing Code below if the QR code is unavailable.") }
        }
        .task(id: code) {
            image = Self.makeImage(code: code)
        }
    }

    static func makeImage(code: String) -> NSImage? {
        guard let secret = RelayPairingSecretStore.parsePairingCode(code),
              let payload = RelayPairingIdentity(id: RelayDeviceIdentity.hostID(),
                name: String((Host.current().localizedName ?? "Relay Mac").prefix(50)), secret: secret).payload else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(payload.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: output.extent.width, height: output.extent.height))
    }
}
