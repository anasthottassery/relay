import SwiftUI

struct ContentView: View {

    private let transport = RelayTransport()
    private let audioEngine = RelayAudioEngine()

    var body: some View {

        VStack(spacing: 16) {

            Text("Relay")
                .font(.largeTitle)
                .bold()

            Text("Real-Time Audio Test")

            Button("Start Capture") {

                do {

                    try audioEngine.start { packet in
                        transport.send(packet)
                    }

                } catch {

                    print("Audio error:", error)
                }
            }

            Button("Stop Capture") {
                audioEngine.stop()
            }

            Button("Save Metrics Report") {
                guard transport.exportMetricsReport() != nil else {
                    print("Connect Relay peers before saving a metrics report")
                    return
                }
            }
        }
        .padding()
        .onAppear() {
            transport.connect(to: "192.168.1.8")
        }
    }
}
