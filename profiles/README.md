# Vehicle profiles

A profile is the main thing you need to support a new vehicle. The code is a
generic engine; **manufacturer-specific decoding knowledge lives in these JSON
files**. The built-in resource must still be registered in `ProfileCatalog` and the
app project; that allow-list is deliberate, so a stray JSON file cannot become a
vehicle candidate.

That is deliberate. It means:

- adding a car is a data change, not a code change
- a Python or Android port can reuse the same profiles unchanged
- corrections are reviewable as a small, readable diff

## Layout

```
profiles/
  <manufacturer>/<model>-<year>-<engine>.json
```

Examples:

```
profiles/mitsubishi/outlander-2016-4n14.json
profiles/mitsubishi/triton-2019-4n15.json
```

## Schema

### Top level

| Field | Type | Required | Meaning |
|---|---|---|---|
| `schemaVersion` | int | yes | currently `1` |
| `id` | string | yes | stable unique id, e.g. `mitsubishi-outlander-2016-4n14` |
| `manufacturer` | string | yes | `Mitsubishi` |
| `model` | string | yes | `Outlander` |
| `year` | int | yes | model year |
| `engine` | string | yes | engine code and description |
| `market` | string | no | ISO-ish market code, e.g. `AU` |
| `calibrationIDs` | string[] | no | exact ECU software identifiers for matching |
| `vinPrefixes` | string[] | no | known VIN prefixes for auto-identification |
| `identity` | object | no | live-data evidence rules for identification |
| `service` | object | yes | which diagnostic services the ECU implements |
| `transport` | object | no | ELM protocol and module headers |
| `standard` | array | no | standard OBD signals and scaling |
| `notes` | string[] | no | caveats a human needs to know |
| `roles` | object | no | optional meanings used by app features |
| `blocks` | array | no | manufacturer-specific data blocks |

### `service`

```json
{
  "readByLocalIdentifier": "21",
  "readByIdentifier": null
}
```

`readByIdentifier` is `null` when the ECU does not implement service `0x22`.
This matters: on the Outlander, `0x22` returns NRC `0x11` (service not
supported), so probing it wastes time. Record what you found, not what you
expected.

### `transport`

Tells the app how to talk to this vehicle at all. Optional; absent means the
adapter is left on auto-detect and no module-specific DTC scan is attempted.

```json
"transport": {
  "elmProtocol": "6",
  "description": "ISO 15765-4 (CAN 11/500)",
  "modules": [
    { "name": "ECM", "requestHeader": "7E0", "responseHeader": "7E8" },
    { "name": "TCM", "requestHeader": "7E1", "responseHeader": "7E9" }
  ]
}
```

`elmProtocol` is the `ATSP` value: `"6"` pins CAN 11/500, `"0"` or absent means
auto-detect. Pinning saves seconds per connection but will fail on a vehicle
using a different bus, so leave it at `"0"` unless you have confirmed the
protocol.

### `standard`

The standard OBD-II signals to poll, described as data. No decoding code is
needed per PID: `value = raw * factor + offset`, read big-endian over `bytes`
(1 or 2).

```json
{ "pid": "23", "name": "Fuel rail pressure", "unit": "bar",
  "bytes": 2, "factor": 0.1, "offset": 0, "decimals": 1 }
```

This is what makes the tool work on a car it has never seen: a profile that lists
PIDs `05`, `0C`, `0D` with their scaling will display them, with no code change.

### `roles`

Optional named meanings let the app present a profile without hard-coding a
manufacturer's item numbers. A profile without roles remains decodable, but
features that need one (odometer, DPF summary, priority polling) stay absent.

```json
"roles": {
  "highlights": [119, 148, 155, 156],
  "priorityLIDs": ["10", "4F"],
  "tripSnapshotLIDs": ["03", "10", "11", "12"],
  "odometer": { "lid": "03", "itemNumber": 145 },
  "dpfTemperature": { "lid": "10", "itemNumber": 119 },
  "sootByAccumulation": { "lid": "11", "itemNumber": 155 },
  "sootByPressure": { "lid": "11", "itemNumber": 156 },
  "regenerationCount": { "lid": "12", "itemNumber": 148 },
  "regenerationMode": { "lid": "12", "itemNumber": 116 },
  "ambientTemperature": { "lid": "02", "itemNumber": 43 },
  "distanceSinceRegeneration": { "lid": "11", "itemNumber": 154 },
  "regenerationDistanceThreshold": { "lid": "16", "itemNumber": 196 },
  "sootThreshold": { "lid": "16", "itemNumber": 194 },
  "regenerationRemainingTime": { "lid": "58", "itemNumber": 318 },
  "railPressure": { "lid": "4C", "itemNumber": 63 },
  "railPressureTarget": { "lid": "4C", "itemNumber": 64 },
  "egrPosition": { "lid": "47", "itemNumber": 16 },
  "egrTarget": { "lid": "47", "itemNumber": 17 },
  "dpfPressure": { "lid": "10", "itemNumber": 120 },
  "boostTarget": { "lid": "4F", "itemNumber": 217 },
  "dpfCloggingJudgement": { "lid": "2A", "itemNumber": 545 },
  "injectorLearningItems": [78, 79, 80, 81, 82, 83, 84, 85, 86, 87,
                            88, 89, 90, 91, 92, 93, 94, 95, 96, 97]
}
```

Roles include a LID because item numbers are not guaranteed to be globally unique.
`ambientTemperature` is the vehicle's own outside-air sensor. Without it the app
falls back to intake air (`010F`) at connect, which is only ambient while the
engine and engine bay are cold.

The last four roles drive the DPF advisories. `distanceSinceRegeneration` and
`regenerationDistanceThreshold` are compared first, because this car reaches its
750 km distance trigger long before the 9.3 g/L soot threshold; `sootThreshold`
is the fallback. The app posts a local notification at 90 % of either threshold
(about 75 km or 0.9 g/L of warning) and again when a regeneration starts, finishes
or is interrupted. The values are the ECU's own; the app never triggers anything.

The final group supplies the engine-health indicators. `railPressure` and its
target are compared from the **same response frame**, and so are the EGR pair, so
the error describes one instant rather than two samples minutes apart.
`dpfPressure` is read at a steady 2000 rpm / 60 g/s reference point.
`boostTarget` is the ECU's own boost demand; its block is in `priorityLIDs` so the
live leak detector can compare demand with manifold pressure every cycle, and the
same deficit is a session indicator. Each item in `injectorLearningItems` gets its
own baseline, because a drift points at one injector and pressure.
`dpfCloggingJudgement` is the ECU's own restriction flag: any non-zero value
posts a notification once. A profile without these roles simply has no health
rows and no live boost/DPF-clogging detector; the standard sensors still feed the
cooling, charging and new-code detectors. See [`docs/health.md`](../docs/health.md)
for the thresholds.

### `calibrationIDs` and `vinPrefixes`

The two identity routes. `calibrationIDs` is the sharpest — byte layouts follow the
ECU software version — and `vinPrefixes` is the fallback when the calibration ID
cannot be read. The longest matching VIN prefix wins.

There is no picker and no assumption route: a profile without either field can only
be matched by live-data agreement, described below.

### `identity`

What the app needs to recognise this car **without** a VIN or calibration read,
which is the normal case when the ECU was asleep at connect. The app decodes the
declared manufacturer items with this profile and compares them with values the
ECU reports independently over standard OBD. A wrong byte layout cannot pass.

```json
"identity": {
  "probeLIDs": ["01", "02", "03"],
  "discriminators": [
    { "itemNumber": 2, "sameAsPID": "0C", "tolerance": 50,
      "weight": 0.5, "required": true, "minimumStandard": 400 },
    { "itemNumber": 7, "sameAsPID": "05", "tolerance": 5, "weight": 0.3 }
  ],
  "plausibility": [
    { "itemNumber": 145, "min": 100, "max": 2000000, "weight": 0.2 }
  ]
}
```

| Field | Meaning |
|---|---|
| `probeLIDs` | local identifiers to read for evidence; keep it to a few blocks |
| `discriminators[].itemNumber` | a manufacturer item this profile decodes |
| `discriminators[].sameAsPID` | the standard PID reporting the same quantity |
| `discriminators[].tolerance` | how close the two must be to count as agreement |
| `discriminators[].weight` | contribution to the score, out of 1.0 |
| `discriminators[].required` | must agree before the profile can be applied |
| `discriminators[].minimumStandard` | below this the comparison proves nothing (engine off reads 0 rpm) |
| `plausibility[]` | a range check with no reference value; corroborates only |

Rules that matter:

- **At least one discriminator must be `required`.** Without one the profile can
  never be applied by agreement.
- **Engine speed is the right required discriminator** because it changes fast: a
  wrong byte cannot track it. Coolant is too slow to decide on its own.
- `minimumStandard` exists because with the engine off every layout "agrees" on
  zero rpm.
- Agreement must hold for three consecutive probes, so a single lucky byte is not
  enough.
- A `sameAsPID` that the profile does not poll cannot be a reference.

The app only displays manufacturer data after a profile is applied, so a profile
that never matches costs nothing but a few probes.

`transport`, `standard`, `notes`, `roles` and `blocks` are optional. Without them
the app uses a generic baseline, auto-detects the protocol, and filters the list
to whatever the car reports supporting — so an incomplete profile is a degraded
result, never a broken one.

### `blocks`

Each block is one request, keyed by its local identifier.

```json
{
  "lid": "11",
  "parameters": [
    {
      "itemNumber": 155,
      "name": "Soot loading by summation",
      "byte": 4,
      "length": 1,
      "factor": 0.05,
      "offset": 0,
      "unit": "g/L",
      "observed": { "raw": 52, "value": 2.6 },
      "unavailableRaw": [230]
    }
  ]
}
```

| Field | Meaning |
|---|---|
| `lid` | local identifier, hex string, one byte |
| `byte` | **absolute offset within the response frame**, counting the `0x61` service byte and the LID |
| `length` | width in bytes, big-endian |
| `factor`, `offset` | `value = raw * factor + offset` |
| `unit` | engineering unit; omit when unknown rather than guessing |
| `observed` | optional evidence from a real capture: the raw byte and the value **under the emitted factor/offset** |
| `unavailableRaw` | optional list of raw values that mean **no measurement** — omit the parameter instead of showing the number |

#### Sentinels are not readings

Some fields are pinned at a value the ECU uses for "not fitted" or "not set". On
the Outlander, raw `230` decodes to 950 °C on an NTC input the car does not have,
and on the stored-maximum fields; the live temperatures in the same block read
normally and the regeneration history peaks at 620–720 °C, so 950 is not a
measurement. Listing the raw value in `unavailableRaw` makes the app drop the
parameter rather than display a fabricated number. If the sensor starts reading
a real value, the parameter reappears on its own.

#### The `byte` convention is not obvious

Offsets are **absolute in the frame**, not relative to the data payload. For a
response `61 11 14 1F 34 06 1D`, byte `4` is `0x34`.

This was established by falsification, not assumption. On the Outlander,
item 1 (battery voltage) decodes to 12.3 V only under absolute indexing, and
item 2 (engine revolution) decodes to 0 rpm with the engine off. Data-relative
indexing yields 0.0 V and 1625 rpm — both wrong. If your vehicle disagrees,
record which convention you verified and why.

## Adding a vehicle

1. Get the vehicle's diagnostic data-list definitions. For Mitsubishi this means
   a decrypted MUT-III SE database; other manufacturers differ.
2. Sweep the identifier space to learn which service and identifiers answer.
   `Probe --sweep-only --service 21` for a one-byte identifier space.
3. Generate or hand-write the profile. For Mitsubishi:

   ```bash
   python3 tools/generate_profile.py \
     --ecu  <decrypted>/DiagDB/Ecu/<ECU>.exdf \
     --lang <decrypted>/DiagDB/DiagLangH.exdf \
     --capture Probe/results/<run>/probe.json \
     --out profiles/mitsubishi/<vehicle>.json
   ```

4. **Validate every parameter against a known physical value before trusting
   it.** A coolant reading of 39 °C while the dash shows 39 °C is proof; a
   plausible-looking number is not. The loader validates lengths, LIDs, scaling
   and `observed` arithmetic, but it cannot prove the sensor meaning.
5. Open a pull request with the profile and a short note describing how you
   validated it.

## What not to commit

Do not commit manufacturer diagnostic software, decrypted databases, or bulk
extracted dumps. Only the profile — identifiers, offsets, scaling and item
names — belongs in this repository. See `docs/protocol-notes.md`.
