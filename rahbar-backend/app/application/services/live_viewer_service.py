import math
from datetime import datetime, timezone
from uuid import UUID

from fastapi import HTTPException, status
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.application.services.guardian_service import resolve_user_display_name
from app.domain.entities.guardian import GuardianLink, LocationViewAuditLog
from app.domain.entities.profile import UserProfile
from app.domain.entities.trip import TrackPoint, Trip, TripEvent, TripRoute
from app.domain.entities.user import User
from app.schemas.guardian import (
    ActiveSosTripItem,
    ActiveTripSnapshotSchema,
    LiveLocationPointSchema,
    LiveLocationSummaryResponse,
    TripRecordEventSchema,
    TripRecordsSummarySchema,
)


def _haversine_meters(lat1: float, lng1: float, lat2: float, lng2: float) -> float:
    earth_r = 6371000.0
    phi1 = math.radians(lat1)
    phi2 = math.radians(lat2)
    d_phi = math.radians(lat2 - lat1)
    d_lambda = math.radians(lng2 - lng1)
    a = (
        math.sin(d_phi / 2.0) ** 2
        + math.cos(phi1) * math.cos(phi2) * math.sin(d_lambda / 2.0) ** 2
    )
    c = 2.0 * math.atan2(math.sqrt(a), math.sqrt(max(0.0, 1.0 - a)))
    return earth_r * c


def _format_last_event_summary(events: list[TripEvent]) -> str | None:
    if not events:
        return None
    latest = events[-1]
    area = (
        latest.place_label
        if latest.place_label and latest.label_source != "temporary_display"
        else None
    )
    label_map = {
        "trip_started": "Trip started",
        "destination_changed": "Destination updated",
        "route_deviation": "Route deviation",
        "route_recalculated": "Route recalculated",
        "trip_paused": "Trip paused",
        "trip_resumed": "Trip resumed",
        "trip_stopped": "Trip stopped",
        "trip_completed": "Trip completed",
        "network_lost": "Network offline",
        "network_restored": "Network restored",
        "gps_lost": "GPS signal lost",
        "gps_restored": "GPS signal restored",
        "movement_stopped": "Stopped moving",
        "movement_resumed": "Started moving",
        "sos_activated": "SOS Activated",
        "sos_resolved": "SOS Resolved",
    }
    prefix = label_map.get(latest.event_type, latest.event_type)
    if area:
        return f"{prefix} • {area}"
    return prefix


class LiveViewerService:
    def __init__(self, db: AsyncSession):
        self.db = db

    async def get_ward_live_summary(
        self,
        viewer: User,
        ward_id: UUID,
    ) -> LiveLocationSummaryResponse:
        # Strict anti-stranger check: ONLY accepted guardian connection is permitted.
        link_res = await self.db.execute(
            select(GuardianLink).where(
                GuardianLink.requester_user_id == ward_id,
                GuardianLink.guardian_user_id == viewer.id,
                GuardianLink.status == "accepted",
            )
        )
        accepted_link = link_res.scalar_one_or_none()
        if accepted_link is None:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="Accepted guardian link is required to view this user's live location",
            )

        return await self._build_summary_and_log(
            viewer=viewer,
            viewer_role="guardian",
            target_user_id=ward_id,
            ward_relationship_label=getattr(
                accepted_link, "ward_relationship_label", None
            ),
        )

    async def get_command_center_live_summary(
        self,
        viewer: User,
        target_user_id: UUID,
    ) -> LiveLocationSummaryResponse:
        return await self._build_summary_and_log(
            viewer=viewer,
            viewer_role="command_center",
            target_user_id=target_user_id,
        )

    async def list_active_sos_trips(self) -> list[ActiveSosTripItem]:
        sos_events_res = await self.db.execute(
            select(TripEvent).where(TripEvent.event_type == "sos_activated")
        )
        sos_events = list(sos_events_res.scalars().all())
        if not sos_events:
            return []

        trip_ids = list(dict.fromkeys(e.trip_id for e in sos_events))
        trips_res = await self.db.execute(
            select(Trip).where(
                Trip.trip_id.in_(trip_ids),
                Trip.status.in_(["active", "paused", "needs_attention"]),
            )
        )
        open_trips = {str(t.trip_id): t for t in trips_res.scalars().all()}
        if not open_trips:
            return []

        user_ids = list(dict.fromkeys(t.owner_user_id for t in open_trips.values()))
        users_res = await self.db.execute(select(User).where(User.id.in_(user_ids)))
        users_by_id = {str(u.id): u for u in users_res.scalars().all()}
        profiles_res = await self.db.execute(
            select(UserProfile).where(UserProfile.user_id.in_(user_ids))
        )
        profiles_by_uid = {str(p.user_id): p for p in profiles_res.scalars().all()}

        latest_sos_by_trip: dict[str, TripEvent] = {}
        for evt in sos_events:
            tid = str(evt.trip_id)
            if tid not in open_trips:
                continue
            prev = latest_sos_by_trip.get(tid)
            if prev is None or evt.occurred_at_utc > prev.occurred_at_utc:
                latest_sos_by_trip[tid] = evt

        items: list[ActiveSosTripItem] = []
        for tid, trip in open_trips.items():
            sos_evt = latest_sos_by_trip.get(tid)
            if sos_evt is None:
                continue
            uid = str(trip.owner_user_id)
            target_user = users_by_id.get(uid)
            if target_user is None:
                continue
            profile = profiles_by_uid.get(uid)
            safe_place = (
                sos_evt.place_label
                if sos_evt.label_source != "temporary_display"
                else None
            )
            items.append(
                ActiveSosTripItem(
                    user_id=target_user.id,
                    display_name=resolve_user_display_name(target_user, profile),
                    rahbar_account_number=getattr(
                        target_user, "rahbar_account_number", ""
                    ),
                    trip_id=trip.trip_id,
                    trip_status=trip.status,
                    started_at_utc=trip.started_at_utc,
                    sos_occurred_at_utc=sos_evt.occurred_at_utc,
                    place_label=safe_place,
                )
            )
        items.sort(key=lambda x: x.sos_occurred_at_utc, reverse=True)
        return items

    async def _build_summary_and_log(
        self,
        *,
        viewer: User,
        viewer_role: str,
        target_user_id: UUID,
        ward_relationship_label: str | None = None,
    ) -> LiveLocationSummaryResponse:
        target_res = await self.db.execute(
            select(User).where(User.id == target_user_id)
        )
        target_user = target_res.scalar_one_or_none()
        if target_user is None:
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="Target user not found",
            )

        profile_res = await self.db.execute(
            select(UserProfile).where(UserProfile.user_id == target_user.id)
        )
        profile = profile_res.scalar_one_or_none()
        display_name = resolve_user_display_name(target_user, profile)
        account_num = getattr(target_user, "rahbar_account_number", "")
        live_share_enabled = bool(getattr(target_user, "live_share_enabled", True))
        now_utc = datetime.now(timezone.utc)

        trips_res = await self.db.execute(
            select(Trip).where(Trip.owner_user_id == target_user.id)
        )
        all_trips = sorted(
            trips_res.scalars().all(),
            key=lambda t: t.started_at_utc,
            reverse=True,
        )
        active_trip = next(
            (
                t
                for t in all_trips
                if t.status in ("active", "paused", "needs_attention")
            ),
            None,
        )

        trip_events: list[TripEvent] = []
        is_sos_active = False
        if active_trip is not None:
            events_res = await self.db.execute(
                select(TripEvent).where(TripEvent.trip_id == active_trip.trip_id)
            )
            trip_events = sorted(
                events_res.scalars().all(),
                key=lambda e: (e.occurred_at_utc, str(e.event_id)),
            )
            activated_events = [
                e for e in trip_events if e.event_type == "sos_activated"
            ]
            resolved_events = [
                e for e in trip_events if e.event_type == "sos_resolved"
            ]
            latest_act_at = (
                activated_events[-1].occurred_at_utc
                if activated_events
                else getattr(active_trip, "sos_triggered_at_utc", None)
            )
            latest_res_at = (
                resolved_events[-1].occurred_at_utc
                if resolved_events
                else getattr(active_trip, "sos_resolved_at_utc", None)
            )
            if latest_act_at is not None and latest_act_at.tzinfo is None:
                latest_act_at = latest_act_at.replace(tzinfo=timezone.utc)
            if latest_res_at is not None and latest_res_at.tzinfo is None:
                latest_res_at = latest_res_at.replace(tzinfo=timezone.utc)
            db_sos_status = getattr(active_trip, "sos_status", None) or "none"
            if db_sos_status == "resolved":
                is_sos_active = bool(
                    latest_act_at is not None
                    and latest_res_at is not None
                    and latest_act_at > latest_res_at
                )
            elif latest_res_at is not None and (
                latest_act_at is None or latest_res_at >= latest_act_at
            ):
                is_sos_active = False
            else:
                is_sos_active = bool(activated_events) or db_sos_status == "active"

        # Guardian privacy gate: if user turned Live Share OFF and no SOS is active,
        # record audit log (`paused_check`) and redact ALL coordinates & events.
        if (
            viewer_role == "guardian"
            and not live_share_enabled
            and not is_sos_active
        ):
            self.db.add(
                LocationViewAuditLog(
                    viewer_user_id=viewer.id,
                    viewer_role=viewer_role,
                    target_user_id=target_user.id,
                    trip_id=active_trip.trip_id if active_trip is not None else None,
                    access_reason="paused_check",
                    viewed_at_utc=now_utc,
                )
            )
            await self.db.commit()
            return LiveLocationSummaryResponse(
                target_user_id=target_user.id,
                target_display_name=display_name,
                rahbar_account_number=account_num,
                ward_relationship_label=ward_relationship_label,
                sharing_status="paused_by_user",
                is_sos_active=False,
                live_share_enabled=False,
                server_time_utc=now_utc,
                current_location=None,
                active_trip=None,
                records_summary=TripRecordsSummarySchema(),
            )

        if is_sos_active:
            access_reason = "sos_override"
            sharing_status = "sos_override"
        elif active_trip is None:
            access_reason = (
                "command_center_monitor"
                if viewer_role == "command_center"
                else "live_share"
            )
            sharing_status = "no_active_trip"
        else:
            access_reason = (
                "command_center_monitor"
                if viewer_role == "command_center"
                else "live_share"
            )
            sharing_status = "active"

        current_location: LiveLocationPointSchema | None = None
        active_trip_snapshot: ActiveTripSnapshotSchema | None = None
        records_summary = TripRecordsSummarySchema()

        if active_trip is not None:
            points_res = await self.db.execute(
                select(TrackPoint).where(TrackPoint.trip_id == active_trip.trip_id)
            )
            points = sorted(
                points_res.scalars().all(),
                key=lambda p: (p.sequence_no, p.captured_at_utc),
            )
            accurate_points = [
                p for p in points if p.accuracy_m is None or p.accuracy_m <= 35.0
            ]
            latest_point = accurate_points[-1] if accurate_points else (points[-1] if points else None)

            routes_res = await self.db.execute(
                select(TripRoute).where(TripRoute.trip_id == active_trip.trip_id)
            )
            routes = sorted(routes_res.scalars().all(), key=lambda r: r.version_no)
            latest_route = routes[-1] if routes else None

            # Latest safe place label from trip events (highest occurred_at_utc) or origin fallback
            safe_labeled_events = [
                evt
                for evt in trip_events
                if evt.place_label
                and evt.place_label.strip()
                and evt.label_source != "temporary_display"
            ]
            latest_labeled_evt = (
                max(safe_labeled_events, key=lambda e: e.occurred_at_utc)
                if safe_labeled_events
                else None
            )
            latest_place_label = (
                latest_labeled_evt.place_label.strip()
                if latest_labeled_evt is not None
                else (active_trip.origin_label or None)
            )

            if latest_point is not None:
                current_location = LiveLocationPointSchema(
                    latitude=latest_point.latitude,
                    longitude=latest_point.longitude,
                    accuracy_meters=latest_point.accuracy_m,
                    speed_mps=latest_point.speed_mps,
                    heading_deg=latest_point.bearing_deg,
                    recorded_at_utc=latest_point.captured_at_utc,
                    place_label=latest_place_label,
                )
            elif active_trip.origin_lat is not None and active_trip.origin_lng is not None:
                current_location = LiveLocationPointSchema(
                    latitude=active_trip.origin_lat,
                    longitude=active_trip.origin_lng,
                    recorded_at_utc=active_trip.started_at_utc,
                    place_label=latest_place_label,
                )

            remaining_dist = latest_route.distance_m if latest_route else None
            eta_seconds = latest_route.duration_s if latest_route else None
            if (
                latest_point is not None
                and active_trip.destination_lat is not None
                and active_trip.destination_lng is not None
            ):
                straight_m = _haversine_meters(
                    latest_point.latitude,
                    latest_point.longitude,
                    active_trip.destination_lat,
                    active_trip.destination_lng,
                )
                if remaining_dist is None or straight_m < remaining_dist:
                    if latest_route and latest_route.distance_m > 0:
                        ratio = min(1.0, straight_m / latest_route.distance_m)
                        eta_seconds = round(latest_route.duration_s * ratio, 1)
                    remaining_dist = round(straight_m, 1)

            active_trip_snapshot = ActiveTripSnapshotSchema(
                trip_id=active_trip.trip_id,
                status=active_trip.status,
                started_at_utc=active_trip.started_at_utc,
                destination_label=active_trip.destination_label,
                destination_lat=active_trip.destination_lat,
                destination_lng=active_trip.destination_lng,
                route_version=latest_route.version_no
                if latest_route
                else active_trip.current_route_version,
                route_polyline=latest_route.geometry_json if latest_route else None,
                eta_seconds=eta_seconds,
                remaining_distance_meters=remaining_dist,
                total_distance_meters=latest_route.distance_m if latest_route else None,
            )

            sanitized_events: list[TripRecordEventSchema] = []
            stop_count = 0
            deviation_count = 0
            gps_loss_count = 0
            for evt in trip_events:
                if evt.event_type == "movement_stopped":
                    stop_count += 1
                elif evt.event_type == "route_deviation":
                    deviation_count += 1
                elif evt.event_type == "gps_lost":
                    gps_loss_count += 1

                is_temp = evt.label_source == "temporary_display"
                sanitized_events.append(
                    TripRecordEventSchema(
                        event_id=evt.event_id,
                        event_type=evt.event_type,
                        occurred_at_utc=evt.occurred_at_utc,
                        place_label=None if is_temp else evt.place_label,
                        label_source="unresolved" if is_temp else evt.label_source,
                        old_value=evt.old_value,
                        new_value=evt.new_value,
                    )
                )

            records_summary = TripRecordsSummarySchema(
                stop_count=stop_count,
                deviation_count=deviation_count,
                gps_loss_count=gps_loss_count,
                last_event_summary=_format_last_event_summary(trip_events),
                events=sanitized_events,
            )

        self.db.add(
            LocationViewAuditLog(
                viewer_user_id=viewer.id,
                viewer_role=viewer_role,
                target_user_id=target_user.id,
                trip_id=active_trip.trip_id if active_trip is not None else None,
                access_reason=access_reason,
                viewed_at_utc=now_utc,
            )
        )
        await self.db.commit()

        return LiveLocationSummaryResponse(
            target_user_id=target_user.id,
            target_display_name=display_name,
            rahbar_account_number=account_num,
            ward_relationship_label=ward_relationship_label,
            sharing_status=sharing_status,  # type: ignore[arg-type]
            is_sos_active=is_sos_active,
            live_share_enabled=live_share_enabled,
            server_time_utc=now_utc,
            current_location=current_location,
            active_trip=active_trip_snapshot,
            records_summary=records_summary,
        )
