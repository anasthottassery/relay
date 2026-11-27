# Relay control logo assets

2026-11-27 — `scratch/relay-v1-roadmap`.

## Source and conversion

The user-supplied `misc/logo 1024x610.svg` replaces the earlier approximate mark
in the Mac menu bar/popover and iPhone Control Center. The source is an SVG wrapper
containing a transparent 771 × 461 PNG, not editable vector paths. Preserve that
original file. The app icons and audio/connection behavior are outside this change.

`scripts/prepare-relay-control-logo.swift` extracts the embedded PNG and traces its
alpha channel with Apple's Vision contour detector (revision 1), then simplifies
at a normalized tolerance of 0.0005. It requires the expected two components,
retains internal contours, trims transparent margins, and emits both platform
assets from the same path. This is a build-time tool, not runtime processing.
The trace is an approximation of the raster outline; it does not recover the
original designer's curves. The normalized artwork is approximately 1.685:1.

Reproduce from the repository root on macOS with Xcode installed:

```sh
swift scripts/prepare-relay-control-logo.swift "$PWD"
```

## Platform integration

- Mac: vector `RelayLogo.imageset`, explicitly marked as a template. The status
  item reserves 32 points and draws the mark at 24 points wide with its natural
  aspect ratio. macOS supplies appearance-dependent tint. The popover uses the
  same asset without rounded-square clipping; existing on/off animation remains.
- iPhone: shared `RelayMark.symbolset` uses the same outline in the regular small,
  medium and large template slots. Baseline/capline guides fit the artwork. Both
  the app and widget extension receive it. Control Center owns tint and sizing.
  The primary control label and existing stream-bound intent remain unchanged.

## Verification

The generated standalone SVG was rendered and visually compared with the supplied
PNG: both interlocking components, gaps and proportions are preserved. The Mac suite passed 17 tests (18 parameterized runs), including template rendering
and the wide aspect ratio. The iOS suite passed 16 tests, including loading the
compiled custom symbol at small, medium and large sizes. Both signed builds
succeeded; the final Mac signature verified. The Mac build opened successfully
and its main window was inspected. The updated iPhone build installed successfully.
The actual menu-bar and Control Center logo appearance still needs physical
inspection; main-window inspection and asset tests do not establish that.

Physical checklist: inspect the Mac menu-bar mark in light/dark mode, open its
popover, and confirm the wide mark is not stretched or clipped. Inspect the Relay
Control Center tile at the available tile sizes; if it shows the cached old mark,
remove and re-add it once. Confirm pause/resume still controls only an existing
stream. Automated asset loading does not prove system-surface rendering.

References: [Apple template images](https://developer.apple.com/documentation/appkit/nsimage/istemplate),
[custom symbols](https://developer.apple.com/documentation/technologyoverviews/creating-custom-sf-symbols),
[contour detection](https://developer.apple.com/documentation/vision/vndetectcontoursrequest).
