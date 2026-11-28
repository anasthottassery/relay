# Mac menu-bar lifecycle

2026-11-27 — `scratch/relay-v1-roadmap`.

Corrected after device feedback: Relay launches with its main window and Dock
icon visible. Close Window (or the red window button) hides the window and switches
to accessory activation policy, leaving the status-bar control and session alive.
Open Relay from that control restores regular activation policy, the same window
and its Dock icon. Quit stops sharing and exits. `LSUIElement` and suppressed
window launch were removed. There is no automatic launch-at-login change.

## Ownership

`RelayAppDelegate` owns one `RelayMacModel`, one retained NSWindow and one explicit
NSStatusItem. It creates the item and starts the model from application launch,
independently of SwiftUI menu-label rendering. The model owns the transport,
server and capture/connection state. Window and popover observe the same model.
Neither closing releases the session. The delegate returns false from
`applicationShouldTerminateAfterLastWindowClosed`. Reopening restores the retained
window rather than creating another server. Quit and application termination
stop the existing outgoing stream and disconnect.

The menu control uses the existing logo asset. Off/on changes fade the menu icon;
the popover control also scales subtly. Reduce Motion disables custom animation.
Sharing can only start after a compatible iPhone connection. Disconnect remains
available; Quit explicitly stops sharing, disconnects and terminates the app.

As of 2026-11-28, pairing, Settings (Cmd-,), and Debug-only Diagnostics live in
the native Relay application menu on the left of the system menu bar. The detail
window retains Close Window and Quit, and removes the three top content buttons.
The window remains resizable/minimizable, but explicitly disables full-screen and
full-screen tiling, hides/disables the green zoom button, and removes the default
window-size command group. There is
no three-dot menu or floating +. QR pairing has an
explicit keyboard/manual-entry button leading to a separate page with Copy and
Back to QR; it is no longer a disclosure dropdown. Reset still requires confirmation.

## Platform references

- [Apple: activation policy](https://developer.apple.com/documentation/appkit/nsapplication/setactivationpolicy(_:))
- [Apple: last-window termination policy](https://developer.apple.com/documentation/appkit/nsapplicationdelegate/applicationshouldterminateafterlastwindowclosed(_:))

## Acceptance checks

All 17 Mac tests passed (18 parameterized runs), including an app-hosted test which checks initial
window visibility and regular activation, closes it, checks accessory activation,
then reopens it. The test confirms the same status item, loaded icon and transport
survive closing. Device/audio behavior must also be checked:
start sharing, close the detail window, confirm uninterrupted iPhone playback,
then stop from the menu-bar control and verify Mac sound returns. Open pairing
and settings repeatedly without creating another server. Confirm Dock visibility follows the window,
working Quit, disabled start without a connected phone, accessible on/off labels,
and reduced motion. System-owned control positioning and permission dialogs still
need inspection on the real Mac; no visual acceptance is inferred from compilation.
The final accessibility inspection found the main window and named Pair iPhone,
Settings, Diagnostics, Quit Relay and Close Window controls. The screenshot
service returned ScreenCaptureKit error -3812, so menu-bar appearance and Dock
visibility were not visually verified. Closing/reopening is covered by the
app-hosted test above; no automated visual pass is claimed.

The user-supplied logo replacement, conversion and validation are documented in
[Control logo assets](control-logo-assets.md).

Normal/secondary click routing and receiver-confirmed pause/resume are specified
in [Menu-bar playback actions](menu-bar-playback-actions.md).

## System capture indicator

Relay creates exactly one `NSStatusItem`, bearing the supplied logo. Its current
system-audio source uses a private Core Audio process tap, not screen-video
capture. macOS may also show its own purple capture/privacy indicator while audio
is captured. That indicator is system-owned and is not replaced by Relay's logo.
No unsupported indicator suppression or system privacy setting change is made.

The 2026-11-28 Mac suite passed 19 tests (20 runs), including assertions for full-screen/tiling
opt-out, disabled zoom, and retained close/reopen behavior. Physical menu placement
and sharing gestures still require a check on the updated app.

Reference: [Apple menu-bar privacy indicators](https://support.apple.com/en-gb/guide/mac-help/mchlp1446/26/mac/26).
