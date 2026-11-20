# Audit fixes 5, 6, 8 and 9

Date: 2026-11-20. Branch: `scratch/relay-v1-roadmap`.
Implementation label: `audit-recovery-20261120` (not a release version).

## What changed and why

| Item | Previous failure | Implemented behavior | Commit and detailed notes |
| --- | --- | --- | --- |
| 5 — session validation | An authenticated but silent or incompatible peer could occupy the connection slot without a usable session | Bounded Hello validation, actionable version rejection, pre-session message gating and rejection of remaining frames from a retired connection | `28e243a`, teardown follow-up in `097f233`; [session validation](session-validation.md) |
| 6 — interruption resume | A missing interruption-end notification disabled Resume until foregrounding Relay | Explicit Resume can request audio activation from the paused state; failure stays paused and retryable; foregrounding does not grant activation | `ab579b6`; [interruption retry](interruption-retry.md) |
| 8 — listener recovery | A failed Mac listener needed intervention; a waiting listener was not actually restarted by Retry | Three bounded automatic retries, stale-work cancellation, manual retry after exhaustion and cancellation-before-rebind for a waiting listener | `097f233`; [listener recovery](listener-recovery.md) |
| 9 — capture scheduling | Conversion had to hand each batch through MainActor before sending, making UI contention an audio dependency | Conversion admits packets directly to the particular stream's thread-safe bounded sender; MainActor retains lifecycle and UI ownership | `7cab4e0`; [capture delivery](capture-worker-delivery.md) |

Each implementation commit includes its explanation and relevant regression tests.
The final documentation update reconciles older architecture descriptions and gives
device reports a distinct implementation label. The original successful
iPhone-to-Mac audio proof of concept remains achieved and its diagnostic path remains.

## Verified evidence

- Shared packages: **130 tests passed**: 115 Core XCTest, nine Security XCTest and
  six Swift Testing security tests. Includes retry-token invalidation, retry limits,
  missing interruption-end recovery and the existing audio/transport regressions.
- Mac app: **seven targeted tests passed**, no runtime warnings: two real TLS
  validation tests, three real-port listener recovery tests and two capture-worker
  delivery tests. Synthetic capture tests never create a system audio tap.
- iPhone app: **eight tests passed** on iOS 27 Simulator, no runtime warnings:
  connection lifecycle, interruption presentation and Live Activity intent behavior.

Mac test result: `Test-RelayMac-2026.11.20_18-10-23-+0530.xcresult`.
iPhone test result: `Test-RelayIOS-2026.11.20_18-11-11-+0530.xcresult`.
These are local DerivedData artifacts, not committed repository fixtures.

Both signed device builds passed. Deep/strict signature verification passed for
both apps; the clean Mac build's playback helper has exactly sandbox and
sandbox-inheritance entitlements. The iPhone build was installed on the paired
iPhone 13 and the Mac build was opened. Installation does not establish the
physical acceptance results below.

To repeat from the repository root:

```sh
swift test --package-path RelayCore
xcodebuild -workspace Relay.xcworkspace -scheme RelayMac \
  -destination 'platform=macOS,arch=arm64' \
  -only-testing:RelayMacTests/RelaySessionValidationTests \
  -only-testing:RelayMacTests/RelayListenerRecoveryTests \
  -only-testing:RelayMacTests/RelayCaptureDeliveryTests test
xcodebuild -workspace Relay.xcworkspace -scheme RelayIOS \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -only-testing:RelayIOSTests test
```

Choose an installed iOS simulator when repeating the last command. Build the Mac
app cleanly after app-hosted tests before distributing/running it; verify the
embedded playback helper retains only sandbox and sandbox-inheritance entitlements.
An app test host is not the final installable build.

## Physical acceptance still required

1. Share a continuously playing clip on the known-good 5 GHz network; listen with
   the screen awake and locked, and save the report after Stop Sharing.
2. Receive/end a call, then Resume from the Live Activity without opening Relay.
   While a call still owns audio, activation may fail: Relay must stay paused,
   show the error and permit another explicit attempt. A lost network session
   is a separate case, not evidence that interruption activation succeeded.
3. Stop and start sharing repeatedly without reconnecting. Verify Mac silence
   during capture and restoration afterward. Exercise Mac UI while sharing.
4. Check discovery after a temporary network outage. If automatic retries are
   exhausted, use Retry Nearby Discovery. It must not evict an existing peer.

Code/test completion is not a claim of production readiness or smooth audio on
every network. Items **1 (2.4 GHz behavior), 3 (paused/lost-session reconnection)
and 7 (Mac source-app playback control)** remain deferred by request.

## Study sequence

1. Read each failure description, then inspect its commit with `git show <commit>`.
   Explain the invariant before reading the implementation: authenticated is not
   yet compatible; interruption state is not OS permission; an old retry must not
   resurrect a stopped service; audio delivery must not require UI scheduling.
2. Follow ownership across layers. Core contains deterministic policy. Endpoints
   own sockets, clocks, OS audio activation and error presentation. A retry count
   belongs in a policy; a Network.framework listener does not.
3. Read the regression tests as experiments. Occupying a real port exercises bind
   failure. Blocking MainActor while requiring exact PCM output distinguishes
   scheduling independence from merely fast execution on an idle machine.
4. Compare tests with acceptance gaps. Simulator state tests cannot certify an
   incoming call or audible quality; installation and successful builds cannot
   substitute for those observations.
5. Notice the commit boundaries: each change has a coherent failure, correction,
   evidence and documentation. This is the reviewable unit to reproduce on your
   own learning branches, instead of copying one large unexplained diff.
