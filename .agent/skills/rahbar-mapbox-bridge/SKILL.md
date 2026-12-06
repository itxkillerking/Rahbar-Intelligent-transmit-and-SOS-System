---
name: rahbar-mapbox-bridge
description: Mapbox Maps SDK for Flutter (^3.36.0) and Android Navigation SDK integration rules for RAHBAR. Enforces dual-token security, shared TileStore verification, separation of map tiles vs. routing vs. search/geocoding, and gated PoC validation.
---

# RAHBAR Mapbox & Navigation Bridge Guidelines

Use this skill whenever configuring Mapbox dependencies, Gradle repositories, offline region downloads, Flutter-to-Kotlin navigation channels, or geocoding/search adapters.

## 1. Dual-Token Security Model
- **Secret Downloads Token (`sk.*`, `Downloads:Read` scope):** Used strictly by Gradle at build time from the developer's local `~/.gradle/gradle.properties` (`MAPBOX_DOWNLOADS_TOKEN`). **Never commit `sk.*` tokens to `android/gradle.properties`, `settings.gradle.kts`, or Git.**
- **Public Access Token (`pk.*`):** Passed at build/run time via `--dart-define=ACCESS_TOKEN=pk....` and initialized cleanly via `MapboxOptions.setAccessToken(const String.fromEnvironment('ACCESS_TOKEN'))` in `lib/main.dart`. Never commit live tokens into tracked source files.

## 2. Do Not Confuse Three Offline Capabilities
Verify and label each capability separately — **a map-tile package alone is NOT offline navigation**:
1. **Visual Map Tiles (`OfflineManager.loadStylePack` + `TileStore.loadTileRegion`):** Lets `MapWidget` render roads, labels, and map detail offline.
2. **Navigation Routing Graph (Android Navigation SDK + routing tiles in `TileStore`):** Lets the routing engine calculate routes and reroute offline inside downloaded coverage.
3. **Offline Search / Reverse Geocoding:** Mapbox Android Offline Search is a premium/entitlement-gated feature; verify account enablement, Pakistan coverage, and storage licensing before relying on it.

## 3. Critical Flutter / Kotlin Integration Gate
- `mapbox_maps_flutter` (`^3.36.0`) renders the Flutter `MapWidget` and manages Flutter offline `OfflineManager` / `TileStore` calls, whereas the Mapbox Navigation SDK is native Android (`Kotlin`) without an official first-party Flutter wrapper.
- Before building full navigation UI, prove via a focused integration batch that:
  1. Flutter `mapbox_maps_flutter` builds cleanly under the repo's AGP/Gradle setup (`AGP 9.1.0` / `Gradle 9.3.1`).
  2. One small Lahore test area downloads, persists across app restart, renders with Wi-Fi + mobile data disabled, and deletes cleanly (`OfflineSwitch.shared.setMapboxStackConnected(false)` for stack simulation + real airplane/offline phone check).
  3. Flutter maps and native Android Navigation SDK share the **exact same `TileStore`** instance for offline route requests and off-route rerouting.
- If Mapbox licensing, Pakistan coverage, offline routing, or Flutter/Kotlin `TileStore` sharing hits a blocker, pause and evaluate **MapLibre Flutter + a dedicated offline routing engine** before proceeding.

## 4. Package Quotas & Sizing Discipline
- Mapbox `TileStore` caps tile packs (default 750 packs). Always test with small city/area polygons (e.g., Gulberg/Model Town in Lahore) during PoCs rather than province-wide downloads, expose package size estimates + delete/update controls, and map Province → City/Area selection to explicit geographic boundaries/polygons.
