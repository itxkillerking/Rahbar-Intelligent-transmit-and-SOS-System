---
name: rahbar-android-native
description: Native Android Kotlin engineering rules for RAHBAR. Enforces strict separation between the Silent Danger specialUse foreground service and any location tracking foreground service, Android 14+ permission rules, shared Mapbox TileStore discipline, and memory-safe Gradle builds.
---

# RAHBAR Native Android Guidelines

Use this skill whenever modifying files under `android/`, platform `MethodChannel` bridges, foreground services, or native Android permissions/widgets.

## 1. Non-Negotiable Service Separation
- **Keep `RahbarProtectionService` untouched and separate:** `RahbarProtectionService.kt` runs with `android:foregroundServiceType="specialUse"` (`Emergency hardware trigger detection`) and `SideButtonPatternDetector.kt` (`ACTION_SCREEN_ON` / `ACTION_SCREEN_OFF`). Never repurpose, merge, or rewrite it to run continuous trip GPS tracking.
- **Separate Location Foreground Service:** Any continuous trip GPS tracking must use its own dedicated foreground service configured with `android:foregroundServiceType="location"` and `FOREGROUND_SERVICE_LOCATION`, started from the visible, user-initiated trip flow.
- **Preserve Existing Subsystems:** Do not alter `QuickSOSWidgetProvider.kt`, `EvidenceWidgetProvider.kt`, `WidgetActionReceiver.kt`, `WidgetFlutterEngineHelper.kt`, `WidgetStateManager.kt`, or `RahbarApplication.kt` unless explicitly tasked.

## 2. Android 14+ Permissions & Background Rules
- Always declare `INTERNET`, `ACCESS_FINE_LOCATION`, `ACCESS_COARSE_LOCATION`, `FOREGROUND_SERVICE`, and `FOREGROUND_SERVICE_LOCATION` cleanly in `android/app/src/main/AndroidManifest.xml` (do not rely on `debug/AndroidManifest.xml` for `INTERNET`).
- On Android 14+ (API 34+), starting a `location` foreground service from the background fails if the app only holds while-in-use location permission. Start trip tracking from a visible foreground UI flow, show an explicit ongoing notification with pause/stop controls, and handle denied/approximate/disabled location states honestly.
- Assess Google Play policy before ever adding `ACCESS_BACKGROUND_LOCATION`.

## 3. Mapbox Native & Shared `TileStore` Rules
- When adding the native Android Navigation SDK alongside `mapbox_maps_flutter`, both layers **must share the same `TileStore` instance** so offline routing reads the tiles/navigation packages downloaded by the app.
- Never commit `MAPBOX_DOWNLOADS_TOKEN` (`sk.*`) or public tokens (`pk.*`) into `android/gradle.properties`, `settings.gradle.kts`, or Git. Read `MAPBOX_DOWNLOADS_TOKEN` via `providers.gradleProperty("MAPBOX_DOWNLOADS_TOKEN")` from the developer's local `~/.gradle/gradle.properties`.

## 4. Memory-Safe Build & Verification Commands
Always run Android Gradle builds using memory-safe flags on this workstation:
```powershell
cd android
.\gradlew assembleDebug --no-daemon --max-workers=2
```
Never report an Android change as verified without compiling a real APK (`assembleDebug`) and testing hardware/service behavior on a physical Android device (e.g., Samsung Galaxy A17 Android 16).
