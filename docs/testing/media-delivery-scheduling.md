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

## Bounded experiment (listening acceptance failed)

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

## Device result — 2026-11-18

The user still hears breakup both awake and with the display off. The scheduling
hint has **not** solved the problem. It remains experimental in the build to keep
the next trace comparable; retaining it is not an endorsement of its effectiveness.

Saved iPhone run `4140B0C6-BCE8-4788-972F-F897F53C66B4`, snapshot file suffix
`FEA736BF-CE01-485E-B628-ED03F8C032FD`, identifies
`render-ring-media-qos-20261112` on iOS 26.7.3. Connection duration is 40.68 seconds;
complete-packet intervals cover about 32.23 seconds of media. Do not calculate a
media throughput using the entire connection duration.

| Measurement | Observed value |
| --- | ---: |
| Complete received audio packets | 3,181 |
| Concealed output packets | 710 |
| Late packets | 667 |
| Expired partial packets | 47 |
| Maximum datagram callback interval | 704.74 ms |
| Maximum complete-packet interval | 705.53 ms |
| Renderer underruns / overflow chunks | 0 / 0 |
| Maximum playback enqueue delay | 2.50 ms |
| Datagrams with IP receive timestamps | 0 of 12,841 |

Zero renderer underruns does not mean uninterrupted audible content: the network
deadline layer supplies synthetic silence that keeps the renderer fed. The 710
concealed packets represent 7.10 seconds of substituted PCM in this snapshot.
Late, expired and concealed counts are related observations, not disjoint losses;
do not add them to estimate a loss percentage.

A **separate live Mac capture** on the same build collected 12,000 outgoing DTLS
application records over 30.005 seconds, restricted to the negotiated media UDP
port. All records had 1,029-byte UDP payloads. Record sequence numbers were
consecutive; maximum inter-record gap was 24.503 ms, p95 10.585 ms and p99 14.995 ms.
Three gaps exceeded 20 ms; none exceeded the 80 ms deadline buffer. tcpdump reported
zero kernel capture drops. These are per-datagram intervals, not audio-packet
intervals: each audio packet has four fragments. Header-only capture used a
128-byte snapshot; no decrypted audio or media keys were collected.

This establishes regular submission at the Mac capture point for that run. It
does **not** measure over-the-air delivery, establish the iPhone's receipt time,
or correlate individual gaps with the earlier saved phone report. The original
temporary trace/report are local diagnostic artifacts, not repository fixtures.
Repeatable paired traces are still needed before attributing the delay to the
driver, access point, iPhone networking stack or receive callback scheduling.

### Next measurement gate

Apple's RVI capture requires a USB-connected iPhone. On this attempt, devicectl
reported a `localNetwork` development connection, the capture daemon reported no
available devices, and no RVI interface appeared. Administrator authentication
alone cannot supply that missing connection. Keep Wi-Fi enabled for Relay media
while attaching USB for diagnostics. See
[Apple's packet trace procedure](https://developer.apple.com/documentation/network/recording-a-packet-trace).

Capture both endpoints over the same interval, filtered to the negotiated media
port. Match direction, DTLS epoch and record sequence; do not subtract unsynchronized
device timestamps to claim absolute one-way latency. First establish timestamp
clock provenance, then compare spacing and delay variation. Verify capture-drop
counts and correlate the resulting run with its implementation ID and report.
Keep format, buffering and scheduling unchanged during that measurement.

### Paired capture result (USB attached, same Wi-Fi audio path)

After USB attachment, RVI started successfully. A simultaneous 30-second capture
used the active media port at both endpoints, keeping both apps unchanged. The
phone metadata identifies incoming `en0` packets for the Relay process.

| Measurement | Mac capture | iPhone RVI capture |
| --- | ---: | ---: |
| DTLS application records | 11,644 | 11,064 |
| First-to-last captured record | 29.111 s | 27.710 s |
| Maximum inter-record gap | 23.056 ms | 257.318 ms |
| Gaps above 80 ms | 0 | 61 |
| Capture-buffer drops reported | 0 | 0 |

Matched 10,901 records by DTLS epoch and sequence within the filtered flow.
Subtracting the minimum observed timestamp difference removes a constant clock
offset: relative delay variation was p50 19.688 ms, p95 125.102 ms, p99 195.487 ms,
maximum 263.399 ms. This is **delay variation**, not absolute one-way latency.
The capture windows differ at their edges; subtracting their total packet counts
would give an invalid network-loss estimate. RVI capture timestamps also need
careful interpretation; no claim is made about an exact radio/driver boundary or
about sub-millisecond clock synchronization.

The evidence places substantial batching before application delivery. It does not
isolate the Mac driver, access point, iPhone radio/driver or their interactions.
The Mac link observation was 2.4 GHz channel 1 (20 MHz), 65 Mbit/s negotiated link
rate, signal -63 dBm, noise -96 dBm. Link rate is not measured throughput; signal
strength alone cannot establish the cause.

A follow-up with small 20 Hz ICMPv6 probes to the phone **failed to improve** the
result. The Mac's maximum record gap was 19.258 ms, but the phone's was 2,540.319 ms;
relative delay variation p95 was 412.960 ms. This does not establish that probes
caused the deterioration, since wireless conditions were uncontrolled. It does
reject this run as evidence for a keepalive fix. All probes and captures stopped
automatically. No keepalive behavior was added to Relay.

Next compare the same application build on 5 GHz without extra probes. A good
5 GHz result would identify a useful environmental comparison, not qualify Relay
for release or remove the need for bounded recovery, drift handling and a latency
policy on less stable links.

### 5 GHz comparison

The user moved both endpoints to 5 GHz and reported: **better, but still noticeable
breaks during longer listening**. The same implementation ID remained installed.
Mac link observation: channel 36 (80 MHz), 45 Mbit/s link rate, signal -79 dBm,
noise -93 dBm. Improvement despite weaker reported signal is another reason not
to equate signal strength alone with real-time delivery quality.

iPhone run `247EF0DC-C57B-41F2-88B1-A8DE1242E7B6`, snapshot suffix
`14B763C4-76DA-4617-9227-A2D4739F2A9F`, lasted 90.43 seconds. It received 6,922
complete packets across 69.226 seconds between first and last arrivals. Maximum
complete-packet interval was **23.083 ms**, with no recorded late packets or
expired reassemblies. RTT maximum was 12.583 ms. The render ring reported one
underrun and zero overflows; the deadline clock recorded 23 skipped deadlines.

The report also contains 1,859 concealed packets. Counters span the whole stream,
including time after the last arrival, so they cannot distinguish intentional
source silence, sender omission and interrupted delivery without a correlated
timeline. Do not call all of that concealment a network dropout or assume it was
all intentional silence. The phone's USB interface disappeared during the switch,
so the attempted 5 GHz packet capture has only the Mac side and is **not** a paired
trace. This is a useful application-level comparison, not a controlled causal
proof or a successful long-run acceptance test.

### User follow-up: 2026-11-19

The user now reports smooth playback on 5 GHz and continued breaks on 2.4 GHz.
This is an acceptance observation, not a new paired timing trace. Do not overwrite
the earlier measured run or infer a specific interference source from the band
comparison. Internet subscription bandwidth is unrelated to this local path.

The current TLS/DTLS parameters and Bonjour browser do not opt into Apple's
peer-to-peer interfaces. The normal same-router Wi-Fi path traverses the access
point; an application-level connection between endpoints is not necessarily a
direct radio link. Apple documents both infrastructure and peer-to-peer AirPlay
on supported devices. Relay is not an AirPlay implementation.

Stereo Float32 PCM at 48 kHz is 384,000 bytes/s (3.072 Mbit/s), excluding protocol
overhead. Delivery deadlines and bursts matter as well as average throughput.
2.4 GHz is not inherently incapable of that rate. More buffering trades delay
for tolerance; compression reduces airtime; peer-to-peer changes the path. Each
needs a controlled experiment rather than an unmeasured transport replacement.

**OPEN:** evaluate peer-to-peer discovery, control and media together, log the
selected path and compare latency/underruns/power against the infrastructure
path. Merely setting `includePeerToPeer` does not force or prove a direct link.
Keep this separate from playback-control fixes so results remain attributable.

References:
- [Apple: AirPlay network modes](https://support.apple.com/en-sg/guide/deployment/dep9151c4ace/web)
- [Apple: choosing networking APIs and peer-to-peer opt-in](https://developer.apple.com/documentation/technotes/tn3151-choosing-the-right-networking-api)
