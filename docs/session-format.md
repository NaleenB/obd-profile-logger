# Session format

A session begins when the adapter connects and ends when it disconnects. There is
no separate Record button: connecting is the intent to record. A connection that
produces no samples still yields a session, which is useful evidence in itself.

One directory per recording, under Application Support:

```
OBDLogger/Sessions/<yyyyMMdd-HHmmss>-<4 hex>/
  manifest.json
  samples.ndjson
  events.ndjson
  profile.json      the decoding rules used; replaced when a profile resolves
```

Session IDs are the recording device's local time plus a random suffix, so a
session recorded at breakfast is dated that morning. Two sessions in the same
second cannot collide, because an existing directory is never reused.

Older sessions were named in UTC; list ordering is therefore taken from
`startedAt` (UTC) rather than from the directory name, which keeps the list
correct across a timezone change or a daylight-saving transition. The manifest
records `timezoneOffsetSeconds` alongside, so local time is always recoverable.

NDJSON is canonical. CSV is never written as a source of truth. Export archives the
whole session directory unchanged — `manifest.json`, `samples.ndjson`,
`events.ndjson`, **and `profile.json`** — so a session remains decodable after the
app ships a different profile. Sharing everything at once stages the sessions under
a single `OBDLogger-sessions/` root and archives that.

## manifest.json

Written at start, rewritten whenever profile, discovery or odometer state
changes, and rewritten at stop with `finishedAt` and counts.

| Field | Meaning |
|---|---|
| `schemaVersion` | format version (4) |
| `sessionID` | directory name |
| `startedAt`, `finishedAt` | wall clock, ISO 8601 |
| `appVersion` | build that wrote the session |
| `vehicleProfileID` | profile in effect when the session ended; `generic-iso15765-can` when none matched |
| `adapterName`, `adapterIdentifier` | BLE identity, when known |
| `supportedPIDs` | the capability set reached by the answering bitmaps; null when discovery never succeeded. A partial pass does not cover the whole car; `unansweredPIDBases` says which range was left unknown |
| `capabilityDiscovery` | `succeeded` or `failed` — rewritten when a discovery retry changes the result, so a cold start that resolved once the ECU woke records `succeeded` even if the recording is interrupted |
| `unansweredPIDBases` | bitmaps (e.g. `["20"]`) the ECU declared but never answered, present only when discovery was incomplete. `supportedPIDs` then covers only the part of the car the answering bitmaps reached, and the unanswered range was polled without being checked |
| `profileMatch` | `calibration`, `vin`, `agreement`, `none`, or `override` (development only) — written at stop |
| `profileHash` | SHA-256 of the profile JSON that describes every manufacturer sample in the session |
| `timezoneOffsetSeconds` | offset from UTC, so `wallTime` is unambiguous |
| `odometerStartKm` / `odometerEndKm` | from the engine ECU; needed for soot-per-km and regen interval. The start value is written as soon as it is read, which is usually after recording starts because service `0x21` only answers once the car is identified |
| `ambientTempC` | ambient temperature. Read at connect from intake air (`010F`) as a proxy, omitted at or above `BatteryMonitor.runningRpm` (400) and when engine speed could not be read. When the profile declares `roles.ambientTemperature`, that sensor replaces the proxy as soon as it answers |
| `coldSoakHours` | hours since the previous session ended, when known |
| `notes` | free-form, including what the recording did **not** cover |

Nothing is invented. A value the app could not determine is omitted or null.

The manifest is rewritten whenever one of these becomes known during the session,
not only when it closes. A session that is killed mid-recording therefore still
describes what its samples were decoded with — which is the session most worth
reading later. `finishedAt` absent means the recording did not close cleanly.
On the next launch such a session is closed at its **last recorded activity**:
a synthesized `session_stopped` (`reason: app_terminated`, `synthesized: true`)
is appended and `finishedAt` is that activity, not the launch time. Cold soak is
anchored to the same instant.

## samples.ndjson

One successful observation per line. There is deliberately no "all signals at
one instant" record: each PID is read separately, so each carries its own time
and its own presence.

Standard PID observation (`pid` present):

```json
{"schemaVersion":4,"elapsedMs":1234,"wallTime":"2026-10-23T03:21:07.512Z",
 "pid":"23","name":"Rail","value":337.2,"unit":"bar","raw":"41230D2C"}
```

Manufacturer observation (`pid` absent, `service`/`lid` present):

```json
{"schemaVersion":4,"elapsedMs":9100,"wallTime":"2026-10-23T03:21:16Z",
 "service":"21","lid":"11","itemNumber":155,
 "name":"Soot loading by summation","value":2.6,"unit":"g/L","raw":"6111141F34061D"}
```

Schema 2 made `pid` optional precisely so manufacturer data can be recorded
without being forced into a standard PID field.

| Field | Meaning |
|---|---|
| `elapsedMs` | monotonic milliseconds since session start |
| `wallTime` | for correlation only; never used for ordering |
| `pid` | two-digit hex, standard PIDs only |
| `service`, `lid` | diagnostic service and local identifier, manufacturer data |
| `itemNumber` | manufacturer data-list item, when the profile supplies one |
| `name`, `unit` | human labels, as displayed; `unit` is omitted when unknown |
| `value` | engineering value, already scaled |
| `raw` | response payload, so a decoding bug can be corrected later |

**A failed read writes nothing.** It does not write zero, and it does not repeat
the previous value. A missing sample means the read failed, which is information.

`elapsedMs` comes from an uptime clock, so a wall-clock adjustment (timezone,
NTP, user change) cannot make session time go backwards.

## events.ndjson

```json
{"schemaVersion":4,"elapsedMs":9004,"wallTime":"2026-10-23T03:21:14Z",
 "type":"dtc_snapshot","details":{"complete":"true","summary":"No codes in any module"}}
```

Types: `session_started`, `session_stopped`, `adapter_connected`,
`adapter_disconnected`, `adapter_reconnected`, `recording_interrupted`,
`battery_test`, `data_gap`, `data_resumed`, `data_gap_ended`,
`regen_started`, `regen_ended`, `boost_leak_suspected`, `health_alert`,
`sweep_completed`, `coverage_sample`, `coverage`,
`trip_snapshot`, `dtc_snapshot`, `profile_changed`,
`protocol_corrected`, `profile_disagreement`, `startup_timing`, `app_lifecycle`,
`error`.

`startup_timing` records where connection time went. It exists because "the
phone connects slowly" is otherwise unfalsifiable.

Every **timing** field is a stage duration, so no subtraction is needed to find
the slow one; only `totalMs` is cumulative. The `protocol*` and `requestHeader`
fields are not timings — see below.

| Field | Stage |
|---|---|
| `startMs` | Bluetooth power-on and manager start |
| `adapterDiscoveryMs` | retrieving the remembered adapter, or scanning for one |
| `adapterConnectMs` | connecting, discovering services, subscribing |
| `adapterRescanned` | `true` when the remembered adapter failed and a scan was needed |
| `elmInitMs` | `ATE0`/`ATL0`/`ATS0`/`ATH0` and the protocol choice |
| `selectHeaderMs`, `mutReplyMs`, `restoreHeaderMs` | the manufacturer probe of service `0x21`, split by command |
| `probeTotalMs` | that probe in total |
| `capabilityDiscoveryMs` | asking which standard PIDs are supported |
| `totalMs` | connection start to recording started |
| `protocolRequested` | the pin taken from the profile (`6`), or `auto` when it has none |
| `protocolAccepted` | whether the car answered `0100` on that pin; `not_requested` when nothing was pinned |
| `protocolFallback` | `ATSP0` when the pin was rejected, otherwise `none` |
| `protocolDetected` | `ATDPN` as the adapter reported it, e.g. `A6`, `A0` or `6` |
| `requestHeader` | the module header mode `01` and `0x21` were addressed to, e.g. `7E0` or `7DF` |

Two header commands costing seconds rather than milliseconds is the signature of
an adapter still busy with an earlier reply, which is a different problem from a
slow car and is invisible in a single total.

The bus fields exist because a header mistake and a refusing car produce the same
file. A rejected protocol pin falls back to `ATSP0`, and `ATDPN` read immediately
after can report a protocol auto-detection has not reached yet; a non-CAN answer
resolves the header to `7DF`. Mode `01` still answers on broadcast, so the session
looks healthy while `0x21` — addressed to the ECM — never replies. The connect-time
reading is provisional: the app asks `ATDPN` again after the first successful
sample and writes `protocol_corrected` with the header on both sides
(`from`, `to`, `requestHeaderBefore`, `requestHeader`). It is a separate event
rather than an edit to `profile_changed` because a profile can resolve before the
first sample, and `profile_changed` would then name the header the session stops
using. `requestHeader` is also written on `adapter_reconnected`, because a
reconnect can change it mid-session.

A second `startup_timing` event with `phase: first_sample` records
`sinceConnectMs`: connection start to the first successful observation. It uses
the timestamp of that observation, not the end of the polling cycle, so later
manufacturer reads cannot inflate it. That is the number a driver feels.

`profile_changed` marks the boundary where a vehicle profile was applied. The app
starts on generic OBD and may identify the car while recording, once the ECU wakes
or the engine runs. It carries `from`, `to`, `method` and `reason`, plus
`protocolDetected` and `requestHeader` for the connection the new profile will use
— the profile can name a different ECM header, so the header in force at connect is
not necessarily the one in force afterwards. No manufacturer sample is written
before that event, so the archived `profile.json` describes every one of them;
samples are self-describing (`name`, `unit`, `value`, `raw`) either way.

`sweep_completed` closes a cycle only after the final identifier's request has
reached a terminal outcome — a parseable reply or a timeout. An attempt is
recorded immediately before the `21xx` request, not while its header is being
configured, so a connection lost before the request leaves that identifier
unattempted rather than counting a request that was never sent. `attempted`,
`answered` and `missing` therefore describe exactly one pass over the profile's
identifiers; neither a timeout nor a dropped connection is carried into the next
cycle.

`coverage` and `coverage_sample` record the data the app does **not** already
consume. A profile's signal list and blocks are a selection, not a census: this
car advertises 28 standard PIDs and answers 104 manufacturer identifiers, while
the profile polls ten and decodes 75. The coverage pass asks the difference — one
item every two seconds, on the same serialised adapter — and writes an answer as
`coverage_sample` with `source` (`standard` or `manufacturer`), `id` and the raw
`raw` payload. It is logging, not sampling: the reply is never decoded, shown, or
fed to the data-gap monitor, because an identifier outside the profile has no
offsets and an unlisted PID has no display rules.

The first pass is discovery and includes identifiers that may only answer with
the engine running. A negative response (`7F…`) means the ECU's service table does
not have it and it is not asked again in that session; a silent identifier is
counted but not retried. After the first pass only identifiers that answered are
re-read, so coverage remains a low-rate record of what the car will tell us.

`coverage` states the plan. `phase: "start"` is written when recording begins;
`phase: "plan"` is written again whenever the plan changes, which is exactly when
a profile resolves or discovery is retried, so a start-time generic plan is not
left standing as the session's only claim. Those events carry
`standardAdvertised`, `standardPolled`, `standardCoverage` (the PIDs it will ask),
`manufacturerCoverage` (how many identifiers outside the profile), and the
`vin`/`calibrationID` read for identification — otherwise discarded.
`phase: "end"` carries the counts that answered, were rejected, or stayed silent,
and the `answered` list, so coverage can be checked without replaying every raw
event. Bitmap PIDs (`20`, `40`, …) are answers about the car rather than data and
are never in the plan. Monitor status (`0101`) is already read by the DTC scan,
so standard coverage does not ask for it twice.

`dtc_snapshot` carries `readiness.<module>`: the full `4101` payload, whose last
three bytes are the readiness monitors. The structured result keeps only MIL and
the ECU's DTC count; readiness is the standard-OBD evidence of which monitors the
ECU supports and has completed, including the PM filter, and it was previously
read and thrown away.

`boost_leak_suspected` is the charge-air leak record. The profile's `boostTarget`
block is polled every cycle, and its target is compared with manifold pressure
(`0B`) under load: warm coolant, 1,400–3,200 rpm, load at least 35 %, speed at
least 40 km/h. A median deficit of at least 22 kPa held for a ten-second window
writes the event once per ten-minute cooldown, with `errorKPa`, `targetKPa`,
`actualKPa`, `rpm`, `loadPercent` and `seconds`. The car normally tracks its
target within a few kPa (median 4, p95 12, max 16 on 11 Dec 2026), so the
threshold clears tip-in and gear-change transients. This is the data signature of
a split intercooler or charge-air hose: a sustained shortfall with black smoke,
often with no dashboard light and no fault code.

`health_alert` is the general fault record. Its `kind` says which detector fired:
`rail_pressure` (rail more than 15 MPa below target for three consecutive swept
frames under load — fuel filter, pump or injector leak), `egr` (EGR more than 10 %
from target for three frames — carbon or a sticking valve), `overheat` (coolant at
least 105 °C for five seconds), `charging` (below 12.0 V for 30 s with the engine
running, or above 15.5 V for 10 s), `dpf_clogging` (the ECU's clogging judgement
became non-zero), and `dtc` (a stored or pending code appeared after the session's
first scan). Each carries `title`, `message` and the detector's own fields, and
each is accompanied by the same local notification. The detectors require a
sustained condition and are worded as "possible"; a mechanic confirms.

`profile_disagreement` means the profile matched by calibration or VIN, but a
required discriminator (engine speed) did not agree with the ECU's own reading. The
profile is kept — calibration is authoritative — and the evidence is recorded so a
wrong byte offset can be found without re-driving the car.

`trip_snapshot` is written at both ends of a session with the same parameter keys, so
the two events can be compared field by field. `phase: "start"` is read from the
profile's snapshot identifiers once the first sample has arrived. `phase: "end"` is
built from the live cache without new I/O, because the link is usually already being
torn down, so it is marked `source: "cached"` and carries `maxAgeSeconds`, the age of
its oldest value. Those identifiers are read once per sweep (about 110 s on this
car), so an end snapshot is never second-fresh, and identifiers outside the
profile's snapshot list — engine speed, for one — are deliberately absent: the last
sweep's value describes a moment that may be a minute before the car stopped.

`data_gap` / `data_resumed` bracket a stretch where the vehicle stopped
answering while recording continued — usually ignition off. The adapter normally
stays connected in that case, because OBD pin 16 is permanent battery power; only
the ECU sleeps. That is not guaranteed for every clone: the adapter in session
`20261104-164839-8C42` dropped BLE 17 s and 45 s after the last answer, in two
separate stop/start cycles, and the gap stayed open across each reconnection until
a sample arrived.

`data_resumed` means a sample from the vehicle arrived. `data_gap_ended` means
the gap closed for any other reason, and carries `reason`: `link_down` (the
reconnect window expired), `stalled` (the polling loop was reset) or
`recording_stopped`. A gap that spans a disconnect is preserved until a genuine
sample arrives, so the outage is not erased merely because the link returned and
the first sample is never claimed as proof that data was available while the link
was down. A link is established only after notification subscription completes,
not merely when the serial characteristic is found; if a connection attempt drops
before that, it is a failed attempt to retry, not a second established-link loss.
The retry loop is replaced only after the old attempt has released the shared
transport. A superseded attempt checks ownership after every await and stops
before its fallback scan or connection, so a user disconnect cannot be followed
by a stale link behind the "Not connected" screen; only the attempt that still
owns the transport closes it.

While a gap is open the app stops asking the full signal list — every request
would go unanswered — and instead reads the adapter's own supply voltage (`ATRV`,
which needs no ECU) plus engine speed once every three seconds. That single real
PID read is what detects the car waking up; a successful read ends the gap and
restores the full cycle by itself.

`app_lifecycle` records `active`, `inactive` and `background` transitions, with
`quietSeconds` — how long the car had been silent at that moment. It exists
because "the app froze" is otherwise indistinguishable from "the car was off":
the last file, plus the phone's system log, settled exactly that question once.

The screen also says when the car has gone quiet: after five seconds without a
sample the status line reads *Vehicle not responding*, the values dim and show
their age, so a parked car does not look like a hung app. Those values are the
last ones the car gave — they are never refreshed or zeroed to fill the gap.

`adapter_connected` is written after the session starts, so it always appears.

`regen_started` and `regen_ended` bracket a DPF regeneration. Detection uses the
filter temperature from the profile's declared live block (above 450 °C starts,
below 300 °C for ten seconds ends) rather than the ECU's own flag, because the
flag sits in a block that refreshes once per ~90 s sweep while the temperature is
sampled several times a second. `regen_ended` carries the duration, peak
temperature, and the profile-declared soot figure before and after where
available. A regeneration still running when the session ends is closed with
`truncated: true` rather than dropped.

When the link drops during a recording, the session is **not** closed. The app
records `adapter_disconnected` and retries the connection for up to ten minutes
with backoff. An open data gap stays open across the reconnect; if the outage
crosses the ten-second threshold while reconnecting, `data_gap` is emitted. Only
a genuine sample after reconnection produces `data_resumed`. Reconnection uses
the same remembered-adapter-first, rescan-on-failure path as the first connection
(`adapter_rescanned` in `adapter_reconnected`), so a peripheral that has gone
stale cannot block recovery. The event also carries `protocolDetected` and
`requestHeader`, because the reconnect re-reads `ATDPN` and re-derives the header
for the profile it is resuming. On success it writes `adapter_reconnected` and
continues the same session, so a walk out of range and back produces one file
rather than two. If the ten minutes expire, a still-open gap ends with
`reason: link_down` and the session is stopped with reason `reconnect_timeout`.

`adapter_disconnected` means the *link* dropped (out of range, unplugged, module
reset). It does **not** by itself stop the recording: the app retries and, if it
reconnects, continues the same session. The session ends only on an intentional
disconnect, a reconnect timeout, or the idle rule.

Exactly one `session_started` is written per session, by `RecordingSession.start`,
with caller metadata merged in. The link is dropped automatically after ten minutes without a successful sample,
so a session left running with the ignition off does not sit open forever. That
is recorded as `adapter_disconnected` with `reason: idle_timeout`. Quitting the
app writes `session_stopped` with `reason: app_quit`; a process that was killed
while suspended has that written on the next launch, with reason
`app_terminated` and `synthesized: true`.

Lifecycle events are idempotent: `finish` writes
at most one `session_stopped`, and a repeated stop is a no-op.

### DTC snapshots

Emitted on the first completed scan, when the code set changes, and when scan
completeness changes — not on every poll. Details include per-module codes and a
per-query outcome (`ok`, `empty`, `no_reply`, `rejected`, `malformed`,
`header_error`), so "no codes" is never confused with "did not answer".

`header_error` means the adapter did not acknowledge the module header, so the
query was **never sent**. That case is recorded rather than answered, because a
reply without the intended header would come from whichever module was addressed
last and would be attributed to the wrong ECU.

## Recording behaviour under failure

A sample write failure stops the session immediately and marks it failed. The
partial directory is kept and remains exportable, but the app never reports it as
successfully saved. Finalisation likewise reports `.incomplete` when the stop
event or manifest could not be written.

## Known limitation

DTC scans cover the engine (`7E0`) and transmission (`7E1`) only. ABS, SRS, AWD
and body controllers do not answer generic OBD on this vehicle. When a module
does not reply the scan is marked `complete=false` and the module is named in
`incompleteModules`; the result is never presented as a full-vehicle scan.

## Health is derived, not stored

A session directory has no health field. `SessionHealthExtractor` reads
`samples.ndjson`, `events.ndjson`, `manifest.json` and the session's
`profile.json`, and reduces the session to indicators (rail, EGR and boost
tracking, DPF restriction, warm-up, crank, injector cells). That vector is
cached separately in Application Support (`Health/cache.json`, versioned) and is
not part of the session or of an export. Re-running the extractor reproduces it
from the NDJSON, so a threshold change does not require re-driving the car.

The only health records inside a session are the live ones: `health_alert` and
`boost_leak_suspected` events, with the measured values and the detector's
`kind`. Their thresholds and conditions are documented in
[`health.md`](health.md). The cache is disposable; the events and samples are the
record.

## Deleting

Sessions can be deleted individually or all at once from the Sessions view, with
confirmation. The session currently being recorded is never offered for deletion,
and "delete all" skips it.

Deleting removes the directory, not just the entry: the NDJSON and manifest are
gone. Export is unaffected because it only ever reads the source.

## Export

`SessionArchive.export` produces a ZIP at a unique temporary path using
`NSFileCoordinator`'s uploading mode.

`SessionArchive.exportAll` does the same for several sessions at once: it stages
copies under a single root folder and archives that, so the result is
`OBDLogger-sessions/<session>/…` rather than a scatter of sibling directories.
Sources are only read. The session currently being recorded is excluded from
both single and multi-session export, because a partial session in a shared
archive invites wrong conclusions. The UI shares the ZIP through the system share
sheet and discards the temporary copy afterwards.
