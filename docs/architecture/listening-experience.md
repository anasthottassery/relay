# Listening interface and lifecycle

Mac: pair once, connect iPhone, Share Mac Audio, Stop Sharing. The start button is
enabled by a typed readiness callback after Hello, not by parsing status text.
The transport lives in SwiftUI State so view reconstruction does not replace it.
Capture failures remain visible with a route to macOS permissions. Pairing has
copyable text and is stored in Keychain as before; discovery still requires the
user to select their Mac. The 64-character secret remains a usability limitation
until QR pairing is designed and validated.

iPhone: listening status is prominent; source generators and metrics are collapsed
diagnostics. Scrollable content accommodates small screens and larger text.
Report export provides a ShareLink rather than requiring access to console logs.
The audio background mode permits ongoing listening after screen lock.

Interruption or removed headphones ends the session with instructions to reconnect.
This deliberately avoids silently continuing on the loudspeaker after headphones
are removed. Playback does not resume automatically after a phone call.

Study: an application can negotiate a stream before audio is audible. The status
describes receiving/ready states; it does not certify that the speaker rendered
every sample. OS notifications describe external events that must invalidate UI
state as well as stop resources. The shared audio-session category is restored
when the last capture lease is released while playback remains active.

Verify on device: first pairing, saved pairing, wrong code, no Wi-Fi, permission
denial, disconnect during Start, repeated Start/Stop, large text, VoiceOver,
screen lock, incoming call, headset removal, and report sharing. Visual and audio
acceptance are pending until these scenarios are exercised on real hardware.
