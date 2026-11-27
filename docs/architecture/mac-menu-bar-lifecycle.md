# Mac menu-bar lifecycle

2026-11-27 — `scratch/relay-v1-roadmap`.

This supersedes the phone-like Mac dashboard navigation. Relay is a menu-bar
utility: `MenuBarExtra` is the primary surface, the detail window is optional and
suppressed at launch, and `LSUIElement` keeps Relay out of the Dock/app switcher.
There is no automatic launch-at-login change.

## Ownership

`RelayApp` owns one `RelayMacModel` via StateObject. The model owns the transport,
listening server and published capture/connection state. Both the menu-bar popover
and detail window observe that same instance. Neither closing a popover nor closing
the detail window releases the session. The app delegate returns false from
`applicationShouldTerminateAfterLastWindowClosed`. Startup is idempotent even if
both surfaces appear. This is a lifetime change, not an audio transport rewrite.

The menu control uses the existing logo asset. Off/on changes fade the menu icon;
the popover control also scales subtly. Reduce Motion disables custom animation.
Sharing can only start after a compatible iPhone connection. Disconnect remains
available; Quit explicitly stops sharing, disconnects and terminates the app.

The detail window uses named native toolbar buttons for pairing/settings and
Debug diagnostics. There is no three-dot menu or floating +. QR pairing has an
explicit keyboard/manual-entry button leading to a separate page with Copy and
Back to QR; it is no longer a disclosure dropdown. Reset still requires confirmation.

## Platform references

- [Apple: MenuBarExtra](https://developer.apple.com/documentation/swiftui/menubarextra)
- [Apple: last-window termination policy](https://developer.apple.com/documentation/appkit/nsapplicationdelegate/applicationshouldterminateafterlastwindowclosed(_:))

## Acceptance checks

The build and all 16 Mac tests passed (17 parameterized runs). Device/window behavior must also be checked:
start sharing, close the detail window, confirm uninterrupted iPhone playback,
then stop from the menu-bar control and verify Mac sound returns. Open pairing
and settings repeatedly without creating another server. Confirm no Dock icon,
working Quit, disabled start without a connected phone, accessible on/off labels,
and reduced motion. System-owned control positioning and permission dialogs still
need inspection on the real Mac; no visual acceptance is inferred from compilation.
The final computer-use inspection could not capture the menu bar because its
ScreenCaptureKit service returned -3811. No automated visual pass is claimed.
