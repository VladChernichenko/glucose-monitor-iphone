# Manual glucose as "now" when the sensor is down — design

## Intent
When the CGM sensor is broken or unavailable, the user measures with a glucometer and logs the
value in a note. That value should become the dashboard's "now" and the starting point of the
forecast. It is approximate, and that is accepted. When the sensor comes back, it takes over
automatically.

## Today
- `ContentView.swift:794` shows `currentReading` of any age; the manual branch (`:873`) only runs when
  there is no CGM reading at all.
- `AppState.refreshCalculations()` sends the CGM value of any age to `POST /api/glucose-calculations/`.
- `currentGlucoseMmolForAPI()` (widget/Siri) uses a 30 min CGM cutoff, so the three disagree.
- While `libreDataStale` is set the forecast line and numbers are hidden.

## Rule (agreed)
A glucometer value (newest note `glucoseValue` within the last 4 h) is the "now" source when:
- it is **newer than the last CGM reading**, and
- the **CGM has been silent for more than 15 min** (no reading, or the newest is older than 15 min).

Otherwise the CGM is the source, exactly as today. Once a CGM reading is under 15 min old, it wins
again; no user action is needed.

## Approaches
1. **One source-selection function in `AppState` used everywhere (chosen).** Dashboard headline,
   forecast request, chart forecast, widget and Siri all ask it. This fixes the existing mismatch.
2. Patch each screen. Rejected: the three different fallback rules are the cause of the bug.
3. Backend picks the value from notes. Rejected: changes the API contract for no gain, since the
   app already holds the notes.

## Design
- `AppState`: a pure, testable `static func glucoseSource(cgm:, manual:, now:)` returning
  `.cgm(value, time)` / `.manual(value, time)` / `nil`, plus a `currentGlucoseSource` property.
  `refreshCalculations()`, `currentGlucoseMmolForAPI()` and `glucoseValueTime(...)` use it.
- Dashboard: the manual branch is chosen when the source is `.manual`, even if an old CGM reading
  exists. It shows the measured value, no trend arrow, and the caption "Manual · 25 min ago".
- Forecast: when the source is `.manual`, the forecast line and numbers are shown even if
  `libreDataStale` is set (stale CGM no longer hides a forecast that isn't built from CGM).
- Refresh: logging or deleting a glucose note already refreshes calculations; a CGM reading that
  arrives refreshes them too, so the switch back happens on the next sync.
- iOS only; no backend change.

## Non-goals
- Back-dating the forecast anchor to when the glucometer value was measured. The backend anchors at
  "now"; an hour-old value is treated as current. Accepted inaccuracy.
- Trend from glucometer values.
- Calibrating the CGM with glucometer values.

## My calls (correct if wrong)
- 15 min silence threshold and 4 h manual window (4 h is the existing one).
- "Now" shows the measured value, not the prediction-path value at now (`effectiveManualGlucoseMmol`),
  because the path is anchored at the same value and adds nothing.
- Watch strip follows the same source.

## Left to the builder
- (Resolved) Forecast snapshots are taken server-side on note save from server data, not from the
  value the app sends, so manual anchors don't reach twin learning. No backend flag needed.
- Unit tests for `glucoseSource` (sensor fresh, sensor silent + newer manual, manual older than last
  CGM, nothing within 4 h, sensor back) and for `glucoseValueTime`.
