// Build once before the test. Sample only the current Wi-Fi association.
// The audio socket can use another interface. Verify it independently.
import CoreWLAN
import Foundation

guard let wifi = CWWiFiClient.shared().interface(),
      let name = wifi.interfaceName,
      let channel = wifi.wlanChannel() else {
    print("No associated Wi-Fi interface")
    exit(1)
}
let band: String
switch channel.channelBand {
case .band2GHz: band = "2.4"
case .band5GHz: band = "5"
case .band6GHz: band = "6"
default: band = "unknown"
}
let width: String
switch channel.channelWidth {
case .width20MHz: width = "20"
case .width40MHz: width = "40"
case .width80MHz: width = "80"
case .width160MHz: width = "160"
default: width = "unknown"
}
let time = ISO8601DateFormatter().string(from: Date())
print("\(time) interface=\(name) bandGHz=\(band) channel=\(channel.channelNumber) " +
      "widthMHz=\(width) rssi=\(wifi.rssiValue()) noise=\(wifi.noiseMeasurement())")
