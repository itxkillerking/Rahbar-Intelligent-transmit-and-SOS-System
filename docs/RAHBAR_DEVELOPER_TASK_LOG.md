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

---

## Entry #07 — Batch 7: Reverse Geocoding, Offline Pakistan Gazetteer & UI Polish (Device Verified)
- **Branch:** `feat/tracking-batch7-8-geocoding-sync`
- **Test Device:** Samsung Galaxy A17 (Android 17, API 37) | `compileSdk/targetSdk = 36`
- **Implemented:**
  - Mapbox Geocoding API v6 reverse lookup (`permanent=false` temporary display-only by default, `permanent=true` opt-in guard) prioritizing street/neighborhood/locality results.
  - Bundled 25,000 real GeoNames Pakistan populated places (`assets/data/pakistan_places_offline.json`, ~1.2 MB, generated via `scripts/build_pakistan_gazetteer.py`, CC BY 4.0) with urban `PPLX`/`PPL` priority for offline area resolution (including `network_lost` / `network_restored` events).
  - SQLite v1 → v2 migration adding `resolved_at_utc` on `trip_events` and strict repository guard preventing temporary Mapbox labels from persisting.
  - Cleaned Local Trip History timeline rows, unclipped `View History` / `Sync Now` action row, and Frame-1 `StartupHydrator` pre-loading (`SharedPreferences`, cached auth/profile, protection state, offline maps summary, SQLite history) removing the 2-second startup delay.
- **Verification:** `flutter analyze --no-pub` (0 issues), `flutter test --no-pub` (60/60 passed), verified live on Samsung Galaxy A17.

## Entry #08 — Batch 8: Backend Cloud Sync & 4 Field Bug Fixes (Device Verified)
- **Branch:** `feat/tracking-batch7-8-geocoding-sync`
- **Implemented:**
  - FastAPI + PostgreSQL idempotent trip sync endpoints (`/api/v1/trips`, `/points/batch`, `/events/batch`, `/routes/batch`) with per-UUID ACKs (`accepted_ids`, `duplicate_ids`, `rejected`) and Alembic migration `a1b2c3d4e5f6_add_trip_tracking_tables.py`.
  - Single-flight Flutter `SyncWorker` draining SQLite `sync_outbox` with exponential backoff, strict server-ACK transitions, manual `Sync Now`, and synchronized card/modal outbox counts.
  - **Bug Fix 1:** Suppressed transient Mapbox Cronet mobile-network tile error banners in `tracking_screen.dart`.
  - **Bug Fix 2:** Upgraded Android API 31+ `FUSED_PROVIDER` to `LocationRequest.QUALITY_HIGH_ACCURACY` in `RahbarLocationService.kt` + Haversine fallback speed in `telemetry_controller.dart`.
  - **Bug Fix 3:** Fixed Dev OTP auto-fill double-verification race in `otp_screen.dart` and `auth_controller.dart`.
  - **Bug Fix 4:** Fixed 30-day persistent login logout on cold restart/DB errors (`503` vs `401` in `auth_service.py`, single-flight refresh lock + 15 s timeouts in `api_client.dart`, hardened Android Keystore options in `token_storage.dart`, offline-safe `checkSession()`).
- **Verification:** `pytest` (50/50 passed), `flutter test` (60/60 passed), verified end-to-end on Samsung Galaxy A17.

---

## Entry #09 — Batch 9: Multi-Provider Inside-City Search, Shortest-Path Routing & Google-Maps Visuals (Device Verified)
- **Branch:** `feat/tracking-batch9-10-routing-completion`
- **Test Device:** Samsung Galaxy A17 (Android 17, API 37) | `compileSdk/targetSdk = 36`
- **Implemented:**
  - Multi-provider destination search (`MapboxDestinationSearchService`) querying OpenStreetMap Nominatim (`countrycodes=pk`, proximity viewbox), Photon (Pakistan bbox), and Mapbox Search Box API v1 (`/suggest` + `/retrieve` with UUIDv4 `session_token` rotation) in parallel with proper `User-Agent`/`Accept-Language` headers, 2-character query support (`UOL`, `LUMS`, inside-city areas/branches), direct OSM coordinates for instant route plotting, and strict offline `OfflinePakistanGazetteer` fallback.
  - Shortest-path driving route calculation (`MapboxDirectionsService`) using `alternatives=true&overview=full&geometries=geojson` (selecting minimum distance, breaking ties by duration) plus `OfflineNavigationChannel` offline routing fallback.
  - Append-only SQLite `trip_routes` versioning (`v1`, `v2`, `v3`), mid-trip destination change/clear (`destination_changed` event + atomic outbox queueing), and offline-safe optional destination free-tracking.
  - Google-Maps-style map visuals (`tracking_screen.dart`): two-layer blue route polyline (`#174EA6` casing + `#4285F4` core), smooth route camera framing, 3-layer glowing blue GPS puck, crisp `#EA4335` destination pin, and keyboard-aware UI (`app_shell.dart` hiding `FloatingBottomNavigation` when keyboard is visible).
- **Verification:** `flutter analyze --no-pub` (0 issues), `mapbox_destination_search_service_test.dart` & `mapbox_directions_service_test.dart` passed, verified live on Samsung Galaxy A17.

## Entry #10 — Batch 10: Route Deviation Detection, Auto-Recalculation, Trip Completion & SOS Sync Hook (Device Verified)
- **Branch:** `feat/tracking-batch9-10-routing-completion`
- **Implemented:**
  - Pure segment-projection `RouteDeviationDetector` (`> 75 m` off-route across 3 consecutive accurate fixes `<= 35 m`, `45 s` recalculation cooldown, `<= 50 m` arrival detection) with silent non-alarm handling.
  - Automatic online route recalculation appending new `trip_routes` versions and persisting `route_deviation` + `route_recalculated` events atomically to SQLite + `sync_outbox`, with graceful offline continuation notice.
  - `completeTrip()` flow logging `trip_completed` and `completed` trip status atomically with immediate sync when online.
  - Non-invasive `emergencyControllerProvider` listener in `TelemetryController` logging `sos_activated` on active trips and triggering immediate `syncPendingRecords()` without modifying core SOS or native services.
  - Bilingual EN/UR tracking strings in `locale_controller.dart`.
- **Verification:** `flutter test --no-pub` passed across `route_deviation_detector_test.dart`, `sqlite_tracking_repository_test.dart`, `telemetry_controller_test.dart`, `mapbox_destination_search_service_test.dart`, and `mapbox_directions_service_test.dart`.

---

## Entry #11 — Phase 1 Tracking Field Fixes & Backend Sync Compatibility (`feat/tracking-field-fixes`)
- **Branch:** `feat/tracking-field-fixes` | **Status:** Phase 1 User Tracking Complete (Next: Phase 2 Guardian Viewer + SOS-only SMS fallback)
- **Implemented:**
  - **Pass A (Visual Snapping & Modes):** Polyline trimming (`remainingPolyline`), visual snap-to-route (`<= 30 m`) leaving stored coordinates raw, cached marker PNG icons, instant `train` / `bus` / `bike` / `car` switching (`< 100 ms`), and recent `<= 30 s` / `<= 35 m` last-known GPS emit in `RahbarLocationService.kt`.
  - **Pass B (Underground Recovery & Geocoding):** High-accuracy non-batched location updates + 8 s stall-recovery watchdog, 10 s `gps_lost` / `gps_restored` banner + events, OSM Nominatim online reverse geocoding (`osm_nominatim`), 45 curated Lahore hubs + strict 2.5 km `"Near ..."` GeoNames cap (`OfflinePakistanGazetteer`), and post-reconnect label upgrades.
  - **Phase 1 Polish & Dwell Events:** `StartupHydrator` splash-hold eliminating cold-start OTP flash + deferred startup work, pure `MovementDwellDetector` (`movement_stopped` / `movement_resumed` + `stop_duration_sec`), long-press map pin destination selection (`selectDestinationByCoordinates`), and non-blocking `checkOfflineCoverage` warning banner.
  - **Local & Backend Sync Schema:** SQLite `v2 -> v3 -> v4` migrations (`rahbar_tracking_database.dart`) and FastAPI/Alembic sync expansion (`b2c3d4e5f6a7_expand_trip_event_types_and_osm_nominatim.py`, `trip.py`, `trip_sync_service.py`).
- **Verification:** `flutter analyze --no-pub` (0 issues) and targeted backend tests in `rahbar-backend/tests/test_api_trips.py`.

---

## Entry #12 — Phase 2 Batch 2A-1: Guardian Network, RBAC, View Audit & Live Viewer Summary (`feat/phase2-guardian-tracking`)
- **Branch:** `feat/phase2-guardian-tracking`
- **Implemented:**
  - **User & Guardian Schema (`c3d4e5f6a7b8`):** Added `rahbar_account_number` (`RHB-XXXXXX` auto-generated + backfilled), `role`, and `live_share_enabled` on `users`, plus `guardian_links`, `emergency_contacts`, and `location_view_audit_logs`.
  - **Services & RBAC:** Masked lookup (`account_number`/`phone`/`cnic`), invite/accept/reject/revoke, non-RAHBAR emergency contacts CRUD, `live_share_enabled` privacy toggle (`paused_by_user` redaction vs `sos_override`), Command Center `403` role guard, and mandatory view audit logging in `guardian_service.py` & `live_viewer_service.py` (fixed latest `place_label` selection by max `occurred_at_utc`).
- **Verification:** FastAPI `py_compile` + `import app.main`, with targeted `test_api_guardians.py` unit coverage ready for `pytest`.

---

## Entry #13 — Phase 2 Batch 2A-2 / Task 1: Flutter Guardian Models, HTTP Repository & Controller (`feat/phase2-guardian-tracking`)
- **Branch:** `feat/phase2-guardian-tracking`
- **Implemented:**
  - [guardian.dart](file:///d:/Project-RahbAR-FYP/lib/domain/models/guardian.dart) — Added immutable models (`GuardianLookupPreview`, `GuardianLinkItem`, `NonRahbarEmergencyContact`, `GuardianNetworkOverview`, `WardCurrentLocation`, `WardActiveTrip`, `WardTripEvent`, `WardRecordsSummary`, `WardLiveSummary`) preserving legacy `Guardian` adapter compatibility.
  - [guardian_repository.dart](file:///d:/Project-RahbAR-FYP/lib/domain/repositories/guardian_repository.dart), [http_guardian_repository.dart](file:///d:/Project-RahbAR-FYP/lib/data/repositories/http_guardian_repository.dart), [api_client.dart](file:///d:/Project-RahbAR-FYP/lib/core/network/api_client.dart), [mock_guardian_repository.dart](file:///d:/Project-RahbAR-FYP/lib/data/mocks/mock_guardian_repository.dart), and [providers.dart](file:///d:/Project-RahbAR-FYP/lib/application/providers.dart) — Added `ApiClient.delete(...)`, implemented `HttpGuardianRepository` against `/api/v1/guardians/*`, and switched `guardianRepositoryProvider` from mock to HTTP.
  - [guardian_controller.dart](file:///d:/Project-RahbAR-FYP/lib/application/guardian_controller.dart) — Implemented overview, masked lookup, invite/accept/reject/revoke, emergency contacts CRUD, optimistic `live_share_enabled` toggle with rollback on error, and `loadWardLiveSummary(wardId)`.
  - [guardian_models_test.dart](file:///d:/Project-RahbAR-FYP/test/domain/guardian_models_test.dart) & [guardian_controller_test.dart](file:///d:/Project-RahbAR-FYP/test/application/guardian_controller_test.dart) — Added model JSON parsing and controller workflow tests.
- **Verification:** `flutter analyze --no-pub` passed on modified/added Dart files (`flutter test` pending PowerShell run).

---

## Entry #14 — Phase 2 Batch 2A-2 / Task 2: Guardians Screen UI, Lookup Verification & EN/UR Localization (`feat/phase2-guardian-tracking`)
- **Branch:** `feat/phase2-guardian-tracking`
- **Implemented:**
  - [guardian_screen.dart](file:///d:/Project-RahbAR-FYP/lib/presentation/guardians/guardian_screen.dart) — Rebuilt Guardians tab wired to `guardianControllerProvider`: **My RAHBAR Account ID** card with Copy ID & privacy note, `RefreshIndicator`, segmented **My Safety Network** / **People I Protect** tabs, **Incoming Requests** (Accept/Reject), **My RAHBAR Guardians** (2-step Account #/Phone/CNIC lookup preview before Send Request, status badges, confirmation revoke), **Non-RAHBAR Emergency Contacts** (SMS-only on SOS CRUD), and watched-ward cards with `View Live Map` hook.
  - [guardian_controller.dart](file:///d:/Project-RahbAR-FYP/lib/application/guardian_controller.dart) — Removed temporary `addMockGuardian` prototype adapter.
  - [locale_controller.dart](file:///d:/Project-RahbAR-FYP/lib/application/locale_controller.dart) — Added bilingual EN/UR translations for all Guardian onboarding, lookup, privacy, and contacts UI labels.
  - [guardian_screen_test.dart](file:///d:/Project-RahbAR-FYP/test/presentation/guardian_screen_test.dart) *(added)* — Widget test verifying Account ID, incoming request Accept, 2-step lookup preview before Send Request, and People I Protect tab switch.
- **Verification:** `flutter analyze --no-pub` passed on modified/added Dart files (`flutter test` pending PowerShell run).

---

## Entry #15 — Phase 2 Batch 2A-2 / Task 3: Home Live Share Toggle & Guardian Live Map Viewer (`feat/phase2-guardian-tracking`)
- **Branch:** `feat/phase2-guardian-tracking` | **Status:** Batch 2A Complete (Next: Batch 2B Offline SOS SMS Broadcast via Android `SmsManager`)
- **Implemented:**
  - [guardian_live_viewer_screen.dart](file:///d:/Project-RahbAR-FYP/lib/presentation/guardians/guardian_live_viewer_screen.dart) *(added)* — Read-only Mapbox live viewer with 8s polling (`Timer` disposed cleanly), manual Refresh + Recenter, `mapBuilder` testability hook, route polyline + destination pin + ward marker (`active`/`sos_override` only; redacted on `paused_by_user`/`no_active_trip`), top status pills, current area/ETA/distance card, Stops/Deviations/GPS Losses summary counters, and chronological event timeline.
  - [guardian_screen.dart](file:///d:/Project-RahbAR-FYP/lib/presentation/guardians/guardian_screen.dart) — Wired **People I Protect** `"View Live Map"` button to open `GuardianLiveViewerScreen` with `ward.requesterUserId`.
  - [home_screen.dart](file:///d:/Project-RahbAR-FYP/lib/presentation/home/home_screen.dart) — Replaced static prototype activity row with live **Live Tracking Share** `Switch` backed by `guardianControllerProvider` (with SOS override notice when emergency is active) and wired **Live Tracking** action card to `appShellIndexProvider = 1`.
  - [locale_controller.dart](file:///d:/Project-RahbAR-FYP/lib/application/locale_controller.dart) — Added EN/UR strings for Home Live Tracking Share toggle, SOS override notice, and Guardian Live Viewer UI + event titles.
  - [guardian_live_viewer_screen_test.dart](file:///d:/Project-RahbAR-FYP/test/presentation/guardian_live_viewer_screen_test.dart) & [home_live_share_test.dart](file:///d:/Project-RahbAR-FYP/test/presentation/home_live_share_test.dart) *(added)* — Widget tests covering all 4 Live Viewer states (`active`, `sos_override`, `paused_by_user`, `no_active_trip`) plus Home Live Share toggle & SOS override notice (fixed bounded `pump` for SOS animation and stubbed `resetStaleUploadingOutbox()` in `home_live_share_test.dart` for clean Batch 2A green verification).
- **Verification:** `flutter analyze --no-pub` passed (`No issues found!`) and targeted Batch 2A Flutter tests ready for PowerShell verification.

---

## Entry #16 — Phase 2 Batch 2B / Task 1: Pure Dart Offline SOS SMS Codec, Signal Evaluator & Recipient Resolver (`feat/phase2b-offline-sms`)
- **Branch:** `feat/phase2b-offline-sms`
- **Implemented:**
  - [offline_sms_packet.dart](file:///d:/Project-RahbAR-FYP/lib/domain/models/offline_sms_packet.dart) *(added)* — Sealed `OfflineSmsPacket` models (`OfflineSosLocationPacket`, `OfflineSosHistoryPacket`, `SmsTrailPoint`, `CellularSignalStatus`).
  - [offline_sms_codec.dart](file:///d:/Project-RahbAR-FYP/lib/domain/services/offline_sms_codec.dart) *(added)* — Strict `<= 160` printable 7-bit ASCII encoder/decoder (`RHB|SOS|...` & `RHB|HIST|...`), progressively dropping oldest intermediate trail hops while keeping the latest coordinate and safely ignoring malformed/unrelated SMS.
  - [cellular_signal_evaluator.dart](file:///d:/Project-RahbAR-FYP/lib/domain/services/cellular_signal_evaluator.dart) *(added)* — `0..4` signal classifier triggering once on downward `low`/`dropping` transition with 5-minute cooldown anti-spam.
  - [sms_recipient_resolver.dart](file:///d:/Project-RahbAR-FYP/lib/domain/services/sms_recipient_resolver.dart) *(added)* — Phone normalizer (`03XX` → `+923XX`) and deduplicator across accepted guardians, non-RAHBAR contacts, and Command Center.
  - [offline_sms_codec_test.dart](file:///d:/Project-RahbAR-FYP/test/domain/offline_sms_codec_test.dart) *(added)* — Unit tests covering round-trips, `<= 160` ASCII enforcement with Unicode & 10 trail hops, corrupted input handling, signal cooldowns, and recipient deduplication.
- **Verification:** `flutter analyze --no-pub` passed on all newly added Dart files (`flutter test` pending PowerShell run).

---

## Entry #17 — Phase 2 Batch 2B / Task 2: Android Native SMS & Cellular Signal Bridge + Flutter Gateway (`feat/phase2b-offline-sms`)
- **Branch:** `feat/phase2b-offline-sms`
- **Implemented:**
  - [AndroidManifest.xml](file:///d:/Project-RahbAR-FYP/android/app/src/main/AndroidManifest.xml) — Added `SEND_SMS` and `RECEIVE_SMS` permissions and registered `RahbarSmsReceiver` (`BROADCAST_SMS` permission-gated).
  - [RahbarSmsBuffer.kt](file:///d:/Project-RahbAR-FYP/android/app/src/main/kotlin/com/example/rahbar/RahbarSmsBuffer.kt) *(added)* — 20-entry `SharedPreferences` ring buffer retaining cold-start/background `RHB|` SMS packets until drained.
  - [RahbarSmsReceiver.kt](file:///d:/Project-RahbAR-FYP/android/app/src/main/kotlin/com/example/rahbar/RahbarSmsReceiver.kt) *(added)* — `SMS_RECEIVED` receiver filtering strictly for `RHB|` messages, appending to `RahbarSmsBuffer` and forwarding to live `EventChannel`.
  - [RahbarSignalMonitor.kt](file:///d:/Project-RahbAR-FYP/android/app/src/main/kotlin/com/example/rahbar/RahbarSignalMonitor.kt) *(added)* — Cellular signal strength (`0..4` / `-1`) monitor via `TelephonyCallback.SignalStrengthsListener` (API 31+) with `PhoneStateListener` fallback.
  - [RahbarSmsBridge.kt](file:///d:/Project-RahbAR-FYP/android/app/src/main/kotlin/com/example/rahbar/RahbarSmsBridge.kt) & [MainActivity.kt](file:///d:/Project-RahbAR-FYP/android/app/src/main/kotlin/com/example/rahbar/MainActivity.kt) — Method/Event channels (`rahbar/offline_sms`), runtime permissions forwarding, 160-char ASCII `SmsManager` batch dispatch, and clean lifecycle teardown.
  - [offline_sms_gateway.dart](file:///d:/Project-RahbAR-FYP/lib/data/services/offline_sms_gateway.dart), [providers.dart](file:///d:/Project-RahbAR-FYP/lib/application/providers.dart), & [offline_sms_gateway_test.dart](file:///d:/Project-RahbAR-FYP/test/data/offline_sms_gateway_test.dart) — Added `OfflineSmsGateway` (`MethodChannelOfflineSmsGateway`), `offlineSmsGatewayProvider`, and `TestDefaultBinaryMessengerBinding` tests.
- **Verification:** `flutter analyze --no-pub` passed on modified/added Dart files (`flutter test` pending PowerShell run).

---

## Entry #18 — Phase 2 Batch 2B / Task 3A: Accepted-Only SMS Phone Cache & Offline SOS SMS Coordinator (`feat/phase2b-offline-sms`)
- **Branch:** `feat/phase2b-offline-sms`
- **Implemented:**
  - [guardian.py](file:///d:/Project-RahbAR-FYP/rahbar-backend/app/schemas/guardian.py), [guardian_service.py](file:///d:/Project-RahbAR-FYP/rahbar-backend/app/application/services/guardian_service.py), & [test_api_guardians.py](file:///d:/Project-RahbAR-FYP/rahbar-backend/tests/test_api_guardians.py) — Exposed optional `sms_phone_number` on `GuardianLinkResponse` strictly when `link.status == 'accepted'` (remains `None` on `pending`/`rejected`/`revoked` links and omitted from `GuardianLookupPreview`), with backend API assertions.
  - [api_config.dart](file:///d:/Project-RahbAR-FYP/lib/core/network/api_config.dart), [guardian.dart](file:///d:/Project-RahbAR-FYP/lib/domain/models/guardian.dart), [offline_sms_recipient_cache.dart](file:///d:/Project-RahbAR-FYP/lib/data/services/offline_sms_recipient_cache.dart) *(added)*, [providers.dart](file:///d:/Project-RahbAR-FYP/lib/application/providers.dart), & [guardian_controller.dart](file:///d:/Project-RahbAR-FYP/lib/application/guardian_controller.dart) — Added `RAHBAR_COMMAND_CENTER_SMS` config, `GuardianLinkItem.smsPhoneNumber`, `SharedPreferences`-backed `OfflineSmsRecipientCache`, and automatic cache sync on guardian overview/link/contact updates.
  - [offline_sos_sms_coordinator.dart](file:///d:/Project-RahbAR-FYP/lib/application/offline_sos_sms_coordinator.dart) *(added)* & [main.dart](file:///d:/Project-RahbAR-FYP/lib/main.dart) — Added `OfflineSosSmsCoordinator` (listening to SOS active state + `NetworkStatus.offline`) to send initial `RHB|HIST|...` day-stops summary, immediate `RHB|SOS|...` location burst, 2.5-min batched trail updates, and cooldown-guarded `S:LOW`/`S:DROP` fading-signal alerts cleanly stopping when back online or resolved; seeded initial signal level into `CellularSignalEvaluator` before stream subscription and sequenced initial burst ahead of stream/periodic timers.
  - [offline_sos_sms_coordinator_test.dart](file:///d:/Project-RahbAR-FYP/test/application/offline_sos_sms_coordinator_test.dart) *(added)* — Targeted tests covering online-SOS suppression, offline initial `HIST` + `SOS` + deterministic `_FakePeriodicTimer` batched trail, `3 -> 1` fading cellular signal `S:DROP` alert with cooldown, and immediate shutdown on reconnect or SOS resolution.
- **Verification:** `flutter analyze --no-pub` and Python `py_compile` checks passed on modified/added files after signal-transition and test-determinism fixes (`flutter test` / `pytest` pending PowerShell run).

---

## Entry #19 — Phase 2 Batch 2B / Task 3B: Guardian Offline SOS SMS Parser & Live Map Plotting (`feat/phase2b-offline-sms`)
- **Branch:** `feat/phase2b-offline-sms` | **Status:** Batch 2B Complete (Next: Batch 2C Smart Auto-Trip Detection, 5-Min Stop Popup & 24h Auto-Cleanup)
- **Implemented:**
  - [guardian_offline_sms_controller.dart](file:///d:/Project-RahbAR-FYP/lib/application/guardian_offline_sms_controller.dart) *(added)* & [main.dart](file:///d:/Project-RahbAR-FYP/lib/main.dart) — Added `GuardianOfflineSmsController` & `guardianOfflineSmsControllerProvider` (eagerly initialized in `main.dart`), draining buffered `RHB|` SMS, listening to live `incomingRahbarSmsStream`, enforcing strict normalized ward-only phone matching against `OfflineSmsRecipientCache`, and maintaining per-ward `trailPoints`, `areaName`, `destinationLabel`, `signalStatus`, `historyStops`, and `smsEventNotes`.
  - [guardian_live_viewer_screen.dart](file:///d:/Project-RahbAR-FYP/lib/presentation/guardians/guardian_live_viewer_screen.dart) — Wired automatic Offline SMS Mode activation when online fetch fails or incoming SMS is newer/active, dynamically plotting the ward's SMS trail polyline + marker, showing `"Offline SMS Mode — Location updating every 2–3 min"`, cellular `LOW`/`DROP` warning badges, `"Day Stops (via SMS)"`, and chronological SMS updates, returning cleanly to Online Live Mode once fresher server fixes arrive.
  - [guardian_screen.dart](file:///d:/Project-RahbAR-FYP/lib/presentation/guardians/guardian_screen.dart) & [locale_controller.dart](file:///d:/Project-RahbAR-FYP/lib/application/locale_controller.dart) — Added `"Offline SOS SMS Active"` alert badge on watched ward cards in **People I Protect**, compact **Offline SOS SMS Permissions** status/enable card (`hasSmsPermissions`/`requestSmsPermissions`), and bilingual EN/UR strings.
  - [guardian_offline_sms_controller_test.dart](file:///d:/Project-RahbAR-FYP/test/application/guardian_offline_sms_controller_test.dart) *(added)* & [guardian_live_viewer_screen_test.dart](file:///d:/Project-RahbAR-FYP/test/presentation/guardian_live_viewer_screen_test.dart) — Added unit & widget tests verifying buffered + live ward SMS parsing, stranger SMS rejection, and live Offline SMS Mode UI/map updates.
- **Verification:** `flutter analyze --no-pub` passed on all modified/added Dart files (including fix in `test/presentation/guardian_live_viewer_screen_test.dart` so offline `_ViewerFakeGuardianRepository.fetchOverview()` throws instead of overwriting `OfflineSmsRecipientCache` with empty wards; `flutter test` pending PowerShell run).

---

## Entry #20 — Phase 2 Batch 2C / Task 1: Pure Smart Auto-Trip State Machine & 24h Retention/SOS-Lock Policy (`feat/phase2c-auto-trip`)
- **Branch:** `feat/phase2c-auto-trip`
- **Implemented:**
  - [auto_trip_state.dart](file:///d:/Project-RahbAR-FYP/lib/domain/models/auto_trip_state.dart) *(added)* — Immutable `AutoTripPhase` (`idle`, `active`, `awaitingStopConfirmation`, `waiting`), `AutoTripAction`, `AutoTripSnapshot`, and `AutoTripTransitionResult`.
  - [auto_trip_detector.dart](file:///d:/Project-RahbAR-FYP/lib/domain/services/auto_trip_detector.dart) *(added)* — Pure deterministic auto-trip state machine enforcing `> 50 m` accuracy rejection, manual-trip precedence, `>= 10 km/h` over `> 150 m` silent start, 5-minute stationary stop confirmation, `"I'm Home"` completion, `"Still Out / Wait"` timer + expiry, early-movement auto-resume, and permanent SOS lock suppression.
  - [auto_trip_retention_policy.dart](file:///d:/Project-RahbAR-FYP/lib/domain/services/auto_trip_retention_policy.dart) *(added)* — 24h / local-midnight pruning policy for completed normal auto-trips while preserving active auto-trips, manual trips, and permanently locking SOS auto-trips.
  - [auto_trip_detector_test.dart](file:///d:/Project-RahbAR-FYP/test/domain/auto_trip_detector_test.dart) *(added)* — Unit tests covering all detector thresholds, transitions, SOS lock behavior, and retention policy rules.
- **Verification:** `flutter analyze --no-pub` passed on all newly added Dart files (`flutter test` pending PowerShell run).

---

## Entry #21 — Phase 2 Batch 2C / Task 2: Auto-Trip Coordinator, SQLite v5 Persistence & SOS-Locked Cleanup (`feat/phase2c-auto-trip`)
- **Branch:** `feat/phase2c-auto-trip`
- **Implemented:**
  - [rahbar_tracking_database.dart](file:///d:/Project-RahbAR-FYP/lib/data/local/rahbar_tracking_database.dart), [tracking_persistence_models.dart](file:///d:/Project-RahbAR-FYP/lib/domain/models/tracking_persistence_models.dart), [tracking_persistence_repository.dart](file:///d:/Project-RahbAR-FYP/lib/domain/repositories/tracking_persistence_repository.dart), & [sqlite_tracking_repository.dart](file:///d:/Project-RahbAR-FYP/lib/data/repositories/sqlite_tracking_repository.dart) — Added `is_auto_trip` & `is_sos_locked` on `trips` with idempotent SQLite `v4 -> v5` migration, `markTripSosLocked(tripId)`, and transactional `pruneExpiredAutoTrips(...)` preserving manual, active, and SOS-flagged trips.
  - [telemetry_controller.dart](file:///d:/Project-RahbAR-FYP/lib/application/telemetry_controller.dart) — Added minimal hooks (`startSilentAutoTrip`, `endActiveAutoTrip`, `markActiveTripSosLocked`, `pruneExpiredAutoTrips`) and safe startup auto-trip pruning during reconciliation.
  - [auto_trip_coordinator.dart](file:///d:/Project-RahbAR-FYP/lib/application/auto_trip_coordinator.dart) *(added)* & [main.dart](file:///d:/Project-RahbAR-FYP/lib/main.dart) — Added `AutoTripCoordinator` & `autoTripCoordinatorProvider` (eagerly initialized in `main.dart`) orchestrating passive detection, 5-min prompt flags, wait-timer scheduling, early-movement auto-resume, SOS locking, and retention cleanup.
  - [auto_trip_coordinator_test.dart](file:///d:/Project-RahbAR-FYP/test/application/auto_trip_coordinator_test.dart) *(added)* — Targeted unit + real `sqflite_common_ffi` tests covering passive start, manual-trip precedence, stop prompt + wait timer + early-movement cancel, SOS lock, `v4 -> v5` migration, and transactional pruning.
- **Verification:** `flutter analyze --no-pub` passed on all modified/added Dart files (`flutter test` pending PowerShell run).

---

## Entry #22 — Phase 2 Batch 2C / Task 3: "Home or Still Out?" Stop Prompt UI, Custom Wait Timer & EN/UR Localization (`feat/phase2c-auto-trip`)
- **Branch:** `feat/phase2c-auto-trip` | **Status:** Batch 2C & Phase 2 Complete
- **Implemented:**
  - [auto_trip_stop_prompt_overlay.dart](file:///d:/Project-RahbAR-FYP/lib/presentation/tracking/auto_trip_stop_prompt_overlay.dart) *(added)* — Declarative bottom-anchored `AutoTripStopPromptOverlay` (no imperative `Navigator.pop`, auto-dismisses cleanly on early movement or SOS lock) with `"I'm Home — End Trip"`, `15/30/60 min` presets, validated `5–240 min` custom wait input, and compact `AutoTripStatusPill` (`Auto-Trip Active (Silent)`, `Waiting until HH:MM`, and `SOS Trip Locked`).
  - [app_shell.dart](file:///d:/Project-RahbAR-FYP/lib/app/app_shell.dart) & [home_screen.dart](file:///d:/Project-RahbAR-FYP/lib/presentation/home/home_screen.dart) — Mounted `AutoTripStopPromptOverlay` across all tabs in `AppShell` and added `AutoTripStatusPill` above `EmergencyStatusCard` on `HomeScreen`.
  - [locale_controller.dart](file:///d:/Project-RahbAR-FYP/lib/application/locale_controller.dart) — Added bilingual EN/UR translations for all auto-trip stop prompt, preset/custom wait validation, and status pill labels.
  - [auto_trip_stop_prompt_test.dart](file:///d:/Project-RahbAR-FYP/test/presentation/auto_trip_stop_prompt_test.dart) *(added)* — Widget tests covering stop prompt visibility, `"I'm Home"` completion, `30 min` preset, `2 min` validation error vs `45 min` custom submit, early-movement/SOS auto-dismissal, and all `AutoTripStatusPill` states.
- **Verification:** `flutter analyze --no-pub` passed on all modified/added Dart files (`flutter test` pending PowerShell run).

---

## Entry #23 — Deep Field-Test Fixes: Account ID Auto-Provisioning, Lookup Normalization, Modal Lifecycle, Lahore/Kasur/Sheikhupura Offline Coverage & Narrow Selectors
- **Implemented:**
  - **Backend ([guardian_service.py](file:///d:/Project-RahbAR-FYP/rahbar-backend/app/application/services/guardian_service.py), [profile_service.py](file:///d:/Project-RahbAR-FYP/rahbar-backend/app/application/services/profile_service.py), [profile.py](file:///d:/Project-RahbAR-FYP/rahbar-backend/app/schemas/profile.py), [test_api_guardians.py](file:///d:/Project-RahbAR-FYP/rahbar-backend/tests/test_api_guardians.py)):** Auto-provisioned `UserProfile` + unique `RHB-XXXXXX` on `overview`, `lookup`, and `GET /profile` (including returning `rahbar_account_number` in `ProfileResponse`), normalized phone variants (`03XX` / `+923XX` / `923XX` / punctuation-stripped), dashed/undashed CNICs, and prefixed/unprefixed case-insensitive Account IDs across lookup & target auto-provisioning.
  - **Account ID Display & Modal Crash Fix ([auth_models.dart](file:///d:/Project-RahbAR-FYP/lib/domain/models/auth/auth_models.dart), [guardian_controller.dart](file:///d:/Project-RahbAR-FYP/lib/application/guardian_controller.dart), [profile_screen.dart](file:///d:/Project-RahbAR-FYP/lib/presentation/profile/profile_screen.dart), [guardian_screen.dart](file:///d:/Project-RahbAR-FYP/lib/presentation/guardians/guardian_screen.dart)):** Added `rahbarAccountNumber` on `UserProfile` + Copy ID card on Profile and Guardians screens with cross-fallback; refactored Add Emergency Contact and Add Guardian modals into dedicated `StatefulWidget` sheets (`_AddEmergencyContactSheet`, `_AddGuardianSheet`) with strict `initState`/`dispose` and `mounted` guards eliminating `_dependents.isEmpty` modal crashes.
  - **Offline Map Coverage & District Packs ([pakistan_offline_regions.dart](file:///d:/Project-RahbAR-FYP/lib/data/static/pakistan_offline_regions.dart), [offline_map_repository_impl.dart](file:///d:/Project-RahbAR-FYP/lib/data/repositories/offline_map_repository_impl.dart), [offline_map_controller.dart](file:///d:/Project-RahbAR-FYP/lib/application/offline_map_controller.dart), [providers.dart](file:///d:/Project-RahbAR-FYP/lib/application/providers.dart), [offline_coverage_checker_test.dart](file:///d:/Project-RahbAR-FYP/test/domain/offline_coverage_checker_test.dart)):** Expanded `lahore_greater_metro` to full Lahore District (`31.32..31.66, 74.14..74.52`), added **Kasur District** and **Sheikhupura District** map + routing packs, made TileStore inspection resilient to cache fallback & case-insensitive IDs, and prioritized routing-ready regional packages.
  - **Rebuild Storm Elimination ([auth_gate.dart](file:///d:/Project-RahbAR-FYP/lib/app/auth_gate.dart), [home_screen.dart](file:///d:/Project-RahbAR-FYP/lib/presentation/home/home_screen.dart), [auto_trip_stop_prompt_overlay.dart](file:///d:/Project-RahbAR-FYP/lib/presentation/tracking/auto_trip_stop_prompt_overlay.dart), [guardian_screen.dart](file:///d:/Project-RahbAR-FYP/lib/presentation/guardians/guardian_screen.dart)):** Replaced broad provider `watch`es with narrow `.select(...)` selectors so 2-second GPS ticks no longer rebuild `AuthGate`, `HomeScreen`, tabs, or overlays.
- **Verification:** `flutter analyze --no-pub` and `py_compile` passed on all modified files (`flutter test` / `pytest` pending PowerShell run).








---

## Entry #24 — OTP Verification Normalization, Auto-Submit Guard & Honest Error Surfacing
- **Implemented:**
  - **Backend E.164 Consistency ([validators.py](file:///d:/Project-RahbAR-FYP/rahbar-backend/app/schemas/validators.py), [otp_service.py](file:///d:/Project-RahbAR-FYP/rahbar-backend/app/application/services/otp_service.py), [dev.py](file:///d:/Project-RahbAR-FYP/rahbar-backend/app/infrastructure/sms/dev.py), [auth.py](file:///d:/Project-RahbAR-FYP/rahbar-backend/app/api/v1/auth.py), [auth_service.py](file:///d:/Project-RahbAR-FYP/rahbar-backend/app/application/services/auth_service.py)):** Added `normalize_pakistani_phone()` (`03XX` / `923XX` / `3XX` / `00` / punctuation-stripped -> `+923XXXXXXXXX`) and wired it identically across `PhoneMixin`, `OTPService`, `derive_dev_otp_redis_key` (`LocalDevSmsService` + `/dev/otp/{phone_number}`), and `AuthService.verify_and_login` (plus missing `rahbar_account_number` backfill and `.strip()` on `raw_otp`).
  - **Flutter Wire Normalization & Race/Error Fixes ([auth_repository.dart](file:///d:/Project-RahbAR-FYP/lib/data/repositories/auth_repository.dart), [auth_controller.dart](file:///d:/Project-RahbAR-FYP/lib/application/auth/auth_controller.dart), [otp_screen.dart](file:///d:/Project-RahbAR-FYP/lib/presentation/auth/otp_screen.dart), [otp_code_input.dart](file:///d:/Project-RahbAR-FYP/lib/presentation/auth/components/otp_code_input.dart)):** Normalized phone numbers in `AuthRepository.normalizePhone()` across `requestOtp`, `verifyOtp`, and `getDevOtp` (with `Uri.encodeComponent` on `/dev/otp/{phone}`); parsed backend JSON `detail` / HTTP status codes in `AuthController._extractErrorMessage` instead of masking errors as `'Invalid or expired OTP.'`; added strict 6-digit sanitization and `_lastAutoSubmittedOtp` single-submit guard in `OtpScreen`, plus `mounted` guards in `OtpCodeInput`.
  - **Regression Tests ([test_api_auth.py](file:///d:/Project-RahbAR-FYP/rahbar-backend/tests/test_api_auth.py), [test_api_guardians.py](file:///d:/Project-RahbAR-FYP/rahbar-backend/tests/test_api_guardians.py), [auth_controller_test.dart](file:///d:/Project-RahbAR-FYP/test/auth_controller_test.dart), [otp_code_input_test.dart](file:///d:/Project-RahbAR-FYP/test/otp_code_input_test.dart)):** Added end-to-end backend `03XXXXXXXXX` dev-OTP flow tests (new & existing users), Flutter repository normalization & error-surfacing tests, new-user `profileRequired` auto-fill test, and fixed `_make_user` `NameError` in `test_api_guardians.py`.
- **Verification:** `flutter analyze --no-pub` (0 issues on 6 modified Dart files) and `py_compile` passed on all modified Python files (`pytest` and `flutter test` ready for PowerShell run).

---

## Entry #25 — Phase 1 Field-Test Closure (Guardian UX, Live Sync & SOS History) + Phase 2 Roadmap
- **Completed Phase 1 Field-Test Fixes (Verified on Android & Railway):**
  - **Railway Deployment & Stale Postgres Fix ([database.py](file:///d:/Project-RahbAR-FYP/rahbar-backend/app/core/database.py), [auth_service.py](file:///d:/Project-RahbAR-FYP/rahbar-backend/app/application/services/auth_service.py)):** Switched Railway production deployment branch to `main` and eliminated stale idle `asyncpg` `InterfaceError` 500 crashes via SQLAlchemy `pool_pre_ping=True`, `pool_recycle=240`, `pool_timeout=30`, `pool_size=5`, `max_overflow=10`, and single-retry DB reconnect inside `AuthService.verify_and_login`.
  - **Dev OTP Self-Healing & Auth Mapping ([otp_service.py](file:///d:/Project-RahbAR-FYP/rahbar-backend/app/application/services/otp_service.py), [auth.py](file:///d:/Project-RahbAR-FYP/rahbar-backend/app/api/v1/auth.py), [auth_repository.dart](file:///d:/Project-RahbAR-FYP/lib/data/repositories/auth_repository.dart), [auth_controller.dart](file:///d:/Project-RahbAR-FYP/lib/application/auth/auth_controller.dart), [otp_screen.dart](file:///d:/Project-RahbAR-FYP/lib/presentation/auth/otp_screen.dart)):** Cleaned up `rahbar:dev:otp:{phone_hash}` on OTP consumption/max-attempts invalidation, added self-healing generation in `GET /api/v1/auth/dev/otp/{phone_number}`, URL-encoded phone lookups, guarded single-submit `_devGetOtp()`, and restricted `'Invalid or expired OTP.'` strictly to HTTP `400`.
  - **Offline Maps Quota & Safety Network Cache ([pakistan_offline_regions.dart](file:///d:/Project-RahbAR-FYP/lib/data/static/pakistan_offline_regions.dart), [offline_map_repository_impl.dart](file:///d:/Project-RahbAR-FYP/lib/data/repositories/offline_map_repository_impl.dart), [offline_map_controller.dart](file:///d:/Project-RahbAR-FYP/lib/application/offline_map_controller.dart), [guardian_local_cache.dart](file:///d:/Project-RahbAR-FYP/lib/data/services/guardian_local_cache.dart)):** Lowered offline package `maxZoom` from `15` to `13` with tightened Lahore/Kasur/Sheikhupura bounds so all 3 fit under Mapbox's 750 cumulative tile cap, mapped 750-tile quota errors to actionable delete guidance, and added user-scoped `GuardianLocalCache` + offline-first Non-RAHBAR emergency contacts + clean offline notice banner.
  - **Live Ward Trip Sync & Guardian Polling ([telemetry_controller.dart](file:///d:/Project-RahbAR-FYP/lib/application/telemetry_controller.dart), [guardian_live_viewer_screen.dart](file:///d:/Project-RahbAR-FYP/lib/presentation/guardians/guardian_live_viewer_screen.dart)):** Triggered immediate `syncPendingRecords()` on trip start/pause/resume and 8-second throttled live sync while travelling online, paired with 6-second auto-polling and recenter updates on `GuardianLiveViewerScreen`.
  - **Pending Guardian Sync & Keyboard UX ([app_shell.dart](file:///d:/Project-RahbAR-FYP/lib/app/app_shell.dart), [guardian_screen.dart](file:///d:/Project-RahbAR-FYP/lib/presentation/guardians/guardian_screen.dart), [guardian_controller.dart](file:///d:/Project-RahbAR-FYP/lib/application/guardian_controller.dart)):** Added Guardians tab-switch refresh, `WidgetsBindingObserver` resume refresh, 10-second pending-request polling, pull-to-refresh, immediate cache overwrite, and `ValueKey` + `FocusNode` reset so `Account #` search opens uppercase QWERTY instead of numeric keypad.
  - **Guardian Feedback Dialogs, Profile View & Ward Labels ([d4e5f6a7b8c9](file:///d:/Project-RahbAR-FYP/rahbar-backend/migrations/versions/d4e5f6a7b8c9_add_ward_relationship_label_to_guardian_links.py), [guardians.py](file:///d:/Project-RahbAR-FYP/rahbar-backend/app/api/v1/guardians.py), [guardian_service.py](file:///d:/Project-RahbAR-FYP/rahbar-backend/app/application/services/guardian_service.py), [guardian.dart](file:///d:/Project-RahbAR-FYP/lib/domain/models/guardian.dart)):** Added `showActionLoadingDialog` / `showActionResultDialog`, requester **View Profile** modal, `"Save As"` ward labeling (`ward_relationship_label` column + Alembic migration + Postgres startup guard + `PATCH /api/v1/guardians/links/{link_id}` edit support).
  - **SOS Triggered & Resolved Trip History ([e5f6a7b8c9d0](file:///d:/Project-RahbAR-FYP/rahbar-backend/migrations/versions/e5f6a7b8c9d0_add_trip_sos_lifecycle_and_resolved_event.py), [trip.py](file:///d:/Project-RahbAR-FYP/rahbar-backend/app/domain/entities/trip.py), [trip_sync_service.py](file:///d:/Project-RahbAR-FYP/rahbar-backend/app/application/services/trip_sync_service.py), [live_viewer_service.py](file:///d:/Project-RahbAR-FYP/rahbar-backend/app/application/services/live_viewer_service.py), [rahbar_tracking_database.dart](file:///d:/Project-RahbAR-FYP/lib/data/local/rahbar_tracking_database.dart), [sqlite_tracking_repository.dart](file:///d:/Project-RahbAR-FYP/lib/data/repositories/sqlite_tracking_repository.dart), [tracking_screen.dart](file:///d:/Project-RahbAR-FYP/lib/presentation/tracking/tracking_screen.dart)):** Added `sos_status` (`none`/`active`/`resolved`), `sos_triggered_at_utc`, `sos_resolved_at_utc`, `sos_resolution_note` on `trips`, `'sos_resolved'` on `trip_events`, SQLite v5→v6 migration, automatic `recordSosResolvedEvent` hook, Live Viewer `is_sos_active` clearing on resolution, and **`SOS Active`** / **`SOS Resolved`** timestamp badges (`"SOS Triggered & Resolved • 1:12 AM → 1:14 AM"`) in Trip History.

- **Next Work — Phase 2 Roadmap:**
  1. **Phase 2 Sprint 1 — Non-Ignorable Mini-Popup SOS Alert (Android 16 / Samsung & Infinix XOS):**
     - Triggered via high-priority FCM data messages so it wakes the app even when swiped closed on Infinix Note 40 4G (Android 16 / XOS) and Samsung devices.
     - Opens a compact, non-dismissible floating mini-popup card (dialog-themed Activity / overlay with `showWhenLocked` + `turnScreenOn`) rather than a full-screen takeover, with a direct **"Track Live Now"** button jumping straight to `GuardianLiveViewerScreen`.
     - Automatically wakes the screen when off, plays a bundled custom **"Rahbar Emergency Alert"** audio clip with continuous vibration on `AudioAttributes.USAGE_ALARM` / `STREAM_ALARM`, temporarily boosts alarm volume even when the phone is muted or low, and restores prior volume upon acknowledgment or `sos_resolved` push.
     - Includes an in-app **Alert Reliability Checklist** guiding guardians through Android 16 & Infinix XOS permissions (`SYSTEM_ALERT_WINDOW`, `USE_FULL_SCREEN_INTENT`, Unrestricted Battery, and XOS Auto-Start).
  2. **Phase 2 Sprint 2 — SOS Anti-Tamper GPS Protection:**
     - Stock Android 16 forbids consumer apps from hard-blocking the OS Quick Settings Location tile, so RAHBAR enforces a **4-layer Anti-Tamper Shield** during active SOS:
       1. Real-time `PROVIDERS_CHANGED_ACTION` / Airplane Mode tamper detection immediately broadcasting `"GPS Disabled / Tamper Alert"` + last verified coordinates + battery `%` to guardians (plus offline SMS fallback).
       2. PIN / Biometric gate required to click **Resolve SOS**.
       3. Persistent GPS re-enable prompt with instant automatic GPS stream resumption if toggled back on.
       4. Guided setup for Android's built-in lock-screen Quick Settings protection (*Lock network & security / Require unlock for Quick Settings*) so Location cannot be toggled from a locked phone.
  3. **Real-Time Push Alerts (FCM):** Instant push notifications for SOS trigger, SOS resolution, guardian invites, and invite acceptance (removing reliance on polling alone).
  4. **Real-Time Live Stream & Background Reliability:** Android Foreground Service hardening for background GPS tracking when screen is locked, plus WebSocket/SSE live tracking upgrades for sub-second marker movement.
  5. **Intelligent Transit & Anomaly Detection:** Route deviation alerts, unexpected prolonged stop detection, and ETA/safe-arrival auto-check-ins.
  6. **Offline SOS & Fallback Resilience:** End-to-end field testing of automatic offline SMS fallback with GPS coordinates and queued offline-to-online trip/SOS sync reconciliation.
  7. **Production Release Hardening:** Disable debug OTP routes in production env, configure signed Release APK/AAB build, refresh token edge-case soak testing, and final security/RBAC audit.
