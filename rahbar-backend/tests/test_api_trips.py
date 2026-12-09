import uuid
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace

import pytest
from httpx import ASGITransport, AsyncClient

from app.api.dependencies import get_current_user, get_db
from app.core.security import create_refresh_token
from app.domain.entities.trip import TrackPoint, Trip, TripEvent, TripRoute
from app.domain.entities.user import User
from app.main import app


class _ScalarResult:
    def __init__(self, rows):
        self._rows = list(rows)

    def all(self):
        return list(self._rows)


class _ExecuteResult:
    def __init__(self, rows=None, scalar_value=None):
        self._rows = list(rows or [])
        self._scalar_value = scalar_value

    def scalar_one_or_none(self):
        return self._rows[0] if self._rows else None

    def scalar_one(self):
        if self._scalar_value is not None:
            return self._scalar_value
        return self._rows[0]

    def scalars(self):
        return _ScalarResult(self._rows)


class InMemoryTripDb:
    """Minimal AsyncSession double supporting TripSyncService SQLAlchemy queries."""

    def __init__(self):
        self.trips: dict[str, Trip] = {}
        self.points: dict[str, TrackPoint] = {}
        self.events: dict[str, TripEvent] = {}
        self.routes: dict[str, TripRoute] = {}
        self._pending: list[object] = []

    def add(self, obj: object) -> None:
        self._pending.append(obj)

    async def commit(self) -> None:
        for obj in self._pending:
            if isinstance(obj, Trip):
                self.trips[str(obj.trip_id)] = obj
            elif isinstance(obj, TrackPoint):
                self.points[str(obj.point_id)] = obj
            elif isinstance(obj, TripEvent):
                self.events[str(obj.event_id)] = obj
            elif isinstance(obj, TripRoute):
                self.routes[str(obj.route_id)] = obj
        self._pending.clear()

    async def rollback(self) -> None:
        self._pending.clear()

    async def close(self) -> None:
        pass

    async def execute(self, stmt):
        sql = str(stmt)
        params = stmt.compile().params

        if "count(*)" in sql.lower():
            trip_id = str(next(iter(params.values())))
            if "FROM track_points" in sql:
                cnt = sum(1 for p in self.points.values() if str(p.trip_id) == trip_id)
            elif "FROM trip_events" in sql:
                cnt = sum(1 for e in self.events.values() if str(e.trip_id) == trip_id)
            else:
                cnt = sum(1 for r in self.routes.values() if str(r.trip_id) == trip_id)
            return _ExecuteResult(scalar_value=cnt)

        if "FROM trips" in sql:
            if "trips.trip_id" in sql:
                target_id = str(next(iter(params.values())))
                row = self.trips.get(target_id)
                return _ExecuteResult([row] if row is not None else [])
            owner_id = str(next(iter(params.values())))
            rows = sorted(
                (t for t in self.trips.values() if str(t.owner_user_id) == owner_id),
                key=lambda t: t.started_at_utc,
                reverse=True,
            )
            return _ExecuteResult(rows)

        if "FROM track_points" in sql:
            wanted_ids = set()
            trip_id = None
            wanted_seqs = set()
            for k, v in params.items():
                if "point_id" in k:
                    vals = v if isinstance(v, (list, tuple, set)) else [v]
                    wanted_ids.update(str(x) for x in vals)
                elif "trip_id" in k:
                    trip_id = str(v)
                elif "sequence_no" in k:
                    vals = v if isinstance(v, (list, tuple, set)) else [v]
                    wanted_seqs.update(int(x) for x in vals)
            rows = [
                p
                for p in self.points.values()
                if str(p.point_id) in wanted_ids
                or (trip_id is not None and str(p.trip_id) == trip_id and p.sequence_no in wanted_seqs)
            ]
            return _ExecuteResult(rows)

        if "FROM trip_events" in sql:
            wanted_ids = set()
            for v in params.values():
                vals = v if isinstance(v, (list, tuple, set)) else [v]
                wanted_ids.update(str(x) for x in vals)
            rows = [e for e in self.events.values() if str(e.event_id) in wanted_ids]
            return _ExecuteResult(rows)

        if "FROM trip_routes" in sql:
            wanted_ids = set()
            trip_id = None
            wanted_vers = set()
            for k, v in params.items():
                if "route_id" in k:
                    vals = v if isinstance(v, (list, tuple, set)) else [v]
                    wanted_ids.update(str(x) for x in vals)
                elif "trip_id" in k:
                    trip_id = str(v)
                elif "version_no" in k:
                    vals = v if isinstance(v, (list, tuple, set)) else [v]
                    wanted_vers.update(int(x) for x in vals)
            rows = [
                r
                for r in self.routes.values()
                if str(r.route_id) in wanted_ids
                or (trip_id is not None and str(r.trip_id) == trip_id and r.version_no in wanted_vers)
            ]
            return _ExecuteResult(rows)

        return _ExecuteResult([])


def _make_user(user_id: uuid.UUID | None = None) -> User:
    return SimpleNamespace(
        id=user_id or uuid.uuid4(),
        phone_number="+923001234567",
        phone_verified=True,
        profile_completed=True,
        account_status="active",
    )  # type: ignore[return-value]


@pytest.mark.asyncio
async def test_trips_endpoints_require_access_jwt():
    transport = ASGITransport(app=app)
    refresh = create_refresh_token({"sub": str(uuid.uuid4())})
    async with AsyncClient(transport=transport, base_url="http://test") as ac:
        res_no_auth = await ac.get("/api/v1/trips")
        res_refresh = await ac.get(
            "/api/v1/trips",
            headers={"Authorization": f"Bearer {refresh}"},
        )
        assert res_no_auth.status_code == 401
        assert res_refresh.status_code == 401


@pytest.mark.asyncio
async def test_trip_upsert_batch_idempotency_ownership_and_label_policy():
    db = InMemoryTripDb()
    owner = _make_user()
    other_user = _make_user()
    active_user = {"current": owner}

    async def override_db():
        yield db

    def override_user():
        return active_user["current"]

    app.dependency_overrides[get_db] = override_db
    app.dependency_overrides[get_current_user] = override_user

    trip_id = str(uuid.uuid4())
    point1 = str(uuid.uuid4())
    point2 = str(uuid.uuid4())
    point_seq_conflict = str(uuid.uuid4())
    event1 = str(uuid.uuid4())
    event_temp = str(uuid.uuid4())
    event_offline = str(uuid.uuid4())
    route1 = str(uuid.uuid4())

    t0 = datetime(2026, 12, 8, 9, 0, 0, tzinfo=timezone.utc)
    t1 = t0 + timedelta(seconds=30)

    try:
        transport = ASGITransport(app=app)
        async with AsyncClient(transport=transport, base_url="http://test") as ac:
            # 1. Create trip accepting Batch 6 local_anonymous / operation extras
            res = await ac.post(
                "/api/v1/trips",
                json={
                    "operation": "create",
                    "owner_user_id": "local_anonymous",
                    "trip_id": trip_id,
                    "status": "active",
                    "started_at_utc": t0.isoformat(),
                    "origin_lat": 31.5204,
                    "origin_lng": 74.3587,
                    "current_route_version": 0,
                    "offline_package_id": "pk-punjab-lahore",
                    "created_at_utc": t0.isoformat(),
                    "updated_at_utc": t0.isoformat(),
                },
            )
            assert res.status_code == 200
            assert res.json()["accepted_ids"] == [trip_id]
            assert str(db.trips[trip_id].owner_user_id) == str(owner.id)

            # 2. Out-of-order older upsert replay yields duplicate_ids cleanly
            res_old = await ac.post(
                "/api/v1/trips",
                json={
                    "trip_id": trip_id,
                    "status": "planned",
                    "started_at_utc": t0.isoformat(),
                    "created_at_utc": t0.isoformat(),
                    "updated_at_utc": (t0 - timedelta(seconds=5)).isoformat(),
                },
            )
            assert res_old.status_code == 200
            assert res_old.json()["duplicate_ids"] == [trip_id]
            assert db.trips[trip_id].status == "active"

            # 3. Batched track points + idempotent retry + sequence conflict rejection
            points_res = await ac.post(
                f"/api/v1/trips/{trip_id}/points/batch",
                json={
                    "points": [
                        {
                            "point_id": point1,
                            "trip_id": trip_id,
                            "sequence_no": 1,
                            "captured_at_utc": t0.isoformat(),
                            "latitude": 31.5204,
                            "longitude": 74.3587,
                            "accuracy_m": 6.5,
                            "speed_mps": 8.4,
                            "provider": "fused",
                            "is_mocked": False,
                        },
                        {
                            "point_id": point2,
                            "trip_id": trip_id,
                            "sequence_no": 2,
                            "captured_at_utc": t1.isoformat(),
                            "latitude": 31.5214,
                            "longitude": 74.3587,
                            "accuracy_m": 7.0,
                            "speed_mps": 9.1,
                            "provider": "fused",
                            "is_mocked": False,
                        },
                    ]
                },
            )
            assert points_res.status_code == 200
            assert points_res.json()["accepted_ids"] == [point1, point2]
            assert points_res.json()["duplicate_ids"] == []
            assert points_res.json()["rejected"] == []

            # Retry same point1 + conflicting different UUID reusing sequence_no=1
            points_retry = await ac.post(
                f"/api/v1/trips/{trip_id}/points/batch",
                json={
                    "points": [
                        {
                            "point_id": point1,
                            "trip_id": trip_id,
                            "sequence_no": 1,
                            "captured_at_utc": t0.isoformat(),
                            "latitude": 31.5204,
                            "longitude": 74.3587,
                            "provider": "fused",
                        },
                        {
                            "point_id": point_seq_conflict,
                            "trip_id": trip_id,
                            "sequence_no": 1,
                            "captured_at_utc": t0.isoformat(),
                            "latitude": 31.5209,
                            "longitude": 74.3587,
                            "provider": "fused",
                        },
                    ]
                },
            )
            assert points_retry.status_code == 200
            assert points_retry.json()["duplicate_ids"] == [point1]
            assert len(points_retry.json()["rejected"]) == 1
            assert points_retry.json()["rejected"][0]["id"] == point_seq_conflict

            # 4. Events batch: strips temporary_display, persists approved_dataset & permanent_mapbox
            events_res = await ac.post(
                f"/api/v1/trips/{trip_id}/events/batch",
                json={
                    "events": [
                        {
                            "event_id": event1,
                            "trip_id": trip_id,
                            "event_type": "trip_started",
                            "occurred_at_utc": t0.isoformat(),
                            "latitude": 31.5204,
                            "longitude": 74.3587,
                            "place_label": None,
                            "label_source": "unresolved",
                        },
                        {
                            "event_id": event_temp,
                            "trip_id": trip_id,
                            "event_type": "trip_paused",
                            "occurred_at_utc": t1.isoformat(),
                            "latitude": 31.5214,
                            "longitude": 74.3587,
                            "place_label": "Near Temporary Leak",
                            "label_source": "temporary_display",
                            "resolved_at_utc": t1.isoformat(),
                        },
                        {
                            "event_id": event_offline,
                            "trip_id": trip_id,
                            "event_type": "trip_resumed",
                            "occurred_at_utc": t1.isoformat(),
                            "latitude": 31.5214,
                            "longitude": 74.3587,
                            "place_label": "Near Gulberg III, Lahore",
                            "label_source": "approved_dataset",
                            "resolved_at_utc": t1.isoformat(),
                        },
                    ]
                },
            )
            assert events_res.status_code == 200
            assert events_res.json()["accepted_ids"] == [event1, event_temp, event_offline]
            assert db.events[event_temp].place_label is None
            assert db.events[event_temp].label_source == "unresolved"
            assert db.events[event_offline].place_label == "Near Gulberg III, Lahore"
            assert db.events[event_offline].label_source == "approved_dataset"

            # Upgrade unresolved event1 with permanent_mapbox label
            upgrade_res = await ac.post(
                f"/api/v1/trips/{trip_id}/events/batch",
                json={
                    "events": [
                        {
                            "event_id": event1,
                            "trip_id": trip_id,
                            "event_type": "trip_started",
                            "occurred_at_utc": t0.isoformat(),
                            "latitude": 31.5204,
                            "longitude": 74.3587,
                            "place_label": "Near Model Town, Lahore",
                            "label_source": "permanent_mapbox",
                            "resolved_at_utc": t1.isoformat(),
                        }
                    ]
                },
            )
            assert upgrade_res.status_code == 200
            assert upgrade_res.json()["accepted_ids"] == [event1]
            assert db.events[event1].place_label == "Near Model Town, Lahore"

            # 5. Append-only routes batch
            routes_res = await ac.post(
                f"/api/v1/trips/{trip_id}/routes/batch",
                json={
                    "routes": [
                        {
                            "route_id": route1,
                            "trip_id": trip_id,
                            "version_no": 1,
                            "origin_lat": 31.5204,
                            "origin_lng": 74.3587,
                            "destination_lat": 31.5497,
                            "destination_lng": 74.3436,
                            "geometry_json": "[[74.3587,31.5204],[74.3436,31.5497]]",
                            "distance_m": 3600.0,
                            "duration_s": 420.0,
                            "router_origin": "mapbox_offline",
                            "created_at_utc": t0.isoformat(),
                        }
                    ]
                },
            )
            assert routes_res.status_code == 200
            assert routes_res.json()["accepted_ids"] == [route1]

            # 6. PATCH trip to stopped
            patch_res = await ac.patch(
                f"/api/v1/trips/{trip_id}",
                json={
                    "status": "stopped",
                    "ended_at_utc": t1.isoformat(),
                    "updated_at_utc": t1.isoformat(),
                },
            )
            assert patch_res.status_code == 200
            assert db.trips[trip_id].status == "stopped"

            # 7. Detail endpoint counts match
            detail_res = await ac.get(f"/api/v1/trips/{trip_id}")
            assert detail_res.status_code == 200
            assert detail_res.json()["point_count"] == 2
            assert detail_res.json()["event_count"] == 3
            assert detail_res.json()["route_count"] == 1

            # 8. Ownership boundary enforced across users (403)
            active_user["current"] = other_user
            forb_res = await ac.post(
                f"/api/v1/trips/{trip_id}/points/batch",
                json={
                    "points": [
                        {
                            "point_id": str(uuid.uuid4()),
                            "trip_id": trip_id,
                            "sequence_no": 3,
                            "captured_at_utc": t1.isoformat(),
                            "latitude": 31.52,
                            "longitude": 74.35,
                        }
                    ]
                },
            )
            assert forb_res.status_code == 403
            list_other = await ac.get("/api/v1/trips")
            assert list_other.status_code == 200
            assert list_other.json() == []
    finally:
        app.dependency_overrides.clear()


@pytest.mark.asyncio
async def test_trip_events_batch_supports_gps_movement_events_and_osm_nominatim_upgrade():
    db = InMemoryTripDb()
    owner = _make_user()

    async def override_db():
        yield db

    def override_user():
        return owner

    app.dependency_overrides[get_db] = override_db
    app.dependency_overrides[get_current_user] = override_user

    trip_id = str(uuid.uuid4())
    evt_gps_lost = str(uuid.uuid4())
    evt_gps_restored = str(uuid.uuid4())
    evt_stopped = str(uuid.uuid4())
    evt_resumed = str(uuid.uuid4())
    evt_temp = str(uuid.uuid4())
    evt_offline_upgrade = str(uuid.uuid4())

    t0 = datetime(2026, 12, 9, 10, 0, 0, tzinfo=timezone.utc)

    try:
        transport = ASGITransport(app=app)
        async with AsyncClient(transport=transport, base_url="http://test") as ac:
            trip_res = await ac.post(
                "/api/v1/trips",
                json={
                    "trip_id": trip_id,
                    "status": "active",
                    "started_at_utc": t0.isoformat(),
                    "created_at_utc": t0.isoformat(),
                    "updated_at_utc": t0.isoformat(),
                },
            )
            assert trip_res.status_code == 200

            batch_res = await ac.post(
                f"/api/v1/trips/{trip_id}/events/batch",
                json={
                    "events": [
                        {
                            "event_id": evt_gps_lost,
                            "trip_id": trip_id,
                            "event_type": "gps_lost",
                            "occurred_at_utc": t0.isoformat(),
                            "latitude": 31.5810,
                            "longitude": 74.3505,
                            "place_label": "Lahore, Punjab",
                            "label_source": "approved_dataset",
                        },
                        {
                            "event_id": evt_gps_restored,
                            "trip_id": trip_id,
                            "event_type": "gps_restored",
                            "occurred_at_utc": (t0 + timedelta(seconds=15)).isoformat(),
                            "latitude": 31.5818,
                            "longitude": 74.3510,
                            "place_label": "Near Sultanpura Station, Lahore",
                            "label_source": "osm_nominatim",
                            "resolved_at_utc": (t0 + timedelta(seconds=16)).isoformat(),
                        },
                        {
                            "event_id": evt_stopped,
                            "trip_id": trip_id,
                            "event_type": "movement_stopped",
                            "occurred_at_utc": (t0 + timedelta(seconds=90)).isoformat(),
                            "latitude": 31.5818,
                            "longitude": 74.3510,
                            "place_label": "Near Sultanpura Station, Lahore",
                            "label_source": "osm_nominatim",
                        },
                        {
                            "event_id": evt_resumed,
                            "trip_id": trip_id,
                            "event_type": "movement_resumed",
                            "occurred_at_utc": (t0 + timedelta(seconds=150)).isoformat(),
                            "latitude": 31.5825,
                            "longitude": 74.3520,
                            "place_label": "GT Road, Lahore",
                            "label_source": "osm_nominatim",
                            "payload_json": {"stop_duration_sec": 60},
                        },
                        {
                            "event_id": evt_temp,
                            "trip_id": trip_id,
                            "event_type": "trip_started",
                            "occurred_at_utc": t0.isoformat(),
                            "place_label": "Ephemeral Mapbox String",
                            "label_source": "temporary_display",
                        },
                        {
                            "event_id": evt_offline_upgrade,
                            "trip_id": trip_id,
                            "event_type": "trip_paused",
                            "occurred_at_utc": (t0 + timedelta(seconds=200)).isoformat(),
                            "place_label": "Lahore, Punjab",
                            "label_source": "approved_dataset",
                        },
                    ]
                },
            )
            assert batch_res.status_code == 200
            assert set(batch_res.json()["accepted_ids"]) == {
                evt_gps_lost,
                evt_gps_restored,
                evt_stopped,
                evt_resumed,
                evt_temp,
                evt_offline_upgrade,
            }
            assert db.events[evt_gps_restored].label_source == "osm_nominatim"
            assert db.events[evt_gps_restored].place_label == "Near Sultanpura Station, Lahore"
            assert db.events[evt_stopped].event_type == "movement_stopped"
            assert db.events[evt_resumed].payload_json == {"stop_duration_sec": 60}
            assert db.events[evt_temp].place_label is None
            assert db.events[evt_temp].label_source == "unresolved"

            # Re-sync unresolved + offline approved_dataset events with osm_nominatim upgrade
            upgrade_res = await ac.post(
                f"/api/v1/trips/{trip_id}/events/batch",
                json={
                    "events": [
                        {
                            "event_id": evt_temp,
                            "trip_id": trip_id,
                            "event_type": "trip_started",
                            "occurred_at_utc": t0.isoformat(),
                            "place_label": "Bhobtian Chowk, Lahore",
                            "label_source": "osm_nominatim",
                            "resolved_at_utc": (t0 + timedelta(seconds=220)).isoformat(),
                        },
                        {
                            "event_id": evt_offline_upgrade,
                            "trip_id": trip_id,
                            "event_type": "trip_paused",
                            "occurred_at_utc": (t0 + timedelta(seconds=200)).isoformat(),
                            "place_label": "Near Thokar Niaz Baig, Lahore",
                            "label_source": "osm_nominatim",
                            "resolved_at_utc": (t0 + timedelta(seconds=220)).isoformat(),
                        },
                    ]
                },
            )
            assert upgrade_res.status_code == 200
            assert set(upgrade_res.json()["accepted_ids"]) == {evt_temp, evt_offline_upgrade}
            assert db.events[evt_temp].label_source == "osm_nominatim"
            assert db.events[evt_temp].place_label == "Bhobtian Chowk, Lahore"
            assert db.events[evt_offline_upgrade].label_source == "osm_nominatim"
            assert db.events[evt_offline_upgrade].place_label == "Near Thokar Niaz Baig, Lahore"
    finally:
        app.dependency_overrides.clear()

