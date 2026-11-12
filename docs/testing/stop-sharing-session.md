# Stop Sharing preserves the paired session

## Report and diagnosis

The user clarified that neither app crashes: Stop Sharing drops the connection,
logs a message on iOS, and requires reconnecting. Treat this as a session-lifecycle
bug, not an application crash.

The Mac shuts down its DTLS media association and sends `audioStreamEnded` over
the separate TLS connection. Those two events have no cross-transport ordering
guarantee. Previously, an iPhone DTLS failure callback cancelled the entire TLS
connection. The Mac's media failure callback also disconnected the peer. Thus an
ordinary audio shutdown could tear down the paired session before the stream-end
message arrived.

## Corrected contract

**LOCKED:** an audio stream and a paired connection have different lifetimes.

| Event | Required result |
| --- | --- |
| Mac Stop Sharing | Stop capture, restore Mac output, end media, retain the paired connection |
| iPhone media connection ends first | Stop only that stream and notify the Mac over TLS |
| TLS stream-end arrives first | Stop that stream; ignore later callbacks for its retired UUID |
| Media negotiation fails | Clean up media and permit a new attempt on the same paired connection |
| TLS fails or user selects Disconnect | End the paired connection and all its streams |

The phone invalidates its active stream UUID before stopping media/player work.
It never calls connection teardown from the media failure callback. The Mac now
accepts `audioStreamEnded` for its own outgoing stream as well as the existing
incoming diagnostic stream, matching by UUID. A stale message cannot stop a later
stream. Media errors still surface on the Mac when appropriate, but do not revoke
pairing or automatically close the control socket.

The phone saves a report at stream end, so stopping sharing is sufficient to
capture playback counters; the user does not need to disconnect to save them.
Metrics still describe the connection run and may include several sharing attempts.

## Verify the implementation under test

The latest pre-fix saved report, `CA05695E-5814-4D40-A235-1B14F119D6EF`, contains
2,501 scheduled player buffers and an `audioRenderCompletionInterval` histogram.
It does not contain the new renderer identifier or rendered-frame counters. It is
evidence from the completion-based player, not a valid result for the source-node
ring. The report alone cannot establish why that older build was running.

Both apps now show the implementation label `render-ring-session-stop-20261112`
inside Diagnostics, and write it as `context.implementationID`. It is a source
implementation label, not a Git hash or product release version. Live iPhone
reports must also identify `AVAudioSourceNode / bounded SPSC PCM ring` and contain
the rendered-frame counters. Verify the exact build output before installing;
do not infer the running implementation from the unchanged app version `1.0 (1)`.

## Validation and device gate

Review both event orders (media end first, control end first) and late callbacks
after a new UUID. Build both platform applications. The existing ring, protocol
and encrypted transport suites are separate from this platform callback wiring;
their passing results alone do not prove Stop Sharing behavior.

On matching builds, connect once, share audio, stop, and share again without
reconnecting. Both apps must remain connected and Mac output must restore at stop.
Then compare awake and screen-off listening and inspect the automatically saved
report for renderer identity, ring overflow/underruns and network concealment.
Do not mark the audio-quality issue resolved merely because Stop Sharing works.
