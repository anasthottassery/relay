# Mac dashboard alignment

Date: 2026-11-27. Branch: `scratch/relay-v1-roadmap`.

The navigation/lifetime decisions below were superseded by the
[menu-bar lifecycle revision](mac-menu-bar-lifecycle.md): no phone-style three-dot
menu, no floating +, no manual-code dropdown, and no required main window.

## Presentation decisions

The Mac now follows the iPhone dashboard's visual structure: centered status,
one scrolling content area, device cards, a More menu, and a floating + pairing
button. The large in-content Relay heading and promotional subtitle are removed.
Native window chrome remains. Status copy derives from connected/starting/sharing
state instead of displaying each transport message as a headline.

Share Mac Audio remains an explicit action available when an iPhone is ready.
Cancel Starting and Stop Sharing call the same existing stop operation. The
connected card retains Disconnect. The disconnected card explains how to connect
from the phone and retains Retry Nearby Discovery and the real listener status.
There is no fabricated list of available phones: this Mac listens for the iPhone
connection and does not run a phone discovery service.

Pairing is a separate sheet opened by + or More. It preserves the real identity
QR, manual-code disclosure, clipboard action and destructive reset confirmation.
Settings contains capture and automation permission links and the existing source
playback limitations. Diagnostics is accessible from More in Debug builds and
retains build identity, raw listener/peer status and metrics export. Capture errors
remain visible in the dashboard with recovery guidance.

The status area uses a 200 ms ease-in/out transition. Reduce Motion disables it.
The + control uses native glass on macOS 26+, with an opaque fallback for older
versions or Reduce Transparency. Content cards remain opaque. Sheets scroll,
have a persistent Done button and support Escape. QR credentials are not copied
automatically or included in diagnostics.

## Scope and learning

This is a presentation refactor in `RelayMac/Relay/ContentView.swift`. Existing
transport event wiring and start/stop operations are retained. No changes were
made to capture, audio routing, wire protocol, discovery or trust policy. The
original iPhone-to-Mac proof of concept remains achieved and unchanged.

Study the separation between stable product status and raw diagnostic messages,
then trace each primary button to the same transport operation used before the
redesign. Secondary details live in focused sheets without removing recovery
paths. Unlike iOS, desktop discovery retry remains an explicit button rather than
requiring a touch-style pull gesture.

## Validation and device checklist

The Mac build and all 16 existing tests passed (17 parameterized runs, no failures).
Automated window inspection was attempted twice
but failed with ScreenCaptureKit error -3811 from the computer-use tool; no visual
acceptance is claimed. This tool failure is not evidence of a Relay audio failure.

- Resize the window and verify dashboard cards, More and + remain reachable.
- Open pairing, scan from the phone, then close and reopen the sheet.
- Verify manual code copy, and cancel the reset confirmation without changing keys.
- Connect: the real connected card and Share Mac Audio should appear. Start,
  cancel, stop and disconnect; verify Mac mute/restore and iPhone playback.
- Check capture errors still show recovery guidance; check both permission links.
- Check Settings, Debug diagnostics and report export.
- Check light/dark appearance, VoiceOver, Reduce Motion and Reduce Transparency.
- A paired iPhone/audio test remains necessary; successful compilation alone does
  not verify capture consent, sound quality or window appearance.
