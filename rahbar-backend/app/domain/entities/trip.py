from datetime import datetime, timezone

from sqlalchemy import (
    Boolean,
    CheckConstraint,
    Column,
    DateTime,
    Float,
    ForeignKey,
    Index,
    Integer,
    JSON,
    String,
    Text,
    UniqueConstraint,
)
from sqlalchemy.dialects.postgresql import UUID

from app.core.database import Base


class Trip(Base):
    __tablename__ = "trips"

    trip_id = Column(UUID(as_uuid=True), primary_key=True)
    owner_user_id = Column(
        UUID(as_uuid=True),
        ForeignKey("users.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    status = Column(String(32), nullable=False, default="active")
    started_at_utc = Column(DateTime(timezone=True), nullable=False)
    ended_at_utc = Column(DateTime(timezone=True), nullable=True)

    origin_lat = Column(Float, nullable=True)
    origin_lng = Column(Float, nullable=True)
    origin_label = Column(String(255), nullable=True)

    destination_lat = Column(Float, nullable=True)
    destination_lng = Column(Float, nullable=True)
    destination_label = Column(String(255), nullable=True)

    current_route_version = Column(Integer, nullable=False, default=0)
    offline_package_id = Column(String(120), nullable=True)

    sos_status = Column(
        String(20),
        nullable=False,
        default="none",
        server_default="none",
    )
    sos_triggered_at_utc = Column(DateTime(timezone=True), nullable=True)
    sos_resolved_at_utc = Column(DateTime(timezone=True), nullable=True)
    sos_resolution_note = Column(String(255), nullable=True)

    client_created_at_utc = Column(DateTime(timezone=True), nullable=False)
    client_updated_at_utc = Column(DateTime(timezone=True), nullable=False)
    created_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
    )
    updated_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
        onupdate=lambda: datetime.now(timezone.utc),
    )

    __table_args__ = (
        CheckConstraint(
            "status IN ('planned', 'active', 'paused', 'completed', 'stopped', 'cancelled', 'needs_attention')",
            name="ck_trips_status",
        ),
        CheckConstraint(
            "sos_status IN ('none', 'active', 'resolved')",
            name="ck_trips_sos_status",
        ),
        Index("ix_trips_owner_started", "owner_user_id", "started_at_utc"),
    )


class TrackPoint(Base):
    __tablename__ = "track_points"

    point_id = Column(UUID(as_uuid=True), primary_key=True)
    trip_id = Column(
        UUID(as_uuid=True),
        ForeignKey("trips.trip_id", ondelete="CASCADE"),
        nullable=False,
    )
    owner_user_id = Column(
        UUID(as_uuid=True),
        ForeignKey("users.id", ondelete="CASCADE"),
        nullable=False,
    )
    sequence_no = Column(Integer, nullable=False)
    captured_at_utc = Column(DateTime(timezone=True), nullable=False)
    latitude = Column(Float, nullable=False)
    longitude = Column(Float, nullable=False)
    accuracy_m = Column(Float, nullable=True)
    speed_mps = Column(Float, nullable=True)
    bearing_deg = Column(Float, nullable=True)
    altitude_m = Column(Float, nullable=True)
    provider = Column(String(64), nullable=False, default="unknown")
    is_mocked = Column(Boolean, nullable=False, default=False)
    received_at_utc = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
    )

    __table_args__ = (
        UniqueConstraint("trip_id", "sequence_no", name="uq_track_points_trip_seq"),
        Index("ix_track_points_trip_seq", "trip_id", "sequence_no"),
    )


class TripRoute(Base):
    __tablename__ = "trip_routes"

    route_id = Column(UUID(as_uuid=True), primary_key=True)
    trip_id = Column(
        UUID(as_uuid=True),
        ForeignKey("trips.trip_id", ondelete="CASCADE"),
        nullable=False,
    )
    owner_user_id = Column(
        UUID(as_uuid=True),
        ForeignKey("users.id", ondelete="CASCADE"),
        nullable=False,
    )
    version_no = Column(Integer, nullable=False)
    origin_lat = Column(Float, nullable=False)
    origin_lng = Column(Float, nullable=False)
    destination_lat = Column(Float, nullable=False)
    destination_lng = Column(Float, nullable=False)
    geometry_json = Column(Text, nullable=False)
    distance_m = Column(Float, nullable=False)
    duration_s = Column(Float, nullable=False)
    router_origin = Column(String(64), nullable=False)
    client_created_at_utc = Column(DateTime(timezone=True), nullable=False)
    received_at_utc = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
    )

    __table_args__ = (
        UniqueConstraint("trip_id", "version_no", name="uq_trip_routes_trip_ver"),
        Index("ix_trip_routes_trip_ver", "trip_id", "version_no"),
    )


class TripEvent(Base):
    __tablename__ = "trip_events"

    event_id = Column(UUID(as_uuid=True), primary_key=True)
    trip_id = Column(
        UUID(as_uuid=True),
        ForeignKey("trips.trip_id", ondelete="CASCADE"),
        nullable=False,
    )
    owner_user_id = Column(
        UUID(as_uuid=True),
        ForeignKey("users.id", ondelete="CASCADE"),
        nullable=False,
    )
    event_type = Column(String(48), nullable=False)
    occurred_at_utc = Column(DateTime(timezone=True), nullable=False)
    latitude = Column(Float, nullable=True)
    longitude = Column(Float, nullable=True)
    place_label = Column(String(255), nullable=True)
    label_source = Column(String(48), nullable=False, default="unresolved")
    resolved_at_utc = Column(DateTime(timezone=True), nullable=True)
    old_value = Column(String(255), nullable=True)
    new_value = Column(String(255), nullable=True)
    route_version_before = Column(Integer, nullable=True)
    route_version_after = Column(Integer, nullable=True)
    payload_json = Column(JSON, nullable=True)
    received_at_utc = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
    )

    __table_args__ = (
        CheckConstraint(
            "event_type IN ('trip_started', 'destination_changed', 'route_deviation', "
            "'route_recalculated', 'trip_paused', 'trip_resumed', 'trip_stopped', "
            "'trip_completed', 'network_lost', 'network_restored', 'gps_lost', "
            "'gps_restored', 'movement_stopped', 'movement_resumed', 'sos_activated', "
            "'sos_resolved')",
            name="ck_trip_events_type",
        ),
        CheckConstraint(
            "label_source IN ('unresolved', 'permanent_mapbox', 'osm_nominatim', "
            "'approved_dataset', 'offline_search', 'manual_user')",
            name="ck_trip_events_label_source",
        ),
        Index("ix_trip_events_trip_time", "trip_id", "occurred_at_utc"),
    )
