# Shadow trajectory regression

The September 27 Moonstone palette change (`2abcf30b`) brought the dark shadow
path color close to the sunlit color. The normal pass chart also disabled the
legacy all-events annotation layer, hiding its shadow labels along with the
rise, set and culmination labels. Illumination calculations remained present.

The chart now keeps distinct sunlit and shadow colors at every size. Shadow
segments are additionally dashed, with rings at entry/exit boundaries, shared by
the app and widget renderer. Boundary segments follow the pass model's last lit
sample for entry and first lit sample for exit.

Shadow labels are independent of the all-events setting. They appear when the
chart's smaller dimension is at least 280 pt; smaller thumbnails keep their
colors, dashes and markers. Normal charts use compact localized labels with
leader lines; expanded charts also include the horizon events. Label times
truncate fractional seconds consistently with the event table, avoiding an ICU
rounding discrepancy near whole-second Julian dates.

Validation: 62 targeted tests passed on iPhone 17 Pro Max / iOS 27, including
rendered path colors, shadow gaps, boundary rings, palette separation, timestamp
formatting, existing forecast behavior and the opt-in native capture review.
Reviewed five final dark captures: ISS and Tiangong entering/exiting shadow,
plus 230 pt and 280 pt charts showing the label cutoff. The fixed TLEs are in
the existing App Store fixtures; exact selected observers and times are recorded
in the local capture manifest. The initial before captures finished before the
background sky loaded, so their full-sky pixels are not comparable baselines.

Reproduce with a booted simulator and an explicit directory outside Git:

```sh
python3 scripts/capture-shadow-trajectories.py \
  --output ~/Library/Caches/SatelliteForecast/UX/2026-10-18/shadow-trajectories \
  --phase after
```

Evidence, manifests and build/delivery logs remain in that local cache. The test
runner restores the test plan and does not replace screenshot baselines.

The latest Debug app was rebuilt and relaunched in the simulator, and built and
installed on Sihao’s iPhone. The first device connection attempt reset; the
retry installed successfully. Device launch was denied because the phone was
locked. No store upload or release was performed.

## Live orbit globe follow-up

Removed the pass list's collapsed-by-default disclosure and its state. The globe
is always expanded. The subsequent copy adjustment removes the "Live orbit globe"
section heading entirely. The existing native
layout capture test passed; reviewed dark 440 × 956 pt and 375 × 667 pt phone
canvases with the complete globe visible above the passes. Evidence is in
`~/Library/Caches/SatelliteForecast/UX/2026-10-18/live-orbit-globe/`.
Simulator and device Debug builds succeeded; the latest app was relaunched in
the simulator and installed on Sihao’s iPhone. Device launch remains blocked by
the lock screen.

The final heading-free layout passed the native dark phone capture check, with
evidence in `~/Library/Caches/SatelliteForecast/UX/2026-10-18/orbit-globe-no-heading/`.
Its latest Debug build installed and launched successfully on Sihao’s iPhone.

## Shared highest-point and shadow annotations

The planetarium and sky chart now share localized shadow entry/exit and
highest-point labels, including elevation and time at the true culmination.
The normal chart shows highest-point labels from 280 pt upward; thumbnails keep
the path's illumination colors and boundary markers.

Label boxes are tested against complete projected pass segments, other label
boxes, and planet disks/names. Chart boxes also stay inside the horizon circle,
clear of the compass markings. Pass labels reserve their positions before star
and constellation names are placed. The live chart position uses the same
collision rules. Crowded/offscreen annotations can be omitted when no position
fits. Chart arrows are 25% smaller: 12 pt on normal/detailed charts and 6 pt on
previews. The planetarium creates its annotation textures once per pass; camera
projection and collision decisions remain in its renderer.

Reproduce native chart captures and direct Metal readbacks with:

```sh
python3 scripts/capture-shadow-trajectories.py \
  --output ~/Library/Caches/SatelliteForecast/UX/2026-10-18/pass-label-placement \
  --phase after --planetarium
```

The runner produces a local gallery and preserves the checked-in test plan.

Final verification: 69 targeted tests passed. Reviewed all 12 dark captures
(six native chart canvases and six Metal planetarium frames), including both
stations entering/exiting shadow, highest points, the 230/280 pt cutoff, and a
live chart position beside the static pass annotations. Capture assertions also
require every shadow/highest event to remain placed at 280 and 338 pt for all
four station moments. Both Debug builds succeeded; the simulator was relaunched
and the latest iPhone build installed. iPhone launch is blocked by its lock screen.

## Patch delivery

These changes are included in 2.2.1 (32), submitted October 18 Pacific with
automatic release after approval. The full release suite passed 179 tests,
with 3 optional capture fixtures skipped. See [the release record](../AppStore/2.2.1/build-32/README.md)
for the verified App Review and TestFlight states.
