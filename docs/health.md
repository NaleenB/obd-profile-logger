# Health and fault detection

The app's purpose is not to replace the dashboard. It is to notice a change in
this car's own behaviour before a light comes on — or when no light ever will.

The 2025 split intercooler hose is the reference case: 500 km of black smoke, no
dashboard warning, no useful fault code. The data had the signature the whole
time. The ECU was asking for a boost pressure the engine never reached, and the
gap was large and sustained. A logger that only stores readings would have it on
disk and never mention it. This layer mentions it.

There are two detection timescales, and they answer different questions.

## 1. Live detectors — during the drive

Each detector compares a measured value with the ECU's own target (or a known
limit) under a stated operating condition, and requires the condition to persist.
A single bad sample is never a finding. A normal sample resets the persistence.

| Detector | Comparison | Threshold | Persistence | Likely meaning |
|---|---|---|---|---|
| Charge-air leak | boost target − MAP | ≥ 22 kPa | 10 s median under load | split intercooler or charge-air hose |
| Rail pressure | rail target − actual | ≥ 15 MPa | 3 consecutive swept frames (~6 min), warm, load ≥ 30 % | clogged fuel filter, failing pump, injector leak |
| EGR | \|actual − target\| | ≥ 10 % | 3 consecutive swept frames, warm, 30–110 km/h | carbon build-up, sticking valve |
| Overheating | coolant | ≥ 105 °C | 5 s | thermostat, water pump, coolant loss |
| Charging low | module voltage, engine running | ≤ 12.0 V | 30 s | alternator, regulator, belt |
| Charging high | module voltage, engine running | ≥ 15.5 V | 10 s | regulator failure |
| DPF clogging | ECU's clogging judgement (item 545) | non-zero | once per session | ECU has decided the filter is restricted |
| New fault code | stored/pending DTCs | a code absent from the session's first scan | immediate | catch-all for anything not modelled |

The charge-air leak is checked every polling cycle because its target block
(`4F`) is in the priority list. Rail and EGR use the swept blocks, where actual
and target are in the **same response frame**, so the comparison is one instant;
the cost is that a frame arrives about every two minutes, which is why three
consecutive frames are required.

The live detectors write a session event — `boost_leak_suspected` for the leak,
`health_alert` with a `kind` for the rest — and post a local notification through
the same permission as the DPF advisories. Cooldowns stop a persistent fault from
notifying continuously: 10 minutes for the boost and temperature/charging
detectors, 30 minutes for rail and EGR.

### The normal values these thresholds sit above

Measured on the 11 Dec 2026 drive, under the same conditions:

| Signal | Normal |
|---|---|
| Boost target − MAP, loaded | median 4.1 kPa, p95 12, max 16.3 |
| Rail target − actual | mean 2.1 MPa, p95 5 |
| EGR target − actual | mean 0.6 %, p95 1.2 |
| Coolant, normal driving | up to 94 °C |
| Charging, running | 14.2–14.6 V, floating to ~12.6 V when full |

A split hose loses 20–60 kPa; a clogged filter or weak pump shows tens of MPa;
a stuck EGR valve is tens of percent off. The thresholds are above normal
transients, not at the edge of them.

## 2. Session baseline — across drives

A slow drift never trips a live threshold. The Health screen reduces every
finished session to a small vector and compares the latest value with this car's
own previous sessions.

| Indicator | What it measures | Normal on this car | Floor |
|---|---|---|---|
| Rail tracking | target − actual, same-frame, warm/loaded | 1.5 MPa median | 1.0 MPa |
| EGR tracking | \|actual − target\|, same-frame, warm | 0.39 % | 2.0 % |
| Boost tracking | target − MAP, loaded | 4.1 kPa | 5 kPa |
| DPF reference Δp | Δp at 2000 rpm / 60 g/s | 5.25 kPa | 1.0 kPa |
| Soot after regeneration | item 155, accumulation model, after a burn | 1.5 g/L | 0.25 g/L |
| Regeneration interval | km between regenerations | 750 km | 50 km |
| Injector learning | each of the 20 cells | −0.025…+0.015 ms | 0.005 ms |
| Warm-up | cold start to 70 °C | 322 s (5.4 min) | 30 s |
| Crank minimum | lowest voltage during a start | 11.83 V | 0.3 V |

Two soot models exist on this car and they are not the same quantity. Item 155
is the open-loop accumulation model, and it is the one the app records in
`regen_started` / `regen_ended` and uses for this indicator. Item 156 is the
differential-pressure model. Over the same 11 Dec regeneration, 155 read
2.60 → 1.50 g/L while 156 read 0.40 → 0.10 g/L. Quote the item number whenever a
soot figure is compared with another source; the 1.5 g/L here is not the
pressure model and is not the 0.3 g/L figure from the 23 Oct adjudication.

The rule:

- fewer than **5** comparable sessions: `learning`, no judgement;
- compare with the **median** of the previous sessions, using **MAD** (×1.4826)
  as the spread, so one bad session cannot move the baseline;
- **watch** at 2.5 robust deviations *and* at least the indicator's floor;
- **alert** only after **three consecutive sessions** in the same direction at
  that level;
- a value whose operating condition never held is **absent**, never zero.

The 5-session rule is deliberate. A single cold week, a different fuel, or a
short drive can move one reading; three consecutive sessions in the same
direction is a trend. A trend is still a heuristic, not a factory limit. A DTC or
a service-manual specification overrides it.

The DPF rows come from service `0x21` (differential pressure, soot, regeneration
count and distance, the ECU's own clogging judgement). Generic OBD on this car
exposes no DPF data at all: `0101` reports PM-filter monitoring unsupported, so
P2002/P2463 can never appear. The health view is the only place the DPF state is
visible without a manufacturer tool.

The extractor reads every finished session in the store once and caches the
vectors in `Application Support/OBDLogger/Health/cache.json`. A scan of 18 real
sessions, including a 129,000-sample trip, takes about three seconds on a Mac
and a few seconds on the phone. A value from an earlier drive keeps its
**observation date**, so a DPF row is not shown as if it came from today's drive.

## What it cannot do

- **It cannot see the hardware.** A cracked hose, a clogged filter and a failing
  pump are inferred from the data; a mechanic confirms. A drifting MAP sensor can
  produce the same boost deficit as a leak, so the notification says *possible*
  and names the likely cause.
- **A fault with no signal is invisible.** A leak before the MAF, a mechanical
  failure, ABS/SRS/body faults and anything the ECU does not expose cannot be
  detected from this data. The new-DTC detector is the catch-all for what the
  ECU itself flags.
- **A small fault below the threshold is invisible to the live detector.** The
  session baseline is the backstop, after enough sessions.
- **It only works while connected and recording.** A drive without the app
  proves nothing.
- **The live thresholds are calibrated on one car.** They are conservative, but
  a different 4N14, a different fuel or a different ambient could sit
  differently. The session baseline adapts per car automatically (it learns the
  median and MAD from that car's own sessions); the live thresholds do not.
  Recalibrate from the archive before trusting a new vehicle.
- **No misfire counters.** This ECU does not expose mode `06`; a misfire is not
  modelled.

## Using it

- **Health** on the main screen opens the baseline. Each row shows the current
  value, the baseline median ± MAD, the number of sessions, and the observation
  date. `learning` is not a fault.
- **Notifications** are the live layer. Allow them on first Connect; the same
  permission covers DPF advisories and health alerts. A notification states the
  measured value, the target and the duration.
- **After a drive**, open Health. If a row is `watch`, note the date and the
  delta; if `alert`, read the session's `health_alert` event for the exact
  numbers. The events are append-only and survive an app crash.
- **The 500 km hose** would have produced a charge-air notification within about
  ten seconds of the first loaded acceleration. That is the standard the rest of
  the detectors are held to.

## Provenance

Every health finding is a **heuristic** derived from this car's data, not a
service-manual limit. The app never presents a trend as a specification, never
commands a repair, and never writes to the ECU. The health roles (boost target,
rail pair, EGR pair, DPF pressure, injector cells, clogging judgement) live in
the vehicle profile, so a different car supplies its own definitions rather than
being decoded with this one's offsets.
