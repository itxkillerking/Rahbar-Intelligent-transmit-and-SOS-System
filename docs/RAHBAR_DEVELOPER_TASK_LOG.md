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

---

## Entry #03 — Batch 3 Mapbox Navigation SDK v3 Offline Routing PoC (Device Verified)
- **Date:** 2026-12-07
- **Branch:** `feat/tracking-batch3-offline-navigation` (created from Batch 1 checkpoint `43e39b2`)
- **Type:** Feasibility / Offline Navigation SDK v3 Proof-of-Concept
- **Status:** ✅ Device Verified (Ready for Batch 3 Git Checkpoint)

### Summary of Changes
- Added `com.mapbox.navigationcore:navigation-ndk27:3.36.1` in `android/app/build.gradle.kts`, aligned lockstep with `mapbox_maps_flutter: ^3.36.0` (`com.mapbox.maps:android-ndk27:11.36.1`, `com.mapbox.common:common-ndk27:24.36.1`, `mapbox-sdk-geojson:7.10.1`) with zero duplicate dependency conflicts.
- Created `android/app/src/main/kotlin/com/example/rahbar/OfflineNavigationChannel.kt` (`MethodChannel("rahbar/offline_navigation")` + progress `EventChannel("rahbar/offline_navigation/progress")`) and registered it idempotently in `android/app/src/main/kotlin/com/example/rahbar/MainActivity.kt` (`configureFlutterEngine`), sharing `TileStore.create()` with `RoutingTilesOptions` -> `NavigationOptions` while keeping `RahbarProtectionService.kt`, Auth, Profile, `api_config.dart`, widgets, and `rahbar-backend/` untouched.
- Extended `lib/presentation/tracking/mapbox_poc_screen.dart` with **Download Routing Tiles** (progress bar), **Delete Routing**, **Test Route (Model Town → Gulberg)** (`PolylineAnnotationManager` polyline drawing + distance/ETA/`routerOrigin` banner), narrow-screen scrollable controls, and offline `Online connectivity is disabled` tile-error banner filtering.

### Verification
- **Automated checks:**
  - `flutter analyze`: Passed (`No issues found!`, `15.5s`).
  - `.\gradlew.bat :app:assembleDebug --no-daemon --max-workers=2`: Passed (`BUILD SUCCESSFUL`).
- **Physical Samsung Galaxy A17 verification:**
  - Verified Style Pack `100%`, Tile Region `100%`, and Routing Tiles `100%` (`"lahore-gulberg-modeltown-routing-poc"`).
  - Verified offline route calculation for Model Town → Gulberg (`~7.1 km`, `13.2 min` ETA) returning `routerOrigin: OFFLINE (On-Device Routing Graph)` and rendering the route polyline cleanly while offline.
- **Follow-up (Handoff Milestone 1):**
  - Live navigation session turn guidance, off-route callback (`OffRouteObserver`), and automatic offline rerouting remain to be validated before Batch 4 full province/city download UI.

---

## Entry #05 — Batch 5 Real GPS Service, Dedicated Location FGS & Live Mapbox TrackingScreen (Device Verified)
- **Date:** 2026-12-07
- **Branch:** `feat/tracking-batch5-real-gps`
- **Type:** Live GPS Service, Foreground Location Notification & Mapbox UI Integration
- **Status:** ✅ Verified on Physical Device (Samsung Galaxy A17, Android 17 / API 37, `compileSdk/targetSdk = 36`)

### Summary of Changes
- Added dedicated Android `location` foreground service (`android/app/src/main/kotlin/com/example/rahbar/RahbarLocationService.kt`, channel `"RahbarLocationChannel_v2"`, notification ID `1002`, `START_NOT_STICKY`, `FUSED_PROVIDER` guarded on API 31+ with `GPS_PROVIDER`/`NETWORK_PROVIDER` fallback, monochrome `android/app/src/main/res/drawable/ic_tracking_notification.xml`) and platform bridge (`android/app/src/main/kotlin/com/example/rahbar/RahbarLocationChannel.kt` on `rahbar/location_service` + `rahbar/location_service/updates`), declared in `android/app/src/main/AndroidManifest.xml` and registered in `MainActivity.kt`, keeping `RahbarProtectionService.kt` (`specialUse`, ID `1001`) and `SideButtonPatternDetector.kt` completely untouched.
- Replaced `MockLocationService` with `AndroidLocationServiceImpl` (`lib/data/services/android_location_service_impl.dart`) in `lib/application/providers.dart`, added `lib/domain/models/location_fix.dart`, extended `lib/domain/services/location_service.dart`, and adapted `lib/application/telemetry_controller.dart` with Start/Pause/Resume/Stop controls, pre-start notification permission check, weak-GPS coordinate preservation (`> 35 m`), Haversine distance calculation, and Pakistan overview fallback (`30.3753, 69.3451`, zoom `4.8`) transitioning to auto-followed live GPS.
- Replaced the `GridPaper` mock in `lib/presentation/tracking/tracking_screen.dart` with a live offline-capable Mapbox `MapWidget` (`MapboxStyles.STANDARD`, shared `TileStore`), live GPS puck (`CircleAnnotation`), manual pan/zoom pause + **Recenter** button, honest telemetry cards (removing fake `78%`/`540 m`/`10 m` placeholders), bilingual strings in `lib/application/locale_controller.dart`, and clean scale-bar/bottom-nav layout.

### Verification
- **Automated checks:**
  - `flutter analyze`: Passed (`No issues found!`, `35.9s`).
  - `flutter test test/application/telemetry_controller_test.dart test/application/emergency_controller_test.dart`: Passed (`9/9` passed: 6 telemetry + 3 emergency controller regression tests).
  - `.\gradlew.bat :app:assembleDebug --no-daemon --max-workers=2`: Passed (`BUILD SUCCESSFUL`).
- **Physical Samsung Galaxy A17 (Android 17 / API 37) verification:**
  - Verified live `fused` GPS fix (`31.5851° N, 74.3488° E`), weak indoor signal detection (`100 m`, preserving last accurate timestamp), `RahbAR Live Location Active` and `RahbAR Location Tracking Paused` notifications coexisting cleanly with `RAHBAR Protection Active` (status-bar location indicator turning off immediately on Pause), locked-screen survival, offline mode tile rendering, and clean scale-bar and floating bottom-nav separation.
