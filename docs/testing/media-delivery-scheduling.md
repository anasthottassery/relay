# Media delivery scheduling after renderer isolation

## Confirmed baseline

Run `A53AF181-8C76-4DC1-94DC-6AECD9BA449D` identifies
`render-ring-session-stop-20261112` and `AVAudioSourceNode / bounded SPSC PCM ring`.
This removes the ambiguity of the previous completion-player report. It includes
several sharing attempts within one 64.01-second paired session. The phone console
logged DTLS `No message available on STREAM` at media shutdown but did not close
the control session; subsequent reports retained the same run ID.

| Measurement | Value |
| --- | ---: |
| Reassembled audio packets | 4,446 |
| Deadline output packets | 4,539 |
| Late packets | 1,168 |
| Concealed packets | 1,316 |
| Partial-packet expirations | 96 |
| Renderer overflow chunks | 8 |
| Renderer underruns | 2 |
| Maximum packet arrival interval | 389.71 ms |
| Actual maximum render quantum | 1,024 frames |
| Render target / cap | 2,400 / 5,760 frames |

The renderer's local overflow is now a small fraction of output packets; missed
media deadlines dominate the observed failures. This does not prove which radio,
network or app scheduling layer caused the delivery gaps. Renderer silence includes
initial priming across several streams, so do not treat all of it as dropout time.

## Next bounded experiment

**EXPERIMENTAL:** request `NWParameters.ServiceClass.interactiveVideo` on the DTLS
media connection at both endpoints. Despite its name, this choice describes the
flow's delay/throughput needs: approximately 3.07 Mbit/s of constant-rate live PCM
requires low latency at moderate throughput. This is a scheduling hint for the OS
and compatible networks, not reserved bandwidth or a guarantee against power-save
delays. The old interactiveVoice experiment on the shared TCP stream failed; that
result is preserved and is not evidence that this separate DTLS experiment works.

Keep TLS control at best effort, the PCM format, fragment size, 80 ms network
deadline and 120 ms renderer cap unchanged. Record `mediaServiceClass` separately
from `networkServiceClass`, which describes TLS control. The implementation label
is `render-ring-media-qos-20261112` in both Diagnostics and JSON reports.

## Receive timestamp probe and limitation

Request IP receive timestamps and, when present, compare them with the same
endpoint's `CLOCK_MONOTONIC_RAW`. These timestamps cannot be subtracted from
DispatchTime uptime or from the other device's clock. Store fixed-memory histograms:

- `mediaIPArrivalInterval`: interval between IP timestamps available on delivered datagrams.
- `mediaDatagramCallbackInterval`: interval between media receive callbacks, including decryption and dispatch effects.
- `mediaIPToCallback`: IP receipt to application callback on the same clock.

`timestampedDatagrams` and `datagramsWithoutReceiveTimestamp` explicitly report
coverage. **The local DTLS test delivered all 12 datagrams without IP metadata.**
Therefore this API probe did not separate IP receipt from callback delivery on
the tested Mac stack. It must not be reported as zero dispatch delay. A device
report may also lack coverage; then a scoped packet trace is needed for that
distinction. The added callback histogram remains useful but cannot establish
Wi-Fi delay by itself.

## Validation and decision gate

All 99 shared tests passed with the service-class change. The encrypted media test
also checks that every datagram is accounted for as timestamped or unavailable,
and that the IP-to-callback sample count agrees with coverage. Successful loopback
delivery establishes API/protocol compatibility, not a network improvement.

Install matching builds, verify the implementation label, and repeat the same
awake/screen-off clip scenario. Stop and start sharing without reconnecting. Compare
deadline concealment, late arrivals, callback intervals and ring failures. Keep or
reject the service-class change based on those results; do not increase buffering
or introduce codec changes in this same comparison.

References:
- [Apple: network service classes](https://developer.apple.com/documentation/network/nwparameters/serviceclass-swift.enum)
- [Apple: IP receive timestamp clock](https://developer.apple.com/documentation/network/nwprotocolip/metadata/receivetime)
- [Apple DTS: isolating network latency](https://developer.apple.com/forums/thread/45210)
