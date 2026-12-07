"""Add trip tracking tables (trips, track_points, trip_routes, trip_events)

Revision ID: a1b2c3d4e5f6
Revises: 73c8d886126d
Create Date: 2026-12-08 00:30:00.000000

"""
from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa


# revision identifiers, used by Alembic.
revision: str = "a1b2c3d4e5f6"
down_revision: Union[str, Sequence[str], None] = "73c8d886126d"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.create_table(
        "trips",
        sa.Column("trip_id", sa.UUID(), nullable=False),
        sa.Column("owner_user_id", sa.UUID(), nullable=False),
        sa.Column("status", sa.String(length=32), nullable=False),
        sa.Column("started_at_utc", sa.DateTime(timezone=True), nullable=False),
        sa.Column("ended_at_utc", sa.DateTime(timezone=True), nullable=True),
        sa.Column("origin_lat", sa.Float(), nullable=True),
        sa.Column("origin_lng", sa.Float(), nullable=True),
        sa.Column("origin_label", sa.String(length=255), nullable=True),
        sa.Column("destination_lat", sa.Float(), nullable=True),
        sa.Column("destination_lng", sa.Float(), nullable=True),
        sa.Column("destination_label", sa.String(length=255), nullable=True),
        sa.Column("current_route_version", sa.Integer(), nullable=False, server_default="0"),
        sa.Column("offline_package_id", sa.String(length=120), nullable=True),
        sa.Column("client_created_at_utc", sa.DateTime(timezone=True), nullable=False),
        sa.Column("client_updated_at_utc", sa.DateTime(timezone=True), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.CheckConstraint(
            "status IN ('planned', 'active', 'paused', 'completed', 'stopped', 'cancelled', 'needs_attention')",
            name="ck_trips_status",
        ),
        sa.ForeignKeyConstraint(["owner_user_id"], ["users.id"], ondelete="CASCADE"),
        sa.PrimaryKeyConstraint("trip_id"),
    )
    op.create_index("ix_trips_owner_user_id", "trips", ["owner_user_id"], unique=False)
    op.create_index(
        "ix_trips_owner_started",
        "trips",
        ["owner_user_id", "started_at_utc"],
        unique=False,
    )

    op.create_table(
        "track_points",
        sa.Column("point_id", sa.UUID(), nullable=False),
        sa.Column("trip_id", sa.UUID(), nullable=False),
        sa.Column("owner_user_id", sa.UUID(), nullable=False),
        sa.Column("sequence_no", sa.Integer(), nullable=False),
        sa.Column("captured_at_utc", sa.DateTime(timezone=True), nullable=False),
        sa.Column("latitude", sa.Float(), nullable=False),
        sa.Column("longitude", sa.Float(), nullable=False),
        sa.Column("accuracy_m", sa.Float(), nullable=True),
        sa.Column("speed_mps", sa.Float(), nullable=True),
        sa.Column("bearing_deg", sa.Float(), nullable=True),
        sa.Column("altitude_m", sa.Float(), nullable=True),
        sa.Column("provider", sa.String(length=64), nullable=False),
        sa.Column("is_mocked", sa.Boolean(), nullable=False, server_default=sa.text("false")),
        sa.Column("received_at_utc", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(["owner_user_id"], ["users.id"], ondelete="CASCADE"),
        sa.ForeignKeyConstraint(["trip_id"], ["trips.trip_id"], ondelete="CASCADE"),
        sa.PrimaryKeyConstraint("point_id"),
        sa.UniqueConstraint("trip_id", "sequence_no", name="uq_track_points_trip_seq"),
    )
    op.create_index(
        "ix_track_points_trip_seq",
        "track_points",
        ["trip_id", "sequence_no"],
        unique=False,
    )

    op.create_table(
        "trip_routes",
        sa.Column("route_id", sa.UUID(), nullable=False),
        sa.Column("trip_id", sa.UUID(), nullable=False),
        sa.Column("owner_user_id", sa.UUID(), nullable=False),
        sa.Column("version_no", sa.Integer(), nullable=False),
        sa.Column("origin_lat", sa.Float(), nullable=False),
        sa.Column("origin_lng", sa.Float(), nullable=False),
        sa.Column("destination_lat", sa.Float(), nullable=False),
        sa.Column("destination_lng", sa.Float(), nullable=False),
        sa.Column("geometry_json", sa.Text(), nullable=False),
        sa.Column("distance_m", sa.Float(), nullable=False),
        sa.Column("duration_s", sa.Float(), nullable=False),
        sa.Column("router_origin", sa.String(length=64), nullable=False),
        sa.Column("client_created_at_utc", sa.DateTime(timezone=True), nullable=False),
        sa.Column("received_at_utc", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(["owner_user_id"], ["users.id"], ondelete="CASCADE"),
        sa.ForeignKeyConstraint(["trip_id"], ["trips.trip_id"], ondelete="CASCADE"),
        sa.PrimaryKeyConstraint("route_id"),
        sa.UniqueConstraint("trip_id", "version_no", name="uq_trip_routes_trip_ver"),
    )
    op.create_index(
        "ix_trip_routes_trip_ver",
        "trip_routes",
        ["trip_id", "version_no"],
        unique=False,
    )

    op.create_table(
        "trip_events",
        sa.Column("event_id", sa.UUID(), nullable=False),
        sa.Column("trip_id", sa.UUID(), nullable=False),
        sa.Column("owner_user_id", sa.UUID(), nullable=False),
        sa.Column("event_type", sa.String(length=48), nullable=False),
        sa.Column("occurred_at_utc", sa.DateTime(timezone=True), nullable=False),
        sa.Column("latitude", sa.Float(), nullable=True),
        sa.Column("longitude", sa.Float(), nullable=True),
        sa.Column("place_label", sa.String(length=255), nullable=True),
        sa.Column("label_source", sa.String(length=48), nullable=False, server_default="unresolved"),
        sa.Column("resolved_at_utc", sa.DateTime(timezone=True), nullable=True),
        sa.Column("old_value", sa.String(length=255), nullable=True),
        sa.Column("new_value", sa.String(length=255), nullable=True),
        sa.Column("route_version_before", sa.Integer(), nullable=True),
        sa.Column("route_version_after", sa.Integer(), nullable=True),
        sa.Column("payload_json", sa.JSON(), nullable=True),
        sa.Column("received_at_utc", sa.DateTime(timezone=True), nullable=False),
        sa.CheckConstraint(
            "event_type IN ('trip_started', 'destination_changed', 'route_deviation', "
            "'route_recalculated', 'trip_paused', 'trip_resumed', 'trip_stopped', "
            "'trip_completed', 'network_lost', 'network_restored', 'sos_activated')",
            name="ck_trip_events_type",
        ),
        sa.ForeignKeyConstraint(["owner_user_id"], ["users.id"], ondelete="CASCADE"),
        sa.ForeignKeyConstraint(["trip_id"], ["trips.trip_id"], ondelete="CASCADE"),
        sa.PrimaryKeyConstraint("event_id"),
    )
    op.create_index(
        "ix_trip_events_trip_time",
        "trip_events",
        ["trip_id", "occurred_at_utc"],
        unique=False,
    )


def downgrade() -> None:
    op.drop_index("ix_trip_events_trip_time", table_name="trip_events")
    op.drop_table("trip_events")
    op.drop_index("ix_trip_routes_trip_ver", table_name="trip_routes")
    op.drop_table("trip_routes")
    op.drop_index("ix_track_points_trip_seq", table_name="track_points")
    op.drop_table("track_points")
    op.drop_index("ix_trips_owner_started", table_name="trips")
    op.drop_index("ix_trips_owner_user_id", table_name="trips")
    op.drop_table("trips")
