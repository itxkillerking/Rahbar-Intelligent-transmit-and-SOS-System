---
name: rahbar-offline-tracking
description: Offline-first tracking data architecture for RAHBAR. Enforces local SQLite-first persistence, per-record UUID outbox deduplication, append-only journey/route history, strict separation of connectivity vs. server acknowledgement, and reverse-geocoding rights compliance.
---

# RAHBAR Offline Tracking & Data Integrity Guidelines

Use this skill whenever designing or modifying `TrackingController` / `TelemetryController`, SQLite schemas, tracking repositories, backend tracking APIs, or Guardian/Command Center trip timelines.

## 1. Local-First SQLite Outbox & Delivery Truth
- **Save Locally Before Syncing:** Every `TrackPoint` and `TripEvent` must receive a client-generated UUID (`uuid`) and be written to local SQLite (`sync_status = 'pending'`) in the same local transaction before any network upload is attempted.
- **Connectivity Is NOT Delivery:** `connectivity_plus` (`ConnectivityServiceImpl`) only indicates interface link state (Wi-Fi/mobile attached). **Never mark records `'synced'` when connectivity returns or after a fake timer.**
- **Per-Record Server Acknowledgement:** Keep records `'pending'` (or `'retry_required'` with bounded exponential backoff) until the authenticated FastAPI backend responds with explicit **per-record UUID acknowledgements** (`deduplicate` on server by `point_id` / `event_id`).

## 2. Append-Only Journey & Route Versioning
- Use separate entities/tables for `Trip`, `TrackPoint` (`trip_id + sequence_no`), `RouteVersion`, `TripEvent`, and `LocationLabel`.
- **Never Overwrite History:**
  - `destination_changed` must store `old_value`, `new_value`, UTC timestamp, coordinates, place label, `route_version_before`, and `route_version_after`.
  - `route_deviation` and `route_recalculated` are distinct events and must never be collapsed into a generic `route_changed` event or silently overwrite `route_version_1`.
  - Preserve raw `latitude`, `longitude`, `accuracy_m`, and `captured_at_utc` as the immutable source of truth.

## 3. Pause / Stop Policy & SOS Linkage
- When the user pauses a trip (`trip_paused`), routine continuous trip sampling must stop (or follow an explicitly approved reduced policy) until `trip_resumed`.
- Never silently restart normal trip sampling while paused unless a separate, permission-compliant SOS rule applies.
- When `sos_activated` occurs during an active trip, link the emergency reference to `trip_id` without duplicating or breaking `EmergencyController`.

## 4. Reverse Geocoding & Privacy Boundaries
- Attach readable place labels (`"Near [place]"`, `"Place name unavailable"`, never guessed street names) only to key events (`trip_started`, `destination_changed`, `route_deviation`, `route_recalculated`, `trip_paused`, `trip_resumed`, `sos_activated`, `trip_stopped`/`trip_completed`) — do not spam geocoding requests on every raw GPS tick.
- Check Mapbox Geocoding storage rights before persisting online results (default *Temporary* Mapbox geocoding prohibits database caching; persistent storage requires *Permanent* geocoding rights or an approved dataset).
- **Access Control:** Every trip/point/event belongs to `owner_user_id`. Backend endpoints must enforce ownership, accepted Guardian sharing permissions, and auditable Command Center roles. Never log precise coordinates or JWTs in ordinary debug logs.
- **Scope Lock:** Do not reintroduce Smart Transit, bus passenger CNIC verification, or criminal-database check-post workflows.
