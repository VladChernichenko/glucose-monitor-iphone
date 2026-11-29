# Manual Glucose Fallback Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** When the CGM is silent, the newest glucometer value logged in a note becomes the dashboard's "now" and the forecast's starting point; the CGM takes over again automatically when it's back.

**Architecture:** One pure selection function in `AppState` (`glucoseSource`) decides CGM vs manual; every consumer (dashboard headline, forecast request, chart forecast, widget/Siri value and time, watch strip) reads `currentGlucoseSource` instead of its own fallback rule. iOS only.

**Tech Stack:** Swift / SwiftUI, XCTest, xcodebuild.

**Spec:** `docs/superpowers/specs/2026-11-29-manual-glucose-fallback-design.md`

## Global Constraints

- Manual value = newest note with `glucoseValue` (mmol/L) whose `timestamp` is within the last **4 h**.
- Manual wins only if it is **newer than the last CGM reading** AND the CGM is silent: no reading, or newest reading older than **15 min**.
- Otherwise the CGM is the source exactly as today (any age for the dashboard and forecast request).
- Dashboard caption for manual: `Manual · <relative time> ago`; no trend arrow.
- No backend change. (Checked: backend forecast snapshots are taken on note save from server data, not from the value the app sends, so manual anchors don't reach twin learning.)
- Run only the involved tests (project rule), not the full suite.

## Review Focus

1. Sensor back: a fresh CGM reading (< 15 min) newer than the manual note must flip the dashboard back to CGM with no user action — test `testFreshCgmWinsOverNewerManual` / `testCgmReturnsAfterManual` (Task 1).
2. Sensor silent but the glucometer value is *older* than the last CGM reading — must stay CGM, not jump back to an older value — `testManualOlderThanLastCgmKeepsCgm` (Task 1).
3. Glucometer value older than 4 h with a dead sensor — no manual override; behaves as today — `testManualOutsideFourHoursIsIgnored` (Task 1).
4. Widget/Siri dated by the manual measurement time, not the old CGM sample — `testManualSourceDatesTheValueByTheNote` (Task 1).
5. Stale-data flag set while manual is the source: forecast line, late-protein banner and watch strip must show — `testWatchStripShownForManualSourceDespiteStaleLibre` (Task 2).

---

### Task 1: Source selection in `AppState` + forecast request + widget time

**Files:**
- Modify: `GlucoseMonitor/AppState.swift` (`currentGlucoseMmolForAPI` ~L230, `glucoseValueTime` ~L247, `latestManualGlucose` ~L261, `persistWidgetSnapshot` ~L504, `refreshCalculations` ~L574)
- Test: `GlucoseMonitorTests/WidgetValueTimeTests.swift` (add cases; rewrite the `glucoseValueTime` ones for the new signature)

**Interfaces:**
- Produces (all in `AppState.swift`):
  - `enum GlucoseSource: Equatable { case cgm(mmol: Double, time: Date?); case manual(mmol: Double, time: Date) }` with `var mmol: Double` and `var isManual: Bool`
  - `static let cgmSilenceThreshold: TimeInterval = 15 * 60`
  - `static let manualGlucoseWindow: TimeInterval = 4 * 3600`
  - `static func glucoseSource(cgmMmol: Double?, cgmTime: Date?, manualMmol: Double?, manualTime: Date?, now: Date) -> GlucoseSource?`
  - `var currentGlucoseSource: GlucoseSource?` (feeds `currentReading` converted to mmol + `latestManualGlucose`, `now: Date()`)
  - `static func glucoseValueTime(source: GlucoseSource?, cgmTimestamp: Date?, newestHistoryTime: Date?, now: Date) -> Date` (replaces the old `manualTimestamp:` signature)

- [ ] **Step 1: Write the failing tests** in `WidgetValueTimeTests.swift` (reuse its `now` / `ago(_:)` helpers):

```swift
func testFreshCgmWinsOverNewerManual() {
    let s = AppState.glucoseSource(cgmMmol: 7.0, cgmTime: ago(10), manualMmol: 9.0, manualTime: ago(5), now: now)
    XCTAssertEqual(s, .cgm(mmol: 7.0, time: ago(10)))
}
func testSilentCgmAndNewerManualUsesManual() {
    let s = AppState.glucoseSource(cgmMmol: 7.0, cgmTime: ago(40), manualMmol: 9.0, manualTime: ago(5), now: now)
    XCTAssertEqual(s, .manual(mmol: 9.0, time: ago(5)))
}
func testCgmSilentJustOver15MinUsesManual() {
    let s = AppState.glucoseSource(cgmMmol: 7.0, cgmTime: ago(16), manualMmol: 9.0, manualTime: ago(1), now: now)
    XCTAssertEqual(s, .manual(mmol: 9.0, time: ago(1)))
}
func testManualOlderThanLastCgmKeepsCgm() {
    let s = AppState.glucoseSource(cgmMmol: 7.0, cgmTime: ago(40), manualMmol: 9.0, manualTime: ago(60), now: now)
    XCTAssertEqual(s, .cgm(mmol: 7.0, time: ago(40)))
}
func testNoCgmUsesManual() {
    let s = AppState.glucoseSource(cgmMmol: nil, cgmTime: nil, manualMmol: 9.0, manualTime: ago(90), now: now)
    XCTAssertEqual(s, .manual(mmol: 9.0, time: ago(90)))
}
func testManualOutsideFourHoursIsIgnored() {
    let s = AppState.glucoseSource(cgmMmol: 7.0, cgmTime: ago(300), manualMmol: 9.0, manualTime: ago(241), now: now)
    XCTAssertEqual(s, .cgm(mmol: 7.0, time: ago(300)))
    XCTAssertNil(AppState.glucoseSource(cgmMmol: nil, cgmTime: nil, manualMmol: 9.0, manualTime: ago(241), now: now))
}
func testCgmReturnsAfterManual() {
    // Fingerstick 30 min ago while sensor was down; sensor now sends a 2-min-old reading.
    let s = AppState.glucoseSource(cgmMmol: 6.5, cgmTime: ago(2), manualMmol: 9.0, manualTime: ago(30), now: now)
    XCTAssertEqual(s, .cgm(mmol: 6.5, time: ago(2)))
}
func testManualSourceDatesTheValueByTheNote() {
    let t = AppState.glucoseValueTime(source: .manual(mmol: 9.0, time: ago(20)), cgmTimestamp: ago(25),
                                      newestHistoryTime: ago(25), now: now)
    XCTAssertEqual(t, ago(20))
}
```

Rewrite the five existing `glucoseValueTime` tests for the new signature: CGM source → its CGM timestamp; `nil` source → `cgmTimestamp ?? newestHistoryTime ?? now`. Drop `testStaleCgmWithFingerstickDatesTheValueByTheNote` (manual at 120 min is older than CGM at 45 min, so the rule now keeps CGM; covered by `testManualOlderThanLastCgmKeepsCgm`).

- [ ] **Step 2: Run to verify they fail** (compile error: `glucoseSource` undefined)

```bash
cd glucose-monitor-iphone && xcodebuild test -scheme GlucoseMonitor -project GlucoseMonitor.xcodeproj -destination 'platform=iOS Simulator,name=iPhone 16,OS=18.3.1' -derivedDataPath /tmp/gm-derived CODE_SIGNING_ALLOWED=NO -only-testing:GlucoseMonitorTests/WidgetValueTimeTests > /tmp/gm-test.log 2>&1; echo $?; grep -E "error:|Test Suite .* (passed|failed)|\*\* TEST" /tmp/gm-test.log | head -20
```
Expected: non-zero exit, `error:` about `glucoseSource`.

- [ ] **Step 3: Implement**
  - `GlucoseSource`, the two constants, `glucoseSource(...)`: manual applies when `manualTime >= now - manualGlucoseWindow` and (`cgmTime == nil` or (`cgmTime < now - cgmSilenceThreshold` and `manualTime > cgmTime`)); else `.cgm` if `cgmMmol != nil`; else `nil`. A `cgmMmol` with `cgmTime == nil` counts as CGM, same as today.
  - `latestManualGlucose` uses `manualGlucoseWindow`.
  - `currentGlucoseSource`.
  - `glucoseValueTime(source:cgmTimestamp:newestHistoryTime:now:)`; update its call in `persistWidgetSnapshot`.
  - `currentGlucoseMmolForAPI()`: `.manual` → its mmol; `.cgm` → its mmol only if the CGM time is within 30 min (keeps today's widget/Siri cutoff); else `nil`.
  - `refreshCalculations()`: `let mmol = currentGlucoseSource?.mmol` (replaces the inline CGM-else-notes block).
  - Switch-back: confirm every sync path that sets `currentReading` (LLU ~L681, Nightscout ~L543) is followed by `refreshCalculations()`; add the call where it isn't, so the forecast re-anchors on the CGM as soon as it's back.
  - Remove `effectiveManualGlucoseMmol` if Task 2 leaves it unused (it is only read in `ContentView`).

- [ ] **Step 4: Run Step 2's command.** Expected: exit 0, `** TEST SUCCEEDED **`.

- [ ] **Step 5: Commit**

```bash
git add GlucoseMonitor/AppState.swift GlucoseMonitorTests/WidgetValueTimeTests.swift
git commit -m "Glucometer value drives the forecast when the sensor is silent"
```

### Task 2: Dashboard, chart forecast, watch strip

**Files:**
- Modify: `GlucoseMonitor/ContentView.swift` (branches at ~L794 and ~L873; chart at ~L1102–1108)
- Modify: `GlucoseMonitor/WatchStrip.swift:17`
- Test: `GlucoseMonitorTests/WidgetValueTimeTests.swift` (watch-strip case) — or the existing watch-strip test file if one exists (`grep -l watchStrip GlucoseMonitorTests`)

**Interfaces:**
- Consumes: `AppState.currentGlucoseSource`, `GlucoseSource.isManual`, `latestManualGlucose` (Task 1).
- Produces: `var forecastHiddenForStaleData: Bool { libreDataStale && !(currentGlucoseSource?.isManual ?? false) }` on `AppState`.

- [ ] **Step 1: Write the failing test**

```swift
func testWatchStripShownForManualSourceDespiteStaleLibre() {
    // AppState with: libreDataStale = true, a note glucoseValue 9.0 at now-5min, currentReading 60 min old,
    // calculations with a known watch strip, calculationsFetchedAt = Date().
    // Build the fixture the way the existing watch-strip tests do.
    XCTAssertFalse(state.forecastHiddenForStaleData)
    XCTAssertNotNil(state.watchStrip(at: Date()))
}
```

- [ ] **Step 2: Run** with `-only-testing:` for that test (same command as Task 1). Expected: compile failure on `forecastHiddenForStaleData`.

- [ ] **Step 3: Implement**
  - `AppState.forecastHiddenForStaleData` as above; `watchStrip(at:)` guards on `!forecastHiddenForStaleData` instead of `!libreDataStale`.
  - `ContentView`: put the manual branch **before** the CGM branch, conditioned on `appState.currentGlucoseSource?.isManual == true` with `latestManualGlucose`. Show `manual.value` converted to `appState.preferredGlucoseUnit` (`convertGlucose`), no trend arrow, caption `Text("Manual · ") + Text(manual.timestamp, style: .relative) + Text(" ago")`. The CGM branch stays as is.
  - Chart: `prediction: appState.forecastHiddenForStaleData ? [] : ...`, and the late-protein banner uses `!appState.forecastHiddenForStaleData`.

- [ ] **Step 4: Run** the new test and `WidgetValueTimeTests` together; then a simulator build:

```bash
cd glucose-monitor-iphone && xcodebuild -scheme GlucoseMonitor -project GlucoseMonitor.xcodeproj -destination 'platform=iOS Simulator,name=iPhone 16,OS=18.3.1' -derivedDataPath /tmp/gm-derived CODE_SIGNING_ALLOWED=NO build > /tmp/gm-build.log 2>&1; echo $?; grep -c "BUILD SUCCEEDED" /tmp/gm-build.log
```
Expected: tests pass; exit 0 and `1`.

- [ ] **Step 5: Visual check in the simulator** — log a note with a glucose value while the CGM reading is > 15 min old (or none): headline shows that value with `Manual · … ago`, forecast line visible. Screenshot.

- [ ] **Step 6: Commit**

```bash
git add GlucoseMonitor/ContentView.swift GlucoseMonitor/WatchStrip.swift GlucoseMonitor/AppState.swift GlucoseMonitorTests/
git commit -m "Dashboard shows the glucometer value as now while the sensor is down"
```
