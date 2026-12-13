import uuid
from datetime import datetime, timedelta, timezone

import pytest
from httpx import ASGITransport, AsyncClient

from app.api.dependencies import get_current_user, get_db
from app.domain.entities.guardian import (
    EmergencyContact,
    GuardianLink,
    LocationViewAuditLog,
)
from app.domain.entities.profile import UserProfile
from app.domain.entities.trip import TrackPoint, Trip, TripEvent, TripRoute
from app.domain.entities.user import User
from app.main import app


class _ScalarResult:
    def __init__(self, rows):
        self._rows = list(rows)

    def all(self):
        return list(self._rows)


class _ExecuteResult:
    def __init__(self, rows=None):
        self._rows = list(rows or [])

    def scalar_one_or_none(self):
        return self._rows[0] if self._rows else None

    def scalars(self):
        return _ScalarResult(self._rows)


class InMemoryGuardianDb:
    """In-memory AsyncSession double for Guardian & Live Viewer integration tests."""

    def __init__(self):
        self.users: dict[str, User] = {}
        self.profiles: dict[str, UserProfile] = {}
        self.links: dict[str, GuardianLink] = {}
        self.contacts: dict[str, EmergencyContact] = {}
        self.audit_logs: list[LocationViewAuditLog] = []
        self.trips: dict[str, Trip] = {}
        self.points: dict[str, TrackPoint] = {}
        self.routes: dict[str, TripRoute] = {}
        self.events: dict[str, TripEvent] = {}
        self._pending: list[object] = []
        self._pending_deletes: list[object] = []

    def add(self, obj: object) -> None:
        if getattr(obj, "id", None) is None and isinstance(
            obj, (GuardianLink, EmergencyContact, LocationViewAuditLog)
        ):
            obj.id = uuid.uuid4()
        now = datetime.now(timezone.utc)
        if isinstance(obj, (GuardianLink, EmergencyContact)):
            if getattr(obj, "created_at", None) is None:
                obj.created_at = now
            if getattr(obj, "updated_at", None) is None:
                obj.updated_at = now
        self._pending.append(obj)

    async def delete(self, obj: object) -> None:
        self._pending_deletes.append(obj)

    async def commit(self) -> None:
        for obj in self._pending:
            if isinstance(obj, User):
                self.users[str(obj.id)] = obj
            elif isinstance(obj, UserProfile):
                self.profiles[str(obj.user_id)] = obj
            elif isinstance(obj, GuardianLink):
                self.links[str(obj.id)] = obj
            elif isinstance(obj, EmergencyContact):
                self.contacts[str(obj.id)] = obj
            elif isinstance(obj, LocationViewAuditLog):
                self.audit_logs.append(obj)
            elif isinstance(obj, Trip):
                self.trips[str(obj.trip_id)] = obj
            elif isinstance(obj, TrackPoint):
                self.points[str(obj.point_id)] = obj
            elif isinstance(obj, TripRoute):
                self.routes[str(obj.route_id)] = obj
            elif isinstance(obj, TripEvent):
                self.events[str(obj.event_id)] = obj
        self._pending.clear()

        for obj in self._pending_deletes:
            if isinstance(obj, EmergencyContact):
                self.contacts.pop(str(obj.id), None)
        self._pending_deletes.clear()

    async def rollback(self) -> None:
        self._pending.clear()
        self._pending_deletes.clear()

    async def execute(self, stmt):
        sql = str(stmt)
        params = stmt.compile().params

        if "FROM users" in sql:
            rows = list(self.users.values())
            for k, v in params.items():
                if k.startswith("rahbar_account_number") or k.startswith("upper"):
                    vals = v if isinstance(v, (list, tuple, set)) else [v]
                    wanted = {str(x).strip().upper() for x in vals}
                    rows = [
                        u
                        for u in rows
                        if (u.rahbar_account_number or "").strip().upper() in wanted
                    ]
                elif k.startswith("phone_number") or k.startswith("replace"):
                    vals = set(v if isinstance(v, (list, tuple, set)) else [v])
                    rows = [
                        u
                        for u in rows
                        if u.phone_number in vals
                        or u.phone_number.replace("-", "").replace(" ", "") in vals
                    ]
                elif k.startswith("account_status"):
                    rows = [u for u in rows if u.account_status == v]
                elif k.startswith("id"):
                    vals = v if isinstance(v, (list, tuple, set)) else [v]
                    wanted = {str(x) for x in vals}
                    rows = [u for u in rows if str(u.id) in wanted]
            return _ExecuteResult(rows)

        if "FROM user_profiles" in sql:
            rows = list(self.profiles.values())
            for k, v in params.items():
                if k.startswith("cnic") or k.startswith("replace"):
                    vals = v if isinstance(v, (list, tuple, set)) else [v]
                    wanted = {str(x).replace("-", "").replace(" ", "") for x in vals}
                    rows = [
                        p
                        for p in rows
                        if (p.cnic or "").replace("-", "").replace(" ", "") in wanted
                    ]
                elif k.startswith("user_id"):
                    vals = v if isinstance(v, (list, tuple, set)) else [v]
                    wanted = {str(x) for x in vals}
                    rows = [p for p in rows if str(p.user_id) in wanted]
            return _ExecuteResult(rows)

        if "FROM guardian_links" in sql:
            rows = list(self.links.values())
            if " OR " in sql and "requester_user_id" in sql and "guardian_user_id" in sql:
                uid = str(
                    next(
                        v
                        for k, v in params.items()
                        if k.startswith("requester_user_id") or k.startswith("guardian_user_id")
                    )
                )
                rows = [
                    l
                    for l in rows
                    if str(l.requester_user_id) == uid or str(l.guardian_user_id) == uid
                ]
                for k, v in params.items():
                    if k.startswith("status"):
                        vals = set(v if isinstance(v, (list, tuple, set)) else [v])
                        rows = [l for l in rows if l.status in vals]
            else:
                for k, v in params.items():
                    if k.startswith("id"):
                        rows = [l for l in rows if str(l.id) == str(v)]
                    elif k.startswith("requester_user_id"):
                        rows = [l for l in rows if str(l.requester_user_id) == str(v)]
                    elif k.startswith("guardian_user_id"):
                        rows = [l for l in rows if str(l.guardian_user_id) == str(v)]
                    elif k.startswith("status"):
                        vals = set(v if isinstance(v, (list, tuple, set)) else [v])
                        rows = [l for l in rows if l.status in vals]
            return _ExecuteResult(rows)

        if "FROM emergency_contacts" in sql:
            rows = list(self.contacts.values())
            for k, v in params.items():
                if k.startswith("owner_user_id"):
                    rows = [c for c in rows if str(c.owner_user_id) == str(v)]
                elif k.startswith("id"):
                    rows = [c for c in rows if str(c.id) == str(v)]
            return _ExecuteResult(rows)

        if "FROM trips" in sql:
            rows = list(self.trips.values())
            for k, v in params.items():
                if k.startswith("owner_user_id"):
                    rows = [t for t in rows if str(t.owner_user_id) == str(v)]
                elif k.startswith("trip_id"):
                    vals = v if isinstance(v, (list, tuple, set)) else [v]
                    wanted = {str(x) for x in vals}
                    rows = [t for t in rows if str(t.trip_id) in wanted]
                elif k.startswith("status"):
                    vals = set(v if isinstance(v, (list, tuple, set)) else [v])
                    rows = [t for t in rows if t.status in vals]
            return _ExecuteResult(rows)

        if "FROM track_points" in sql:
            rows = list(self.points.values())
            for k, v in params.items():
                if k.startswith("trip_id"):
                    rows = [p for p in rows if str(p.trip_id) == str(v)]
            return _ExecuteResult(rows)

        if "FROM trip_routes" in sql:
            rows = list(self.routes.values())
            for k, v in params.items():
                if k.startswith("trip_id"):
                    rows = [r for r in rows if str(r.trip_id) == str(v)]
            return _ExecuteResult(rows)

        if "FROM trip_events" in sql:
            rows = list(self.events.values())
            for k, v in params.items():
                if k.startswith("trip_id"):
                    rows = [e for e in rows if str(e.trip_id) == str(v)]
                elif k.startswith("event_type"):
                    rows = [e for e in rows if e.event_type == v]
            rows.sort(key=lambda e: e.occurred_at_utc)
            return _ExecuteResult(rows)

        return _ExecuteResult([])


def _build_user(
    *,
    phone: str,
    account_number: str,
    full_name: str,
    cnic: str | None = None,
    role: str = "user",
    live_share_enabled: bool = True,
) -> tuple[User, UserProfile]:
    uid = uuid.uuid4()
    now = datetime.now(timezone.utc)
    user = User(
        id=uid,
        phone_number=phone,
        rahbar_account_number=account_number,
        role=role,
        live_share_enabled=live_share_enabled,
        phone_verified=True,
        profile_completed=True,
        account_status="active",
        created_at=now,
        updated_at=now,
    )
    profile = UserProfile(
        id=uuid.uuid4(),
        user_id=uid,
        full_name=full_name,
        cnic=cnic,
        created_at=now,
        updated_at=now,
    )
    return user, profile


def _seed_active_trip(
    db: InMemoryGuardianDb,
    owner: User,
    *,
    with_sos: bool = False,
) -> uuid.UUID:
    t0 = datetime.now(timezone.utc) - timedelta(minutes=10)
    trip_id = uuid.uuid4()
    db.trips[str(trip_id)] = Trip(
        trip_id=trip_id,
        owner_user_id=owner.id,
        status="active",
        started_at_utc=t0,
        origin_lat=31.5200,
        origin_lng=74.3500,
        origin_label="Near Liberty Market, Lahore",
        destination_lat=31.5818,
        destination_lng=74.3510,
        destination_label="Sultanpura Station, Lahore",
        current_route_version=1,
        client_created_at_utc=t0,
        client_updated_at_utc=t0,
    )
    pt_id = uuid.uuid4()
    db.points[str(pt_id)] = TrackPoint(
        point_id=pt_id,
        trip_id=trip_id,
        owner_user_id=owner.id,
        sequence_no=1,
        captured_at_utc=t0 + timedelta(seconds=30),
        latitude=31.5500,
        longitude=74.3505,
        accuracy_m=6.0,
        speed_mps=7.5,
        bearing_deg=12.0,
        provider="fused",
        is_mocked=False,
    )
    rt_id = uuid.uuid4()
    db.routes[str(rt_id)] = TripRoute(
        route_id=rt_id,
        trip_id=trip_id,
        owner_user_id=owner.id,
        version_no=1,
        origin_lat=31.5200,
        origin_lng=74.3500,
        destination_lat=31.5818,
        destination_lng=74.3510,
        geometry_json='{"type":"LineString","coordinates":[[74.35,31.52],[74.351,31.5818]]}',
        distance_m=6800.0,
        duration_s=720.0,
        router_origin="mapbox_directions_v5",
        client_created_at_utc=t0,
    )
    evt_start = uuid.uuid4()
    db.events[str(evt_start)] = TripEvent(
        event_id=evt_start,
        trip_id=trip_id,
        owner_user_id=owner.id,
        event_type="trip_started",
        occurred_at_utc=t0,
        latitude=31.5200,
        longitude=74.3500,
        place_label="Near Liberty Market, Lahore",
        label_source="osm_nominatim",
    )
    evt_temp = uuid.uuid4()
    db.events[str(evt_temp)] = TripEvent(
        event_id=evt_temp,
        trip_id=trip_id,
        owner_user_id=owner.id,
        event_type="movement_stopped",
        occurred_at_utc=t0 + timedelta(seconds=60),
        latitude=31.5500,
        longitude=74.3505,
        place_label="Should Be Hidden Temp",
        label_source="temporary_display",
    )
    if with_sos:
        evt_sos = uuid.uuid4()
        db.events[str(evt_sos)] = TripEvent(
            event_id=evt_sos,
            trip_id=trip_id,
            owner_user_id=owner.id,
            event_type="sos_activated",
            occurred_at_utc=t0 + timedelta(seconds=90),
            latitude=31.5500,
            longitude=74.3505,
            place_label="Near Garhi Shahu, Lahore",
            label_source="osm_nominatim",
        )
    return trip_id


@pytest.mark.asyncio
async def test_guardian_lookup_invite_accept_and_anti_stranger_rbac():
    db = InMemoryGuardianDb()
    ward, ward_prof = _build_user(
        phone="+923001112222",
        account_number="RHB-WARD11",
        full_name="Ayesha Khan",
        cnic="3520212345671",
    )
    guardian, guardian_prof = _build_user(
        phone="+923339998888",
        account_number="RHB-GRD222",
        full_name="Tariq Mahmood",
        cnic="3520276543219",
    )
    stranger, stranger_prof = _build_user(
        phone="+923214445555",
        account_number="RHB-STR333",
        full_name="Stranger User",
    )
    for u, p in [(ward, ward_prof), (guardian, guardian_prof), (stranger, stranger_prof)]:
        db.users[str(u.id)] = u
        db.profiles[str(u.id)] = p
    _seed_active_trip(db, ward)

    active_user = {"current": ward}

    async def override_db():
        yield db

    app.dependency_overrides[get_db] = override_db
    app.dependency_overrides[get_current_user] = lambda: active_user["current"]

    try:
        async with AsyncClient(
            transport=ASGITransport(app=app), base_url="http://test"
        ) as ac:
            # 1. Masked lookup by Account #, Phone, and dashed CNIC (never leaks raw CNIC)
            for qtype, qval in [
                ("account_number", "rhb-grd222"),
                ("phone", "0333-9998888"),
                ("cnic", "35202-7654321-9"),
            ]:
                r = await ac.post(
                    "/api/v1/guardians/lookup",
                    json={"query_type": qtype, "query_value": qval},
                )
                assert r.status_code == 200
                body = r.json()
                assert body["display_name"] == "Tariq Mahmood"
                assert body["rahbar_account_number"] == "RHB-GRD222"
                assert body["masked_phone"] == "+92***8888"
                assert "cnic" not in body

            # Self-lookup forbidden
            self_lookup = await ac.post(
                "/api/v1/guardians/lookup",
                json={"query_type": "account_number", "query_value": "RHB-WARD11"},
            )
            assert self_lookup.status_code == 400

            # 2. Send invite (pending)
            invite_res = await ac.post(
                "/api/v1/guardians/requests",
                json={
                    "guardian_user_id": str(guardian.id),
                    "relationship": "Father",
                    "is_primary": True,
                },
            )
            assert invite_res.status_code == 201
            link_id = invite_res.json()["id"]
            assert invite_res.json()["status"] == "pending"
            assert invite_res.json()["sms_phone_number"] is None

            # Requester CANNOT self-accept
            self_acc = await ac.post(
                f"/api/v1/guardians/requests/{link_id}/respond",
                json={"action": "accept"},
            )
            assert self_acc.status_code == 403

            # Pending guardian CANNOT view live summary yet (403)
            active_user["current"] = guardian
            pending_view = await ac.get(f"/api/v1/guardians/wards/{ward.id}/live-summary")
            assert pending_view.status_code == 403

            # Stranger CANNOT view live summary (403)
            active_user["current"] = stranger
            stranger_view = await ac.get(f"/api/v1/guardians/wards/{ward.id}/live-summary")
            assert stranger_view.status_code == 403

            # 3. Guardian accepts request -> live summary succeeds & audit log written
            active_user["current"] = guardian
            accept_res = await ac.post(
                f"/api/v1/guardians/requests/{link_id}/respond",
                json={"action": "accept"},
            )
            assert accept_res.status_code == 200
            assert accept_res.json()["status"] == "accepted"
            assert accept_res.json()["sms_phone_number"] == ward.phone_number

            # Requester overview now sees accepted guardian's real SMS phone number
            active_user["current"] = ward
            overview_res = await ac.get("/api/v1/guardians/overview")
            assert overview_res.status_code == 200
            assert overview_res.json()["my_guardians"][0]["sms_phone_number"] == guardian.phone_number
            active_user["current"] = guardian

            live_res = await ac.get(f"/api/v1/guardians/wards/{ward.id}/live-summary")
            assert live_res.status_code == 200
            live_body = live_res.json()
            assert live_body["sharing_status"] == "active"
            assert live_body["current_location"]["latitude"] == pytest.approx(31.55)
            assert live_body["records_summary"]["stop_count"] == 1
            # temporary_display event label was scrubbed cleanly
            temp_evt = next(
                e
                for e in live_body["records_summary"]["events"]
                if e["event_type"] == "movement_stopped"
            )
            assert temp_evt["place_label"] is None
            assert temp_evt["label_source"] == "unresolved"
            assert len(db.audit_logs) == 1
            assert db.audit_logs[0].access_reason == "live_share"

            # 4. Revoke link -> guardian immediately loses access (403)
            rev_res = await ac.delete(f"/api/v1/guardians/links/{link_id}")
            assert rev_res.status_code == 204
            post_revoke = await ac.get(f"/api/v1/guardians/wards/{ward.id}/live-summary")
            assert post_revoke.status_code == 403
    finally:
        app.dependency_overrides.clear()


@pytest.mark.asyncio
async def test_live_share_toggle_pause_vs_sos_override_and_command_center_rbac():
    db = InMemoryGuardianDb()
    ward, ward_prof = _build_user(
        phone="+923001113333",
        account_number="RHB-WARD22",
        full_name="Hira Ali",
        live_share_enabled=True,
    )
    guardian, guardian_prof = _build_user(
        phone="+923339997777",
        account_number="RHB-GRD444",
        full_name="Sadia Ali",
    )
    cc_user, cc_prof = _build_user(
        phone="+923110000111",
        account_number="RHB-CMD999",
        full_name="Command Dispatcher",
        role="command_center",
    )
    for u, p in [(ward, ward_prof), (guardian, guardian_prof), (cc_user, cc_prof)]:
        db.users[str(u.id)] = u
        db.profiles[str(u.id)] = p

    link_id = uuid.uuid4()
    db.links[str(link_id)] = GuardianLink(
        id=link_id,
        requester_user_id=ward.id,
        guardian_user_id=guardian.id,
        relationship="Sister",
        status="accepted",
        is_primary=True,
        created_at=datetime.now(timezone.utc),
    )
    trip_id = _seed_active_trip(db, ward, with_sos=False)

    active_user = {"current": ward}

    async def override_db():
        yield db

    app.dependency_overrides[get_db] = override_db
    app.dependency_overrides[get_current_user] = lambda: active_user["current"]

    try:
        async with AsyncClient(
            transport=ASGITransport(app=app), base_url="http://test"
        ) as ac:
            # 1. Ward turns Live Share OFF -> Guardian gets paused_by_user with ZERO coords/events
            toggle_res = await ac.patch(
                "/api/v1/guardians/live-share",
                json={"live_share_enabled": False},
            )
            assert toggle_res.status_code == 200
            assert toggle_res.json()["live_share_enabled"] is False

            active_user["current"] = guardian
            paused_res = await ac.get(f"/api/v1/guardians/wards/{ward.id}/live-summary")
            assert paused_res.status_code == 200
            paused_body = paused_res.json()
            assert paused_body["sharing_status"] == "paused_by_user"
            assert paused_body["current_location"] is None
            assert paused_body["active_trip"] is None
            assert paused_body["records_summary"]["events"] == []
            assert db.audit_logs[-1].access_reason == "paused_check"

            # 2. Normal user (guardian) CANNOT call Command Center endpoints -> 403
            cc_forbidden = await ac.get(
                f"/api/v1/command-center/users/{ward.id}/live-summary"
            )
            assert cc_forbidden.status_code == 403

            # 3. SOS activates while live_share_enabled is still False -> SOS overrides privacy lock
            sos_evt = uuid.uuid4()
            db.events[str(sos_evt)] = TripEvent(
                event_id=sos_evt,
                trip_id=trip_id,
                owner_user_id=ward.id,
                event_type="sos_activated",
                occurred_at_utc=db.trips[str(trip_id)].started_at_utc + timedelta(seconds=120),
                latitude=31.5500,
                longitude=74.3505,
                place_label="Near Garhi Shahu, Lahore",
                label_source="osm_nominatim",
            )
            sos_res = await ac.get(f"/api/v1/guardians/wards/{ward.id}/live-summary")
            assert sos_res.status_code == 200
            sos_body = sos_res.json()
            assert sos_body["sharing_status"] == "sos_override"
            assert sos_body["is_sos_active"] is True
            assert sos_body["current_location"]["place_label"] == "Near Garhi Shahu, Lahore"
            assert db.audit_logs[-1].access_reason == "sos_override"

            # 4. Command Center user accesses /active-sos and /users/{id}/live-summary -> 200 + audit log
            active_user["current"] = cc_user
            active_sos = await ac.get("/api/v1/command-center/active-sos")
            assert active_sos.status_code == 200
            assert len(active_sos.json()) == 1
            assert active_sos.json()[0]["user_id"] == str(ward.id)

            cc_summary = await ac.get(
                f"/api/v1/command-center/users/{ward.id}/live-summary"
            )
            assert cc_summary.status_code == 200
            assert cc_summary.json()["sharing_status"] == "sos_override"
            assert db.audit_logs[-1].viewer_role == "command_center"

            # 5. Non-RAHBAR emergency contacts CRUD + ownership isolation
            active_user["current"] = ward
            c_res = await ac.post(
                "/api/v1/guardians/contacts",
                json={
                    "name": "Uncle Kamran",
                    "phone_number": "+923009876543",
                    "relationship": "Uncle",
                },
            )
            assert c_res.status_code == 201
            cid = c_res.json()["id"]

            list_res = await ac.get("/api/v1/guardians/contacts")
            assert list_res.status_code == 200
            assert len(list_res.json()) == 1

            active_user["current"] = guardian
            other_del = await ac.delete(f"/api/v1/guardians/contacts/{cid}")
            assert other_del.status_code == 403

            active_user["current"] = ward
            own_del = await ac.delete(f"/api/v1/guardians/contacts/{cid}")
            assert own_del.status_code == 204
            assert len(db.contacts) == 0
    finally:
        app.dependency_overrides.clear()


@pytest.mark.asyncio
async def test_auto_provision_account_id_and_normalized_lookup():
    db = InMemoryGuardianDb()
    caller = User(
        id=uuid.uuid4(),
        phone_number="+923001112200",
        rahbar_account_number="",
        phone_verified=True,
        profile_completed=False,
        account_status="active",
    )
    target = User(
        id=uuid.uuid4(),
        phone_number="+923009998877",
        rahbar_account_number="",
        phone_verified=True,
        profile_completed=True,
        account_status="active",
    )
    db.users[str(caller.id)] = caller
    db.users[str(target.id)] = target

    def _make_user(phone: str, account_num: str, name: str, cnic: str):
        from datetime import datetime, timezone
        now = datetime.now(timezone.utc)
        uid = uuid.uuid4()
        u = User(
            id=uid,
            phone_number=phone,
            rahbar_account_number=account_num,
            phone_verified=True,
            profile_completed=True,
            account_status="active",
        )
        prof = UserProfile(
            id=uuid.uuid4(),
            user_id=uid,
            full_name=name,
            cnic=cnic,
            created_at=now,
            updated_at=now,
        )
        return {"user": u, "profile": prof}

    cnic_user = User(
        id=uuid.uuid4(),
        phone_number="+923217776655",
        rahbar_account_number="RHB-CNIC12",
        phone_verified=True,
        profile_completed=True,
        account_status="active",
    )
    cnic_profile = UserProfile(
        id=uuid.uuid4(),
        user_id=cnic_user.id,
        full_name="Ayesha Khan",
        cnic="3520212345671",
    )
    db.users[str(cnic_user.id)] = cnic_user
    db.profiles[str(cnic_user.id)] = cnic_profile

    app.dependency_overrides[get_db] = lambda: db
    app.dependency_overrides[get_current_user] = lambda: caller

    try:
        transport = ASGITransport(app=app)
        async with AsyncClient(transport=transport, base_url="http://test") as ac:
            # 1. Overview auto-provisions RHB-XXXXXX and UserProfile for caller (never 404).
            ov_res = await ac.get("/api/v1/guardians/overview")
            assert ov_res.status_code == 200
            ov_data = ov_res.json()
            assert ov_data["rahbar_account_number"].startswith("RHB-")
            assert len(ov_data["rahbar_account_number"]) == 10
            assert str(caller.id) in db.profiles

            # 2. Phone lookup with 03XX and dashes matches +923XX target without UserProfile,
            #    auto-creating target's UserProfile & RHB-XXXXXX.
            phone_res = await ac.post(
                "/api/v1/guardians/lookup",
                json={"query_type": "phone", "query_value": "0300-9998877"},
            )
            assert phone_res.status_code == 200
            phone_body = phone_res.json()
            assert phone_body["target_user_id"] == str(target.id)
            assert phone_body["rahbar_account_number"].startswith("RHB-")
            assert str(target.id) in db.profiles

            # 3. Account lookup works case-insensitively without 'RHB-' prefix.
            acct_bare = phone_body["rahbar_account_number"][4:].lower()
            acct_res = await ac.post(
                "/api/v1/guardians/lookup",
                json={"query_type": "account_number", "query_value": acct_bare},
            )
            assert acct_res.status_code == 200
            assert acct_res.json()["target_user_id"] == str(target.id)

            # 4. Dashed CNIC matches stored undashed CNIC identically.
            cnic_res = await ac.post(
                "/api/v1/guardians/lookup",
                json={"query_type": "cnic", "query_value": "35202-1234567-1"},
            )
            assert cnic_res.status_code == 200
            assert cnic_res.json()["target_user_id"] == str(cnic_user.id)

            # 5. Alias /invite supports normalized dashed CNIC directly & auto-provisions.
            inv_res = await ac.post(
                "/api/v1/guardians/invite",
                json={
                    "query_type": "cnic",
                    "query_value": "35202-1234567-1",
                    "relationship": "Mother",
                    "is_primary": True,
                },
            )
            assert inv_res.status_code == 201
            assert inv_res.json()["guardian_user_id"] == str(cnic_user.id)

            # 6. Alias /emergency-contacts supports POST, GET, and DELETE cleanly.
            create_ec = await ac.post(
                "/api/v1/guardians/emergency-contacts",
                json={
                    "name": "Uncle Raza",
                    "phone_number": "03001112233",
                    "relationship": "Uncle",
                },
            )
            assert create_ec.status_code == 201
            ec_id = create_ec.json()["id"]

            list_ec = await ac.get("/api/v1/guardians/emergency-contacts")
            assert list_ec.status_code == 200
            assert any(item["id"] == ec_id for item in list_ec.json())

            del_ec = await ac.delete(f"/api/v1/guardians/emergency-contacts/{ec_id}")
            assert del_ec.status_code == 204
    finally:
        app.dependency_overrides.clear()
