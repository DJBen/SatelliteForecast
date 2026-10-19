# Reusable screenshot moments

These are reviewed historical fixtures from release 1.7.1, not live forecasts. Reuse the **saved TLEs, observer coordinates, dates, and time zones together**. Replacing the TLEs changes the orbit, flags, pass timing, and visibility; regenerate and review if any input changes.

Source of truth: [`1.7.1/screenshots/selection-*.json`](1.7.1/screenshots/). Selection and rendering live in `ScreenSnapshotTests.testAppStoreScreenshots` and `Fixture.storeScreens` in [`ScreenSnapshotTests.swift`](../../SatelliteForecastTests/ScreenSnapshotTests.swift).

## Home screen moments

Home time is independent of the pass-screen time. Each position was checked against the app’s offline geographic lookup to confirm the intended country and land flag. Tiangong is first for Chinese locales; ISS is first for all others.

| Locale | Station | Verified place | Home instant (UTC) |
| --- | --- | --- | --- |
| en-US | ISS | California, US | 2026-09-10 10:11:15 |
| fr-FR | ISS | France | 2026-09-12 19:12:45 |
| es-ES | ISS | Spain | 2026-09-11 01:39:00 |
| pt-BR | ISS | São Paulo, Brazil | 2026-09-10 08:59:15 |
| ru | ISS | Volgograd Oblast, Russia | 2026-09-10 17:41:15 |
| ja | ISS | Japan | 2026-09-10 09:51:00 |
| ko | ISS | South Korea | 2026-09-11 17:09:45 |
| zh-Hans | Tiangong | Anhui, China | 2026-09-12 11:52:30 |

## Pass-screen moments

The UTC and local times below are **pass rise/start**, not the “best view” time displayed in the list. The list displays the highest illuminated point, rounded/formatted to minute precision. Set the list’s reference time to **one hour before rise** (`passForecastDateUTC` in the JSON) so this strong pass is the first upcoming visible row. The detail chart and list must describe the same pass.

| Locale | Rise (UTC) | Rise (local) | Peak illuminated elevation | Observer latitude, longitude | Time zone |
| --- | --- | --- | --- | --- | --- |
| en-US | 2026-09-10 03:34:57 | 2026-09-09 20:34:57 | 55.6° | 37.486743, -122.226560 | America/Los_Angeles |
| fr-FR | 2026-09-12 19:07:21 | 2026-09-12 21:07:21 | 70.8° | 45.764000, 4.835700 | Europe/Paris |
| es-ES | 2026-09-09 19:50:57 | 2026-09-09 21:50:57 | 83.0° | 40.416800, -3.703800 | Europe/Madrid |
| pt-BR | 2026-09-14 07:20:36 | 2026-09-14 04:20:36 | 45.9° | -23.550500, -46.633300 | America/Sao_Paulo |
| ru | 2026-09-13 16:49:51 | 2026-09-13 19:49:51 | 74.1° | 48.708000, 44.513300 | Europe/Volgograd |
| ja | 2026-09-10 09:45:36 | 2026-09-10 18:45:36 | 60.3° | 35.676200, 139.650300 | Asia/Tokyo |
| ko | 2026-09-08 11:18:48 | 2026-09-08 20:18:48 | 86.5° | 37.566500, 126.978000 | Asia/Seoul |
| zh-Hans | 2026-09-13 10:48:51 | 2026-09-13 18:48:51 | 57.4° | 31.230400, 121.473700 | Asia/Shanghai |

## Why these choices work

- Select **highest illuminated elevation**, not geometric culmination alone. A high pass in Earth’s shadow is not an impressive visible pass.
- Require a visible pass with Sun elevation at transit below −10° for stars and the Milky Way. In 1.7.0 an 84° ISS candidate was rejected because twilight hid the stars; the 56° dark-sky pass looked better.
- Prefer above 55° when available; the fixture asserts above 45°. Brazil’s 46° predawn pass is useful because the station emerges from shadow. Japan’s 60° scene also includes the Moon. Korea’s 86° pass is nearly overhead.
- For home geography, scan real propagated positions near the locale’s observing site, then verify the resulting country code. An orbit point close to Shanghai in the selected interval resolves to **Anhui**, so document the actual region rather than claiming Shanghai overhead.
- Longitude normalization matters: satellite coordinates may use 0…360°. Use the shortest longitude delta `((satelliteLongitude - targetLongitude + 540) % 360) - 180` when ranking candidates. Omitting this caused the initial U.S. search to miss California.
- The current home search samples three days from `2026-09-10T01:00:00Z` every 45 seconds. The pass search checks seven-day windows starting at offsets 0, −7, and +7 days, stopping when it finds a suitable pass above 55°. A home timestamp may fall after the best pass; keep their clocks independent.
- Populate both ISS and Tiangong ephemerides in the screenshot forecast client. Otherwise the secondary station incorrectly shows “Location unavailable” in the fixture.

## Orbital inputs

Saved September 13, 2026 TLEs (ISS NORAD 25544; Tiangong NORAD 48274). Displayed name lines omit trailing padding; hashes refer to the original fixture files:

### iss.tle

Source: [`iss.tle`](../../SatelliteForecastTests/Fixtures/AppStore/iss.tle). SHA-256: `661c139623b7fe1824e8886a6cafe450ba2a9bec076977813785cd3834e9a883`.

```text
ISS (ZARYA)
1 25544U 98067A   26256.62713074  .00005522  00000+0  10793-3 0  9997
2 25544  51.6309 222.3825 0004920 137.6518 222.4851 15.49103177585466
```

### tiangong.tle

Source: [`tiangong.tle`](../../SatelliteForecastTests/Fixtures/AppStore/tiangong.tle). SHA-256: `b4f2399969bee7066b5c380a19822fb8fdbe0970842002fa37d292b77839f5fa`.

```text
CSS (TIANHE)
1 48274U 21035A   26256.94440729  .00019023  00000+0  23303-3 0  9994
2 48274  41.4678 143.1320 0002658 276.9556  83.0980 15.59905071307024
```

## Earlier useful scene

Release 1.7.0 used the San Francisco Bay observer `(37.486743, -122.226560)` and the same TLEs, with a reference time of `2026-09-10T01:00:00Z`. The ISS scene rose around September 9 at 20:34 America/Los_Angeles, reaching 56°. Tiangong’s September 10 scene around 20:27 reached 87°. See the [1.7.0 release notes](1.7.0/README.md) and its reviewed captures before reusing; those rounded times are a selection hint, not exact rise timestamps.

## 1.8.0 fifth slot: planetarium

`05-planetarium` uses the same locale observer, time zone, pinned station TLE, and reviewed featured pass as the pass-chart slot. It opens the actual Metal planetarium in Preview at the pass midpoint, with constellation labels/lines enabled and Follow Device off (deterministic simulator). The camera uses 100° field of view, culmination azimuth, and elevation `max(25°, culmination elevation − 30°)` to include more of the sky and horizon while retaining the station. No synthetic sky or composited UI is used.

Capture to `Documentation/AppStore/1.8.0/screenshots`, inspect each full-size dark-mode image, and append it to the inherited four images. The saved `selection-<locale>.json` records reproduce the existing reviewed pass inputs.

### Build 8 refresh

The pass-chart and planetarium captures were regenerated in all eight locales into `1.8.0/build-8/screenshots/`. Each new selection JSON exactly matches the previous reviewed locale fixture: observer, time zone, featured pass, and pinned TLE inputs are unchanged. Dark native iPhone 17 Pro Max captures show the adaptive Chart/Planetarium buttons, New York celestial labels, bright-star names, and fading peripheral constellation labels. The other three screenshot slots remain unchanged. Review contact sheets are aids only; upload the native 1320 × 2868 PNGs.

## 2.0.0 slots

- `01-forecast` now shows the observation home: the reviewed featured pass from the
  pass-screen table is the hero card, with the forecast clock one hour before its
  rise (`passForecastDateUTC`). The other station contributes only passes that rise
  after the featured one, so the hero is always the catalogued pass. The sky
  preview is frozen at 58% by the snapshot environment.
- `04-satellites` shows the Satellites tab with the station video cards on top.
  Their "Over …" label uses the home instant from the table above, so the
  geography matches the earlier overview captures.
- `06-widgets` is a Home Screen capture of the medium and large widgets. It is
  produced by `scripts/capture-widget-home-screenshots.py`, which switches the
  simulator's system language, region, time zone (via `SIMCTL_CHILD_TZ` on boot)
  and simulated location to the locale's observer, lets the app write the widget
  forecast, reboots so SpringBoard opens on the widgets page, and captures at 9:41.
  The widget data is the **live** forecast for that observer at capture time, not
  the historical moment, so times and elevations differ between captures. The
  simulator's first Home Screen page must already hold the two widgets. Two fixes
  were needed for localized widgets: `WidgetStrings` must match `fr_FR`-style
  identifiers, and the widget extension's Info.plist must declare
  `CFBundleLocalizations`, or SpringBoard treats the extension as English-only and
  the app name under the widget stays untranslated.

## 2.0.0 build 20 refresh

All eight pinned selection records were reused unchanged for the replacement submission.
The new native dark-mode captures live in `2.0.0/build-20/screenshots/`; widget images
are regenerated using the current forecast. The Chinese installed app and store name
is now **天宫过境**. Capture runners disable parallel testing and diagnostic collection
to avoid Xcode 27 hanging after a completed locale.

## 2.1.0 home weather refresh

Only `01-forecast` was regenerated, in all eight locales, into
`2.1.0/screenshots/`. Every new selection JSON exactly matches the reviewed
`2.0.0/build-20/screenshots/` record: observer, time zone, clocks, featured pass and
pinned TLE inputs are unchanged. Native dark iPhone 17 Pro Max images remain
1320 × 2868.

Historical weather cannot be requested from the future-only forecast API. The
capture injects illustrative 16°C / PartlyCloudy / daylight=false weather with
timestamps at the fixture clock into the actual `HomeWeatherModel`. It is a UI
fixture, not a measured or reconstructed historical forecast. English uses 61°F;
the other locales format Celsius. Long location labels use the shipped one-line
icon/temperature fallback; shorter labels also show the localized condition.
The weather fixture and checksums are recorded in
`2.1.0/screenshot-verification.json`. These captures initially accompanied internal-only
TestFlight build 23. The later App Store preparation for build 24 uploaded them in all
eight locales, retaining the other five public images and the widget-first gallery
order. `2.1.0/build-24/screenshot-sources.json` records exact source paths and hashes;
its screenshot folders use relative symlinks to the reviewed PNGs. No moment inputs
or weather fixture values changed.

## 2.1.1 build 29 Alarms refresh

Regenerate `01-forecast`, `02-pass-chart`, `03-pass-list` and `04-satellites` in all
eight locales into `2.1.1/build-29/screenshots/` to show the fourth Alarms tab and
manual alarm toolbar. Preserve the reviewed `2.0.0/build-20` selection records,
including each observer, time zone, featured pass, clocks and pinned TLEs. Use the
same illustrative weather fixture as 2.1.0. Retain the reviewed planetarium and
widget PNGs through relative symlinks, with provenance in
`inherited-screenshot-sources.json`. Keep the widget-first gallery order.

Review the unselected bell on pushed pass-detail screens as well as root tabs:
SwiftUI may otherwise substitute a filled symbol in the native tab bar. Build 29
uses a resolved template bitmap to preserve the outlined unselected bell. The
existing English “Peak elevation” caption in non-English pass lists remains a
localization follow-up; the added navigation controls are localized.

## 2.2.0 build 31 native iPad refresh

All six slots were captured in dark mode at 2064 × 2752 on iPad Pro 13-inch
(M5), for all eight locales. Every selection record exactly matches the reviewed
build-20 record; observers, time zones, clocks, featured passes and pinned TLEs
are unchanged. Home retains the illustrative weather fixture above. Widgets
use current live observer-specific forecasts, including Brazil's genuine
completed no-visible-pass state at capture time.

Use the widget-first iPhone order and the required 13-inch iPad display set.
All 48 uploaded images were individually reviewed and verified by ordered
checksums and COMPLETE processing states. The inherited iPhone sets are
unchanged. Evidence remains outside Git at
`~/Library/Caches/SatelliteForecast/AppStore/2.2.0/2026-10-13-ipad/`;
the release status and capture guidance are in
[build 31's review notes](2.2.0/build-31/README.md) and the publishing guide.

## 2.2.1 build 32 patch

The patch retains all six reviewed screenshot slots for both iPhone and iPad in
all eight locales. Remote comparison confirms the same ordered filenames, sizes,
checksums and asset tokens as public 2.2.0; all 96 assets are COMPLETE. No observer,
clock, time zone, weather fixture or pinned TLE inputs changed. The patch-specific
shadow and annotation review uses separate developer captures recorded in
[the trajectory review](../DesignReview/ShadowTrajectories-2026-10-18.md). Remote
inventories remain in `~/Library/Caches/SatelliteForecast/AppStore/2.2.1/build-32/`.
