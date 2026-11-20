import XCTest
import Vision
import RelaySecurity
@testable import Relay

@MainActor final class RelayPairingQRCodeTests: XCTestCase {
    func testDisplayedQRCodeDecodesBackToOriginalSecret() throws {
        let secret = Data((0..<32).map { UInt8($0 * 7) })
        let code = try XCTUnwrap(RelayPairingSecretStore.pairingCode(for: secret))
        let image = try XCTUnwrap(RelayPairingQRCode.makeImage(code: code))
        let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        try VNImageRequestHandler(cgImage: cg).perform([request])
        let scanned = try XCTUnwrap(request.results?.first?.payloadStringValue)
        XCTAssertEqual(RelayPairingSecretStore.parsePairingInput(scanned), secret)
    }
    func testInvalidCodeDoesNotDisplayAQRCode() {
        XCTAssertNil(RelayPairingQRCode.makeImage(code: "incomplete"))
    }
}
