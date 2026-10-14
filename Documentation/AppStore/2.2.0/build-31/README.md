# 2.2.0 build 31 App Review

Submitted October 13, 2026 (Pacific time; October 14 UTC) and verified
WAITING_FOR_REVIEW. Release type is MANUAL. Public 2.1.1 remains available;
submission does not establish approval or public availability of 2.2.0.

App ID `1578649430`, version ID `4c2ab8e9-71cc-47ad-9863-9589c39a78aa`,
build ID `ec6eec33-31b5-47a4-b9cd-f441cfcb7dbe`, review submission ID
`2d7c03b8-9a11-4a83-b5ea-555df04c8920`.

Build 30 was restricted to internal TestFlight and App Store Connect rejected
attaching it to App Review. Build 31 exports the same shipping app code with a
new build number and an App Store eligible export. App and widget both report
2.2.0 (31), device families [1, 2]. Upload processing is VALID.

## Screenshots

All 48 native dark screenshots were captured and individually reviewed at
2064 × 2752 on iPad Pro 13-inch (M5). The required 13-inch display set
`APP_IPAD_PRO_3GEN_129` supplies smaller iPad fallback. Eight locales are en-US,
fr-FR, es-ES, pt-BR, ru, ja, ko and zh-Hans. Their six slots match the inherited
iPhone order: widgets, Home, planetarium, pass chart, pass list, satellites.

All eight selection records exactly match the reviewed build-20 observer,
time-zone, clock, featured-pass and pinned-TLE inputs. Home uses the existing
illustrative 16°C partly-cloudy weather fixture (61°F in English). Home Screen
widgets show live forecasts for each observer. Brazil legitimately had no
visible station passes in the live forecast; its completed empty state was
reviewed, with no setup or refresh placeholder.

Remote verification confirmed all 48 ordered MD5 checksums, native dimensions
and COMPLETE processing states. All eight inherited iPhone sets retain their
original screenshot IDs, names, checksums and asset tokens.

## Verification and records

Submission validation returned zero errors, warnings and blocking checks.
Localized release notes and review details were read back. The shipping code
retains build 30's release verification: 168 behavior tests passed, 3 optional
review fixtures skipped. Native screenshot capture tests and the eight-language
localization audit passed. Screenshot harness changes wait for rendered stars
and avoid synchronous iPad tab-bar layout re-entry; they do not alter app code.

Debug 2.2.0 (31) was rebuilt and launched in the dark iPhone simulator and
installed and launched on Sihao's iPhone, discovered as
`C3458ABB-8C5F-50FC-AC3F-C9C3815810C7`.

Generated PNGs, gallery, selection records, manifests, hashes, upload logs and
submission responses remain outside Git at:
`~/Library/Caches/SatelliteForecast/AppStore/2.2.0/2026-10-13-ipad/`.
The gallery entry is `gallery/index.html`; `final-screenshot-verification.json`
and `submission-verified.json` record the final remote checks.

This directory retains source export options, localized release notes, review
notes and gallery order. The IPA is `/tmp/SatelliteForecast-2.2.0-31.ipa`, SHA-256
`74cdc240226f477bb0b3d8325e0a981e1463b7d74c245cf04029b83690f0c924`.
