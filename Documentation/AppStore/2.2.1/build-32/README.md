# 2.2.1 build 32 App Review

Patch preparation for October 18, 2026 (Pacific time; October 19 UTC).
Submitted at 23:39 Pacific and independently verified WAITING_FOR_REVIEW on
both the version and review submission. Release type AFTER_APPROVAL is verified: the
update will release automatically after Apple approves it. Public 2.2.0 remains
available while this patch is awaiting review; 2.2.1 is not yet public.

App ID `1578649430`, version ID `9557c4a4-6505-4b69-811f-87c547337283`,
build ID `d9e1aa86-148a-473b-9c87-fc77f8852367`, review submission ID
`7b6c272d-727e-4bc1-9fd0-4703671ea13d`.

Processing is VALID. Internal First Light TestFlight is IN_BETA_TESTING; no
external beta review was requested. App Store readiness validation returned
zero errors, warnings and blocking checks. Its App Privacy publish-state notice
is informational because that state is unavailable through the public API.
App and widget both report 2.2.1 (32), device families [1, 2], minimum iOS 26.
The signed Release archive and App Store export succeeded. The export supports
App Store submission, with automatic signing and unchanged encryption declaration.

The patch restores distinct sunlit and shadowed trajectory colors at every
chart size, with dashed shadow segments and boundary rings. Sky charts and the
planetarium show shadow entry/exit and highest-point labels where space permits.
Labels avoid the pass line and nearby names; direction arrows are 25% smaller.
The orbit globe remains expanded in the pass list without a section heading.

## Verification

- Full behavior suite: 179 passed, 0 failed, 3 optional capture fixtures skipped
  (182 total), iPhone 17 Pro Max / iOS 27.
- Earlier focused regression suite: 69 passed; all 12 dark chart/planetarium
  captures reviewed. See [the design review](../../../DesignReview/ShadowTrajectories-2026-10-18.md).
- Localization audit: 422 implementation strings and 2 public strings in all
  eight locales; no missing translations reported.
- Latest Debug build rebuilt and launched in the dark simulator. Device Debug
  build installed on Sihao’s iPhone, rediscovered as
  `C3458ABB-8C5F-50FC-AC3F-C9C3815810C7`; launch denied by the lock screen.

## Store assets

Localized release notes and reviewer instructions were updated and read back.
All 96 inherited screenshots remain COMPLETE: 8 locales × 2 device display sets
× 6 ordered slots. Filenames, sizes, checksums and asset tokens exactly match
public 2.2.0. No new screenshot assets or fixture moments were introduced.

Generated evidence, remote inventories, logs and the dark simulator screenshot
are outside Git at:
`~/Library/Caches/SatelliteForecast/AppStore/2.2.1/build-32/`.
This directory retains source export options, release notes and review notes.
The IPA is `/tmp/SatelliteForecast-2.2.1-32.ipa`, SHA-256
`d2c87f73cffc4b75096f1b209286320c1273ded4d54e1beeac30c78a6eee9758`.
