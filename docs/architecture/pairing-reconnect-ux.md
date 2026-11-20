# Pairing and reconnect UX

Date: 2026-11-20. Branch: `scratch/relay-v1-roadmap`.
Build: `clock-pairing-reconnect-20261120`.

## User flow

1. Open Relay on both devices on the same local network. On Mac, expand **Pair an
   iPhone**. On iPhone, choose **Scan Mac QR Code** and grant camera permission.
2. Scan inside Relay. If scanning is unavailable, expand **Paste or type a code
   instead**. The explicit Paste button reads only user-supplied clipboard content;
   Relay does not poll the clipboard. Save the complete code.
3. Choose the Mac in **Nearby Macs**. The code is saved in Keychain, but the Mac
   becomes the remembered reconnect target only after authentication and a matching
   Relay Hello acknowledgement. Saving a code alone is not proof of connection.
4. Subsequent sessions offer **Reconnect to [Mac name]**. Bonjour resolves the
   saved service again; an old IP address is never persisted. Sharing still starts
   explicitly on the Mac after the control connection is ready.
5. Connecting and compatibility validation have progress text and **Cancel
   Connection**. A failed or incompatible connection returns to an actionable
   disconnected view. **Refresh Nearby Macs** recreates discovery in the foreground.

Forget pairing requires confirmation and removes this iPhone's secret and saved
locator, stops listening, and disconnects. It does not revoke another iPhone.
Mac **Reset Pairing** confirms that it disconnects the current session and invalidates
every previously paired phone. A replacement secret is generated and stored before
the existing listener is cancelled, so a generation/Keychain failure preserves the
working pairing. Rotation uses the existing cancellation-before-rebind lifecycle.
It disconnects an existing peer even if the listener has failed. Listener callbacks
are identity-checked, so a retired listener cannot admit a peer with the old key or
complete a later listener's rotation.

## Boundaries and decisions

| Decision | Classification and boundary |
| --- | --- |
| Preserve a random 256-bit PSK, authenticated TLS control and DTLS media | LOCKED; QR replaces transcription, not authentication |
| Store secrets only in the existing platform Keychain | LOCKED; no QR payload or secret in preferences, logs or reports |
| QR format `relay-pair:v1:` followed by the full hex secret | PROVISIONAL versioned transfer format; not a URL or network destination |
| Camera only for an explicitly requested scan, with paste fallback | LOCKED behavior; no photo/video storage, scanner stops on dismissal/background |
| Store one last successfully authenticated Bonjour name/domain | PROVISIONAL single-Mac UX; locator is not a cryptographic device identity |
| Explicit foreground reconnect, no automatic audio restart | LOCKED for this increment |
| Per-device credentials, individual host-side revocation, multiple saved Macs | OPEN; current host PSK is shared across its paired phones |
| Automatic background reconnect and paused-session recovery | DEFERRED audit item 3; Keychain remains WhenUnlockedThisDeviceOnly on iOS |

Mac advertises its local computer name, safely truncated to Bonjour's UTF-8 byte
limit; name collisions remain Bonjour's responsibility. A rename or registration
suffix change can make a saved locator unavailable. Choose the newly discovered
Mac to refresh it after successful authentication. Existing manual-code pairings
remain valid; select the Mac once to create the new bookmark. The service name
cannot authenticate a peer: every reconnect still requires the PSK. A person who
has copied that shared secret has the same trust; this increment does not establish
unique cryptographic identities for individual phones or Macs.

QR parsing is bounded, version checked and rejects unrelated URLs, malformed
codes and appended host parameters. The QR is hidden inside an explicit disclosure
on the Mac. Treat it like the existing pairing code: anyone who obtains it can
attempt authenticated access until the host secret rotates. Camera-denied,
unsupported-device and unavailable-scanner states lead to a visible paste/settings
alternative. Simulator scanning availability is not evidence of camera behavior
on a physical iPhone.

## Connection lifecycle changes

`RelayConnectionPhase` drives action availability. The UI no longer guesses whether
it is connecting by matching English status-message prefixes. `RelayTransport`
rejects duplicate connect calls while connecting, validating or connected. Cancel
tears down the attempt, and callbacks retain the existing connection-identity guard
so an old attempt cannot finish a newer one. The existing TLS and iOS Hello deadlines
remain bounded. Mac now also has a five-second post-TLS Hello deadline, and both
apps explicitly reject an incompatible decoded protocol version.

The Mac retires failed listeners and makes up to three automatic retries with
1/2/4-second delays. **Retry Nearby Discovery** resets that budget, and can cancel
a waiting listener before binding its replacement. It refuses to evict a connected
or handshaking peer. Stop invalidates pending retries. This does not reset trust,
start capture or reconnect an already lost session. See
[listener recovery](../testing/listener-recovery.md); errors 53 / −65569 during
paused sessions remain a separate deferred issue.

`RelayPeerBookmark` contains only name/domain. Decoding stored preferences does not
bypass validation. An unavailable Keychain leaves Connect available with a visible
error; an absent pairing directs the user back to pairing. No empty/default secret
or plaintext fallback is introduced. Tests inject secret loading through the same
transport initializer to exercise the lifecycle without changing users' Keychains.

## Verification and study order

- Shared suite: **127 tests passed** (112 Core XCTest, nine Security XCTest, six
  Swift Testing security tests). New checks cover QR/manual equivalence, malformed
  QR rejection, saved-locator validation and Unicode service-name bounds.
- iPhone app: **eight tests passed**, including three new real localhost TLS tests:
  absent pairing does not leave the UI busy; cancel during validation then reconnect
  authenticates again; incompatible protocol returns an actionable failure. No
  test needs to overwrite the user's saved pairing.
- Mac: **two QR tests passed**, decoding the actual generated image using Vision
  and verifying that its recovered payload yields the original full secret;
  invalid input yields no image. Both app result bundles report zero runtime warnings.
- The iPhone simulator's initial pairing screen was visually checked: scanning,
  paste fallback, permission settings and nearby discovery are visible without
  clipping. Actual-camera and already-paired-device flows remain device checks.
- Both final device builds passed. The Mac build passed deep/strict signature
  verification after a clean build; its embedded helper retained only sandbox
  and sandbox-inheritance entitlements. The new scratch build was installed on
  the paired iPhone 13. Installation is not a completed listening/QR acceptance run.

Study the visible connection phases first, then the bookmark versus Keychain
boundary, the QR parser, and the encrypted transport tests. UI convenience must
not quietly change the authentication model. Similarly, a Retry button needs an
actual recoverable state transition, not just a new status string.

Physical acceptance remains: scan the Mac screen on the iPhone; verify denial and
paste fallback; connect, disconnect, relaunch and reconnect without re-entering a
code; cancel an unavailable-Mac attempt; reset host pairing and ensure the old code
fails until replaced. Test the separate [clock correction](clock-discipline.md)
with a long listening run on the same known-good network. Items 1 (2.4 GHz), 3
(background/session recovery) and 7 (Mac player control) remain deferred.

Apple reference: [camera data scanning](https://developer.apple.com/documentation/visionkit/scanning-data-with-the-camera).
