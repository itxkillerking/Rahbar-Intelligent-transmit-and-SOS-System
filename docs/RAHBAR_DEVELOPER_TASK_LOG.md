# RAHBAR — Developer Task & Verification Log

> **Repository:** `Project-RahbAR-FYP`  
> **Scope:** Controlled implementation batches, infrastructure changes, and physical-device verification records.

---

## Entry #01 — Backend Infrastructure Migration & Recovery
- **Date:** 2026-12-07
- **Type:** Infrastructure & Client Configuration
- **Status:** ✅ Verified on Physical Device (Samsung Galaxy A17)

### Summary of Changes
- Migrated FastAPI backend to the new Railway deployment (`https://rahbar-intelligent-transmit-and-sos-system-production-d758b1c4.up.railway.app/api/v1`).
- Unarchived the Neon PostgreSQL `production` branch and restored/reconnected Upstash Redis (`REDIS_URL`).
- Updated `lib/core/network/api_config.dart` (`ApiConfig.baseUrl`) to point to the new Railway domain.

### Verification
- `flutter analyze`: Passed (`No issues found!`).
- Physical device check (Samsung Galaxy A17): Verified `POST /api/v1/auth/request-otp` returning `200 OK` and completed full OTP login flow end-to-end.

---

## Entry #02 — Batch 1 Mapbox Offline Maps PoC (Device Verified)
- **Date:** 2026-12-07
- **Branch:** `feat/tracking-batch1-mapbox-poc` (created from `improvement/trigger-responsive-ui` checkpoint `ad37c85`)
- **Type:** Feasibility / Offline Maps Proof-of-Concept
- **Status:** ✅ Device Verified (Ready for Batch 1 Git Checkpoint before Batch 3)

### Summary of Changes
- Created 4 workspace skill specifications under `.agent/skills/`:
  - `.agent/skills/rahbar-android-native/SKILL.md`
  - `.agent/skills/rahbar-safety-ui/SKILL.md`
  - `.agent/skills/rahbar-offline-tracking/SKILL.md`
  - `.agent/skills/rahbar-mapbox-bridge/SKILL.md`
- Integrated `mapbox_maps_flutter: ^3.36.0` (resolved `3.36.1`) in `pubspec.yaml` / `pubspec.lock`.
- Configured authenticated Mapbox Maven repository (`MAPBOX_DOWNLOADS_TOKEN`) in `android/settings.gradle.kts` and `android/build.gradle.kts`, added `<uses-permission android:name="android.permission.INTERNET" />` in `android/app/src/main/AndroidManifest.xml`, and wired `const String.fromEnvironment('ACCESS_TOKEN')` in `lib/main.dart`.
- Added disposable PoC screen `lib/presentation/tracking/mapbox_poc_screen.dart` with a single temporary entry button in `lib/presentation/settings/development_controls.dart` (leaving `TrackingScreen`, Auth, Profile, Evidence, Guardians, `RahbarProtectionService.kt`, widgets, and `rahbar-backend/` untouched).

### Verification
- **Automated checks:** `flutter pub get` (exit 0), `flutter analyze` (`No issues found!`), `flutter test` (`10/10` passed), `.\gradlew.bat assembleDebug --no-daemon --max-workers=2` (`BUILD SUCCESSFUL`).
- **Physical Samsung Galaxy A17 verification:**
  - Verified online Lahore map rendering (`MapboxStyles.STANDARD`).
  - Downloaded Style Pack + Tile Region to `100%` for `"lahore-gulberg-modeltown-poc"` (Zoom `11–16`, `61.18 MB` tiles, `70` resources).
  - Verified offline tile rendering along Ferozepur Road / Gulberg / Model Town and confirmed clean region cleanup/deletion.
- **Known Observation / Follow-up:**
  - Zooming past Zoom 16 while offline emits an expected `Online connectivity is disabled` tile-load warning from `onMapLoadErrorListener`; filter/handle this non-fatal zoom-ceiling error cleanly in the production tracking UI.
