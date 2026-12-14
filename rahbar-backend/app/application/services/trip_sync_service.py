import logging
from datetime import datetime, timezone
from uuid import UUID

from sqlalchemy import func, or_, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.application.services.fcm_service import FCMService
from app.domain.entities.device_token import UserDeviceToken
from app.domain.entities.guardian import GuardianLink
from app.domain.entities.profile import UserProfile
from app.domain.entities.trip import TrackPoint, Trip, TripEvent, TripRoute
from app.domain.entities.user import User
from app.schemas.trip import (
    BatchAckResponse,
    RejectedRecordResponse,
    TrackPointBatchRequest,
    TripEventBatchRequest,
    TripPatchRequest,
    TripRouteBatchRequest,
    TripSosEventSummarySchema,
    TripSummaryResponse,
    TripUpsertRequest,
)

logger = logging.getLogger(__name__)


class TripNotFoundError(Exception):
    pass


class TripOwnershipError(Exception):
    pass


def _as_utc(dt: datetime) -> datetime:
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


def _sanitize_event_label(
    *,
    place_label: str | None,
    label_source: str,
    resolved_at_utc: datetime | None,
) -> tuple[str | None, str, datetime | None]:
    """Never persist temporary Mapbox display results to Postgres."""
    if label_source == "temporary_display":
        return None, "unresolved", None
    if label_source == "unresolved" or not place_label or not place_label.strip():
        return None, "unresolved", None
    return place_label.strip(), label_source, resolved_at_utc


class TripSyncService:
    def __init__(self, db: AsyncSession):
        self.db = db

    async def _require_owned_trip(self, user: User, trip_id: UUID) -> Trip:
        stmt = select(Trip).where(Trip.trip_id == trip_id)
        result = await self.db.execute(stmt)
        trip = result.scalar_one_or_none()
        if trip is None:
            raise TripNotFoundError(f"Trip {trip_id} not found")
        if str(trip.owner_user_id) != str(user.id):
            raise TripOwnershipError("Not authorized to access this trip")
        return trip

    async def upsert_trip(
        self,
        user: User,
        payload: TripUpsertRequest,
    ) -> BatchAckResponse:
        trip_id_str = str(payload.trip_id)
        stmt = select(Trip).where(Trip.trip_id == payload.trip_id)
        result = await self.db.execute(stmt)
        existing = result.scalar_one_or_none()

        if existing is not None:
            if str(existing.owner_user_id) != str(user.id):
                raise TripOwnershipError("Trip belongs to another user")

            incoming_updated = _as_utc(payload.updated_at_utc)
            existing_updated = _as_utc(existing.client_updated_at_utc)

            if incoming_updated < existing_updated:
                return BatchAckResponse(
                    trip_id=payload.trip_id,
                    duplicate_ids=[trip_id_str],
                    status=existing.status,
                )

            existing.status = payload.status
            existing.ended_at_utc = payload.ended_at_utc or existing.ended_at_utc
            if payload.origin_lat is not None:
                existing.origin_lat = payload.origin_lat
            if payload.origin_lng is not None:
                existing.origin_lng = payload.origin_lng
            if payload.origin_label and payload.origin_label.strip():
                existing.origin_label = payload.origin_label.strip()
            if payload.destination_lat is not None:
                existing.destination_lat = payload.destination_lat
            if payload.destination_lng is not None:
                existing.destination_lng = payload.destination_lng
            if payload.destination_label and payload.destination_label.strip():
                existing.destination_label = payload.destination_label.strip()
            existing.current_route_version = max(
                existing.current_route_version,
                payload.current_route_version,
            )
            if payload.offline_package_id is not None:
                existing.offline_package_id = payload.offline_package_id
            if payload.sos_triggered_at_utc is not None and (
                getattr(existing, "sos_triggered_at_utc", None) is None
                or payload.sos_triggered_at_utc < existing.sos_triggered_at_utc
            ):
                existing.sos_triggered_at_utc = payload.sos_triggered_at_utc
            if payload.sos_resolved_at_utc is not None:
                existing.sos_resolved_at_utc = payload.sos_resolved_at_utc
            if payload.sos_resolution_note and payload.sos_resolution_note.strip():
                existing.sos_resolution_note = payload.sos_resolution_note.strip()
            if payload.sos_status is not None and payload.sos_status != "none":
                if getattr(existing, "sos_status", "none") != "resolved" or payload.sos_status == "resolved":
                    existing.sos_status = payload.sos_status
            existing.client_updated_at_utc = incoming_updated
            existing.updated_at = datetime.now(timezone.utc)

            await self.db.commit()
            return BatchAckResponse(
                trip_id=payload.trip_id,
                accepted_ids=[trip_id_str],
                status=existing.status,
            )

        trip = Trip(
            trip_id=payload.trip_id,
            owner_user_id=user.id,
            status=payload.status,
            started_at_utc=payload.started_at_utc,
            ended_at_utc=payload.ended_at_utc,
            origin_lat=payload.origin_lat,
            origin_lng=payload.origin_lng,
            origin_label=payload.origin_label.strip() if payload.origin_label else None,
            destination_lat=payload.destination_lat,
            destination_lng=payload.destination_lng,
            destination_label=(
                payload.destination_label.strip()
                if payload.destination_label
                else None
            ),
            current_route_version=payload.current_route_version,
            offline_package_id=payload.offline_package_id,
            sos_status=payload.sos_status or "none",
            sos_triggered_at_utc=payload.sos_triggered_at_utc,
            sos_resolved_at_utc=payload.sos_resolved_at_utc,
            sos_resolution_note=(
                payload.sos_resolution_note.strip()
                if payload.sos_resolution_note
                else None
            ),
            client_created_at_utc=payload.created_at_utc,
            client_updated_at_utc=payload.updated_at_utc,
        )
        self.db.add(trip)
        await self.db.commit()
        return BatchAckResponse(
            trip_id=payload.trip_id,
            accepted_ids=[trip_id_str],
            status=trip.status,
        )

    async def patch_trip(
        self,
        user: User,
        trip_id: UUID,
        payload: TripPatchRequest,
    ) -> BatchAckResponse:
        trip = await self._require_owned_trip(user, trip_id)
        trip_id_str = str(trip_id)

        if payload.updated_at_utc is not None:
            incoming_updated = _as_utc(payload.updated_at_utc)
            if incoming_updated < _as_utc(trip.client_updated_at_utc):
                return BatchAckResponse(
                    trip_id=trip_id,
                    duplicate_ids=[trip_id_str],
                    status=trip.status,
                )
            trip.client_updated_at_utc = incoming_updated

        if payload.status is not None:
            trip.status = payload.status
        if payload.ended_at_utc is not None:
            trip.ended_at_utc = payload.ended_at_utc
        if payload.origin_lat is not None:
            trip.origin_lat = payload.origin_lat
        if payload.origin_lng is not None:
            trip.origin_lng = payload.origin_lng
        if payload.origin_label and payload.origin_label.strip():
            trip.origin_label = payload.origin_label.strip()
        if payload.destination_lat is not None:
            trip.destination_lat = payload.destination_lat
        if payload.destination_lng is not None:
            trip.destination_lng = payload.destination_lng
        if payload.destination_label and payload.destination_label.strip():
            trip.destination_label = payload.destination_label.strip()
        if payload.current_route_version is not None:
            trip.current_route_version = max(
                trip.current_route_version,
                payload.current_route_version,
            )
        if payload.offline_package_id is not None:
            trip.offline_package_id = payload.offline_package_id
        if payload.sos_triggered_at_utc is not None and (
            getattr(trip, "sos_triggered_at_utc", None) is None
            or payload.sos_triggered_at_utc < trip.sos_triggered_at_utc
        ):
            trip.sos_triggered_at_utc = payload.sos_triggered_at_utc
        if payload.sos_resolved_at_utc is not None:
            trip.sos_resolved_at_utc = payload.sos_resolved_at_utc
        if payload.sos_resolution_note and payload.sos_resolution_note.strip():
            trip.sos_resolution_note = payload.sos_resolution_note.strip()
        if payload.sos_status is not None and payload.sos_status != "none":
            if getattr(trip, "sos_status", "none") != "resolved" or payload.sos_status == "resolved":
                trip.sos_status = payload.sos_status

        trip.updated_at = datetime.now(timezone.utc)
        await self.db.commit()
        return BatchAckResponse(
            trip_id=trip_id,
            accepted_ids=[trip_id_str],
            status=trip.status,
        )

    async def ingest_points_batch(
        self,
        user: User,
        trip_id: UUID,
        payload: TrackPointBatchRequest,
    ) -> BatchAckResponse:
        await self._require_owned_trip(user, trip_id)

        point_ids = [item.point_id for item in payload.points]
        seq_nos = [item.sequence_no for item in payload.points]

        stmt = select(TrackPoint).where(
            or_(
                TrackPoint.point_id.in_(point_ids),
                (TrackPoint.trip_id == trip_id) & TrackPoint.sequence_no.in_(seq_nos),
            )
        )
        result = await self.db.execute(stmt)
        existing_rows = result.scalars().all()

        existing_by_id = {str(row.point_id): row for row in existing_rows}
        existing_by_seq = {
            row.sequence_no: row
            for row in existing_rows
            if str(row.trip_id) == str(trip_id)
        }

        accepted_ids: list[str] = []
        duplicate_ids: list[str] = []
        rejected: list[RejectedRecordResponse] = []

        batch_seen_ids: set[str] = set()
        batch_seen_seqs: dict[int, str] = {}

        for item in payload.points:
            pid = str(item.point_id)
            if str(item.trip_id) != str(trip_id):
                rejected.append(
                    RejectedRecordResponse(id=pid, reason="trip_id_mismatch")
                )
                continue

            if pid in batch_seen_ids:
                duplicate_ids.append(pid)
                continue

            existing_id_row = existing_by_id.get(pid)
            if existing_id_row is not None:
                if str(existing_id_row.trip_id) != str(trip_id):
                    rejected.append(
                        RejectedRecordResponse(
                            id=pid, reason="point_belongs_to_other_trip"
                        )
                    )
                else:
                    duplicate_ids.append(pid)
                continue

            seq_conflict_batch = batch_seen_seqs.get(item.sequence_no)
            if seq_conflict_batch is not None and seq_conflict_batch != pid:
                rejected.append(
                    RejectedRecordResponse(id=pid, reason="duplicate_sequence_no")
                )
                continue

            seq_conflict_db = existing_by_seq.get(item.sequence_no)
            if seq_conflict_db is not None and str(seq_conflict_db.point_id) != pid:
                rejected.append(
                    RejectedRecordResponse(id=pid, reason="sequence_conflict")
                )
                continue

            point = TrackPoint(
                point_id=item.point_id,
                trip_id=trip_id,
                owner_user_id=user.id,
                sequence_no=item.sequence_no,
                captured_at_utc=item.captured_at_utc,
                latitude=item.latitude,
                longitude=item.longitude,
                accuracy_m=item.accuracy_m,
                speed_mps=item.speed_mps,
                bearing_deg=item.bearing_deg,
                altitude_m=item.altitude_m,
                provider=item.provider,
                is_mocked=item.is_mocked,
            )
            self.db.add(point)
            batch_seen_ids.add(pid)
            batch_seen_seqs[item.sequence_no] = pid
            accepted_ids.append(pid)

        await self.db.commit()
        return BatchAckResponse(
            trip_id=trip_id,
            accepted_ids=accepted_ids,
            duplicate_ids=duplicate_ids,
            rejected=rejected,
        )

    async def ingest_events_batch(
        self,
        user: User,
        trip_id: UUID,
        payload: TripEventBatchRequest,
    ) -> BatchAckResponse:
        trip = await self._require_owned_trip(user, trip_id)

        event_ids = [item.event_id for item in payload.events]
        stmt = select(TripEvent).where(TripEvent.event_id.in_(event_ids))
        result = await self.db.execute(stmt)
        existing_by_id = {str(row.event_id): row for row in result.scalars().all()}

        accepted_ids: list[str] = []
        duplicate_ids: list[str] = []
        rejected: list[RejectedRecordResponse] = []
        batch_seen_ids: set[str] = set()

        sos_activated_events: list[TripEvent] = []
        sos_resolved_events: list[TripEvent] = []

        for item in payload.events:
            eid = str(item.event_id)
            if str(item.trip_id) != str(trip_id):
                rejected.append(
                    RejectedRecordResponse(id=eid, reason="trip_id_mismatch")
                )
                continue

            if eid in batch_seen_ids:
                duplicate_ids.append(eid)
                continue

            clean_label, clean_source, clean_resolved_at = _sanitize_event_label(
                place_label=item.place_label,
                label_source=item.label_source,
                resolved_at_utc=item.resolved_at_utc,
            )

            existing_row = existing_by_id.get(eid)
            if existing_row is not None:
                if str(existing_row.trip_id) != str(trip_id):
                    rejected.append(
                        RejectedRecordResponse(
                            id=eid, reason="event_belongs_to_other_trip"
                        )
                    )
                    continue

                can_upgrade_label = clean_label is not None and (
                    existing_row.label_source == "unresolved"
                    or (
                        existing_row.label_source == "approved_dataset"
                        and clean_source in ("permanent_mapbox", "osm_nominatim")
                    )
                )
                if can_upgrade_label:
                    existing_row.place_label = clean_label
                    existing_row.label_source = clean_source
                    existing_row.resolved_at_utc = clean_resolved_at
                    accepted_ids.append(eid)
                else:
                    duplicate_ids.append(eid)
                batch_seen_ids.add(eid)
                continue

            event = TripEvent(
                event_id=item.event_id,
                trip_id=trip_id,
                owner_user_id=user.id,
                event_type=item.event_type,
                occurred_at_utc=item.occurred_at_utc,
                latitude=item.latitude,
                longitude=item.longitude,
                place_label=clean_label,
                label_source=clean_source,
                resolved_at_utc=clean_resolved_at,
                old_value=item.old_value,
                new_value=item.new_value,
                route_version_before=item.route_version_before,
                route_version_after=item.route_version_after,
                payload_json=item.payload_json,
            )
            self.db.add(event)
            batch_seen_ids.add(eid)
            accepted_ids.append(eid)

            if item.event_type == "sos_activated":
                if (
                    getattr(trip, "sos_triggered_at_utc", None) is None
                    or item.occurred_at_utc < trip.sos_triggered_at_utc
                ):
                    trip.sos_triggered_at_utc = item.occurred_at_utc
                resolved_at = getattr(trip, "sos_resolved_at_utc", None)
                if resolved_at is None or item.occurred_at_utc > resolved_at:
                    trip.sos_status = "active"
                sos_activated_events.append(event)
            elif item.event_type == "sos_resolved":
                if getattr(trip, "sos_triggered_at_utc", None) is None:
                    trip.sos_triggered_at_utc = item.occurred_at_utc
                trip.sos_status = "resolved"
                trip.sos_resolved_at_utc = item.occurred_at_utc
                if item.new_value and item.new_value.strip():
                    trip.sos_resolution_note = item.new_value.strip()
                sos_resolved_events.append(event)

        await self.db.commit()

        if sos_activated_events or sos_resolved_events:
            await self._dispatch_sos_push_notifications(
                user=user,
                trip_id=trip_id,
                trip_sos_status=getattr(trip, "sos_status", "active"),
                sos_activated_events=sos_activated_events,
                sos_resolved_events=sos_resolved_events,
            )

        return BatchAckResponse(
            trip_id=trip_id,
            accepted_ids=accepted_ids,
            duplicate_ids=duplicate_ids,
            rejected=rejected,
        )

    async def _dispatch_sos_push_notifications(
        self,
        *,
        user: User,
        trip_id: UUID,
        trip_sos_status: str,
        sos_activated_events: list[TripEvent],
        sos_resolved_events: list[TripEvent],
    ) -> None:
        try:
            links_stmt = select(GuardianLink).where(
                GuardianLink.requester_user_id == user.id,
                GuardianLink.status == "accepted",
            )
            links_res = await self.db.execute(links_stmt)
            links = links_res.scalars().all()
            if not links:
                return

            guardian_ids = [link.guardian_user_id for link in links]
            tokens_stmt = select(UserDeviceToken).where(
                UserDeviceToken.user_id.in_(guardian_ids)
            )
            tokens_res = await self.db.execute(tokens_stmt)
            token_rows = tokens_res.scalars().all()
            if not token_rows:
                return

            label_by_guardian: dict = {}
            for link in links:
                lbl = (
                    (getattr(link, "ward_relationship_label", None) or "").strip()
                    or (link.relationship or "").strip()
                    or "Protected Member"
                )
                label_by_guardian[link.guardian_user_id] = lbl

            profile_stmt = select(UserProfile).where(UserProfile.user_id == user.id)
            profile_res = await self.db.execute(profile_stmt)
            profile = profile_res.scalar_one_or_none()
            ward_name = (
                (getattr(profile, "full_name", None) or "").strip()
                or (getattr(user, "rahbar_account_number", None) or "").strip()
                or "RAHBAR User"
            )

            recipients = [
                (
                    row.fcm_token,
                    label_by_guardian.get(row.user_id, "Protected Member"),
                )
                for row in token_rows
                if row.fcm_token
            ]

            if sos_activated_events and trip_sos_status != "resolved":
                latest_sos = max(
                    sos_activated_events,
                    key=lambda ev: _as_utc(ev.occurred_at_utc),
                )
                await FCMService.send_sos_alert_to_tokens(
                    recipients=recipients,
                    ward_id=str(user.id),
                    ward_name=ward_name,
                    trip_id=str(trip_id),
                    lat=latest_sos.latitude,
                    lng=latest_sos.longitude,
                    triggered_at=_as_utc(latest_sos.occurred_at_utc).isoformat(),
                )

            if sos_resolved_events:
                latest_resolved = max(
                    sos_resolved_events,
                    key=lambda ev: _as_utc(ev.occurred_at_utc),
                )
                await FCMService.send_sos_resolved_to_tokens(
                    recipients=recipients,
                    ward_id=str(user.id),
                    ward_name=ward_name,
                    trip_id=str(trip_id),
                    resolved_at=_as_utc(latest_resolved.occurred_at_utc).isoformat(),
                )
        except Exception as exc:
            logger.warning("Failed to dispatch SOS FCM notifications: %s", exc)

    async def ingest_routes_batch(
        self,
        user: User,
        trip_id: UUID,
        payload: TripRouteBatchRequest,
    ) -> BatchAckResponse:
        await self._require_owned_trip(user, trip_id)

        route_ids = [item.route_id for item in payload.routes]
        versions = [item.version_no for item in payload.routes]
        stmt = select(TripRoute).where(
            or_(
                TripRoute.route_id.in_(route_ids),
                (TripRoute.trip_id == trip_id) & TripRoute.version_no.in_(versions),
            )
        )
        result = await self.db.execute(stmt)
        existing_rows = result.scalars().all()
        existing_by_id = {str(r.route_id): r for r in existing_rows}
        existing_by_ver = {
            r.version_no: r
            for r in existing_rows
            if str(r.trip_id) == str(trip_id)
        }

        accepted_ids: list[str] = []
        duplicate_ids: list[str] = []
        rejected: list[RejectedRecordResponse] = []
        batch_seen_ids: set[str] = set()
        batch_seen_vers: dict[int, str] = {}

        for item in payload.routes:
            rid = str(item.route_id)
            if str(item.trip_id) != str(trip_id):
                rejected.append(
                    RejectedRecordResponse(id=rid, reason="trip_id_mismatch")
                )
                continue

            if rid in batch_seen_ids:
                duplicate_ids.append(rid)
                continue

            existing_id_row = existing_by_id.get(rid)
            if existing_id_row is not None:
                if str(existing_id_row.trip_id) != str(trip_id):
                    rejected.append(
                        RejectedRecordResponse(
                            id=rid, reason="route_belongs_to_other_trip"
                        )
                    )
                else:
                    duplicate_ids.append(rid)
                continue

            ver_conflict_batch = batch_seen_vers.get(item.version_no)
            if ver_conflict_batch is not None and ver_conflict_batch != rid:
                rejected.append(
                    RejectedRecordResponse(id=rid, reason="duplicate_version_no")
                )
                continue

            ver_conflict_db = existing_by_ver.get(item.version_no)
            if ver_conflict_db is not None and str(ver_conflict_db.route_id) != rid:
                rejected.append(
                    RejectedRecordResponse(id=rid, reason="version_conflict")
                )
                continue

            route = TripRoute(
                route_id=item.route_id,
                trip_id=trip_id,
                owner_user_id=user.id,
                version_no=item.version_no,
                origin_lat=item.origin_lat,
                origin_lng=item.origin_lng,
                destination_lat=item.destination_lat,
                destination_lng=item.destination_lng,
                geometry_json=item.geometry_json,
                distance_m=item.distance_m,
                duration_s=item.duration_s,
                router_origin=item.router_origin,
                client_created_at_utc=item.created_at_utc,
            )
            self.db.add(route)
            batch_seen_ids.add(rid)
            batch_seen_vers[item.version_no] = rid
            accepted_ids.append(rid)

        await self.db.commit()
        return BatchAckResponse(
            trip_id=trip_id,
            accepted_ids=accepted_ids,
            duplicate_ids=duplicate_ids,
            rejected=rejected,
        )

    def _build_trip_summary_response(
        self,
        trip: Trip,
        sos_events: list[TripEvent],
    ) -> TripSummaryResponse:
        ordered_sos = sorted(
            sos_events,
            key=lambda e: (e.occurred_at_utc, str(e.event_id)),
        )
        activated_events = [e for e in ordered_sos if e.event_type == "sos_activated"]
        resolved_events = [e for e in ordered_sos if e.event_type == "sos_resolved"]

        triggered_at = getattr(trip, "sos_triggered_at_utc", None) or (
            activated_events[0].occurred_at_utc if activated_events else None
        )
        resolved_at = getattr(trip, "sos_resolved_at_utc", None) or (
            resolved_events[-1].occurred_at_utc if resolved_events else None
        )
        latest_act_at = (
            activated_events[-1].occurred_at_utc if activated_events else triggered_at
        )

        db_sos_status = getattr(trip, "sos_status", None) or "none"
        if resolved_at is not None and (
            latest_act_at is None or not latest_act_at > resolved_at
        ):
            effective_status = "resolved"
        elif db_sos_status == "resolved":
            effective_status = "resolved"
        elif db_sos_status == "active" or activated_events:
            effective_status = "active"
        else:
            effective_status = "none"

        if triggered_at is None and effective_status == "resolved":
            triggered_at = resolved_at

        has_sos = effective_status != "none" or bool(ordered_sos)
        resolution_note = getattr(trip, "sos_resolution_note", None)
        if not resolution_note and resolved_events:
            resolution_note = resolved_events[-1].new_value

        sos_items = [
            TripSosEventSummarySchema(
                event_id=evt.event_id,
                event_type=evt.event_type,
                occurred_at_utc=evt.occurred_at_utc,
                place_label=(
                    evt.place_label
                    if evt.label_source != "temporary_display"
                    else None
                ),
                note=evt.new_value,
            )
            for evt in ordered_sos
        ]

        return TripSummaryResponse(
            trip_id=trip.trip_id,
            owner_user_id=trip.owner_user_id,
            status=trip.status,
            started_at_utc=trip.started_at_utc,
            ended_at_utc=trip.ended_at_utc,
            origin_label=trip.origin_label,
            destination_label=trip.destination_label,
            current_route_version=trip.current_route_version,
            offline_package_id=trip.offline_package_id,
            has_sos=has_sos,
            sos_status=effective_status,  # type: ignore[arg-type]
            sos_triggered_at_utc=triggered_at,
            sos_resolved_at_utc=resolved_at,
            sos_resolution_note=resolution_note,
            sos_events=sos_items,
            client_updated_at_utc=trip.client_updated_at_utc,
        )

    async def list_trips(
        self,
        user: User,
        limit: int = 25,
    ) -> list[TripSummaryResponse]:
        stmt = (
            select(Trip)
            .where(Trip.owner_user_id == user.id)
            .order_by(Trip.started_at_utc.desc())
            .limit(limit)
        )
        result = await self.db.execute(stmt)
        trips = list(result.scalars().all())
        if not trips:
            return []

        trip_ids = [t.trip_id for t in trips]
        sos_res = await self.db.execute(
            select(TripEvent).where(
                TripEvent.trip_id.in_(trip_ids),
                TripEvent.event_type.in_(["sos_activated", "sos_resolved"]),
            )
        )
        sos_by_trip: dict[str, list[TripEvent]] = {}
        for evt in sos_res.scalars().all():
            sos_by_trip.setdefault(str(evt.trip_id), []).append(evt)

        return [
            self._build_trip_summary_response(
                trip,
                sos_by_trip.get(str(trip.trip_id), []),
            )
            for trip in trips
        ]

    async def get_trip_detail(self, user: User, trip_id: UUID) -> dict:
        trip = await self._require_owned_trip(user, trip_id)

        point_count = (
            await self.db.execute(
                select(func.count()).select_from(TrackPoint).where(TrackPoint.trip_id == trip_id)
            )
        ).scalar_one()
        event_count = (
            await self.db.execute(
                select(func.count()).select_from(TripEvent).where(TripEvent.trip_id == trip_id)
            )
        ).scalar_one()
        route_count = (
            await self.db.execute(
                select(func.count()).select_from(TripRoute).where(TripRoute.trip_id == trip_id)
            )
        ).scalar_one()
        sos_res = await self.db.execute(
            select(TripEvent).where(
                TripEvent.trip_id == trip_id,
                TripEvent.event_type.in_(["sos_activated", "sos_resolved"]),
            )
        )
        sos_events = list(sos_res.scalars().all())

        return {
            "trip": self._build_trip_summary_response(trip, sos_events),
            "point_count": point_count,
            "event_count": event_count,
            "route_count": route_count,
        }
