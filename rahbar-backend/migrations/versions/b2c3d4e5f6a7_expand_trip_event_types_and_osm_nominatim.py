"""Expand trip_events CHECK constraints for GPS loss, dwell movement, and OSM Nominatim

Revision ID: b2c3d4e5f6a7
Revises: a1b2c3d4e5f6
Create Date: 2026-12-09 23:40:00.000000

"""
from typing import Sequence, Union

from alembic import op


# revision identifiers, used by Alembic.
revision: str = "b2c3d4e5f6a7"
down_revision: Union[str, Sequence[str], None] = "a1b2c3d4e5f6"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.drop_constraint("ck_trip_events_type", "trip_events", type_="check")
    op.create_check_constraint(
        "ck_trip_events_type",
        "trip_events",
        "event_type IN ('trip_started', 'destination_changed', 'route_deviation', "
        "'route_recalculated', 'trip_paused', 'trip_resumed', 'trip_stopped', "
        "'trip_completed', 'network_lost', 'network_restored', 'gps_lost', "
        "'gps_restored', 'movement_stopped', 'movement_resumed', 'sos_activated')",
    )
    op.create_check_constraint(
        "ck_trip_events_label_source",
        "trip_events",
        "label_source IN ('unresolved', 'permanent_mapbox', 'osm_nominatim', "
        "'approved_dataset', 'offline_search', 'manual_user')",
    )


def downgrade() -> None:
    op.drop_constraint("ck_trip_events_label_source", "trip_events", type_="check")
    op.drop_constraint("ck_trip_events_type", "trip_events", type_="check")
    op.create_check_constraint(
        "ck_trip_events_type",
        "trip_events",
        "event_type IN ('trip_started', 'destination_changed', 'route_deviation', "
        "'route_recalculated', 'trip_paused', 'trip_resumed', 'trip_stopped', "
        "'trip_completed', 'network_lost', 'network_restored', 'sos_activated')",
    )
