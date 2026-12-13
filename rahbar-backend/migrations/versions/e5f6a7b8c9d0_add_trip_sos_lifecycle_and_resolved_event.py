"""Add SOS lifecycle columns to trips and sos_resolved event type

Revision ID: e5f6a7b8c9d0
Revises: d4e5f6a7b8c9
Create Date: 2026-12-14 01:50:00.000000

"""
from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa


# revision identifiers, used by Alembic.
revision: str = "e5f6a7b8c9d0"
down_revision: Union[str, Sequence[str], None] = "d4e5f6a7b8c9"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None

_OLD_EVENT_TYPES = (
    "'trip_started', 'destination_changed', 'route_deviation', "
    "'route_recalculated', 'trip_paused', 'trip_resumed', 'trip_stopped', "
    "'trip_completed', 'network_lost', 'network_restored', 'gps_lost', "
    "'gps_restored', 'movement_stopped', 'movement_resumed', 'sos_activated'"
)
_NEW_EVENT_TYPES = _OLD_EVENT_TYPES + ", 'sos_resolved'"


def upgrade() -> None:
    op.add_column(
        "trips",
        sa.Column(
            "sos_status",
            sa.String(length=20),
            nullable=False,
            server_default="none",
        ),
    )
    op.add_column(
        "trips",
        sa.Column("sos_triggered_at_utc", sa.DateTime(timezone=True), nullable=True),
    )
    op.add_column(
        "trips",
        sa.Column("sos_resolved_at_utc", sa.DateTime(timezone=True), nullable=True),
    )
    op.add_column(
        "trips",
        sa.Column("sos_resolution_note", sa.String(length=255), nullable=True),
    )
    op.create_check_constraint(
        "ck_trips_sos_status",
        "trips",
        "sos_status IN ('none', 'active', 'resolved')",
    )

    op.execute(
        """
        UPDATE trips t
        SET sos_status = 'active',
            sos_triggered_at_utc = sub.first_sos
        FROM (
            SELECT trip_id, MIN(occurred_at_utc) AS first_sos
            FROM trip_events
            WHERE event_type = 'sos_activated'
            GROUP BY trip_id
        ) sub
        WHERE t.trip_id = sub.trip_id
        """
    )

    op.drop_constraint("ck_trip_events_type", "trip_events", type_="check")
    op.create_check_constraint(
        "ck_trip_events_type",
        "trip_events",
        f"event_type IN ({_NEW_EVENT_TYPES})",
    )


def downgrade() -> None:
    op.drop_constraint("ck_trip_events_type", "trip_events", type_="check")
    op.create_check_constraint(
        "ck_trip_events_type",
        "trip_events",
        f"event_type IN ({_OLD_EVENT_TYPES})",
    )
    op.drop_constraint("ck_trips_sos_status", "trips", type_="check")
    op.drop_column("trips", "sos_resolution_note")
    op.drop_column("trips", "sos_resolved_at_utc")
    op.drop_column("trips", "sos_triggered_at_utc")
    op.drop_column("trips", "sos_status")
