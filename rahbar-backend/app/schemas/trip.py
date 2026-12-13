from datetime import datetime, timezone
from typing import Any, Literal, Optional
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field, field_validator

TripStatusType = Literal[
    "planned",
    "active",
    "paused",
    "completed",
    "stopped",
    "cancelled",
    "needs_attention",
]

TripEventTypeLiteral = Literal[
    "trip_started",
    "destination_changed",
    "route_deviation",
    "route_recalculated",
    "trip_paused",
    "trip_resumed",
    "trip_stopped",
    "trip_completed",
    "network_lost",
    "network_restored",
    "gps_lost",
    "gps_restored",
    "movement_stopped",
    "movement_resumed",
    "sos_activated",
    "sos_resolved",
]

TripSosStatusLiteral = Literal["none", "active", "resolved"]

LabelSourceLiteral = Literal[
    "unresolved",
    "temporary_display",
    "permanent_mapbox",
    "osm_nominatim",
    "approved_dataset",
    "offline_search",
    "manual_user",
]


def _ensure_utc(dt: datetime | None) -> datetime | None:
    if dt is None:
        return None
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


class TripUpsertRequest(BaseModel):
    model_config = ConfigDict(extra="ignore")

    trip_id: UUID
    status: TripStatusType
    started_at_utc: datetime
    ended_at_utc: Optional[datetime] = None

    origin_lat: Optional[float] = Field(default=None, ge=-90.0, le=90.0)
    origin_lng: Optional[float] = Field(default=None, ge=-180.0, le=180.0)
    origin_label: Optional[str] = Field(default=None, max_length=255)

    destination_lat: Optional[float] = Field(default=None, ge=-90.0, le=90.0)
    destination_lng: Optional[float] = Field(default=None, ge=-180.0, le=180.0)
    destination_label: Optional[str] = Field(default=None, max_length=255)

    current_route_version: int = Field(default=0, ge=0)
    offline_package_id: Optional[str] = Field(default=None, max_length=120)

    sos_status: Optional[TripSosStatusLiteral] = None
    sos_triggered_at_utc: Optional[datetime] = None
    sos_resolved_at_utc: Optional[datetime] = None
    sos_resolution_note: Optional[str] = Field(default=None, max_length=255)

    created_at_utc: datetime
    updated_at_utc: datetime

    @field_validator(
        "started_at_utc",
        "ended_at_utc",
        "sos_triggered_at_utc",
        "sos_resolved_at_utc",
        "created_at_utc",
        "updated_at_utc",
    )
    @classmethod
    def normalize_dt(cls, v: datetime | None) -> datetime | None:
        return _ensure_utc(v)


class TripPatchRequest(BaseModel):
    model_config = ConfigDict(extra="ignore")

    status: Optional[TripStatusType] = None
    ended_at_utc: Optional[datetime] = None
    origin_lat: Optional[float] = Field(default=None, ge=-90.0, le=90.0)
    origin_lng: Optional[float] = Field(default=None, ge=-180.0, le=180.0)
    origin_label: Optional[str] = Field(default=None, max_length=255)
    destination_lat: Optional[float] = Field(default=None, ge=-90.0, le=90.0)
    destination_lng: Optional[float] = Field(default=None, ge=-180.0, le=180.0)
    destination_label: Optional[str] = Field(default=None, max_length=255)
    current_route_version: Optional[int] = Field(default=None, ge=0)
    offline_package_id: Optional[str] = Field(default=None, max_length=120)
    sos_status: Optional[TripSosStatusLiteral] = None
    sos_triggered_at_utc: Optional[datetime] = None
    sos_resolved_at_utc: Optional[datetime] = None
    sos_resolution_note: Optional[str] = Field(default=None, max_length=255)
    updated_at_utc: Optional[datetime] = None

    @field_validator("ended_at_utc", "sos_triggered_at_utc", "sos_resolved_at_utc", "updated_at_utc")
    @classmethod
    def normalize_dt(cls, v: datetime | None) -> datetime | None:
        return _ensure_utc(v)


class TrackPointBatchItem(BaseModel):
    model_config = ConfigDict(extra="ignore")

    point_id: UUID
    trip_id: UUID
    sequence_no: int = Field(ge=1)
    captured_at_utc: datetime
    latitude: float = Field(ge=-90.0, le=90.0)
    longitude: float = Field(ge=-180.0, le=180.0)
    accuracy_m: Optional[float] = Field(default=None, ge=0.0)
    speed_mps: Optional[float] = Field(default=None, ge=0.0)
    bearing_deg: Optional[float] = Field(default=None, ge=0.0, le=360.0)
    altitude_m: Optional[float] = None
    provider: str = Field(default="unknown", max_length=64)
    is_mocked: bool = False

    @field_validator("captured_at_utc")
    @classmethod
    def normalize_dt(cls, v: datetime) -> datetime:
        return _ensure_utc(v)  # type: ignore[return-value]


class TrackPointBatchRequest(BaseModel):
    points: list[TrackPointBatchItem] = Field(min_length=1, max_length=500)


class TripEventBatchItem(BaseModel):
    model_config = ConfigDict(extra="ignore")

    event_id: UUID
    trip_id: UUID
    event_type: TripEventTypeLiteral
    occurred_at_utc: datetime
    latitude: Optional[float] = Field(default=None, ge=-90.0, le=90.0)
    longitude: Optional[float] = Field(default=None, ge=-180.0, le=180.0)
    place_label: Optional[str] = Field(default=None, max_length=255)
    label_source: LabelSourceLiteral = "unresolved"
    resolved_at_utc: Optional[datetime] = None
    old_value: Optional[str] = Field(default=None, max_length=255)
    new_value: Optional[str] = Field(default=None, max_length=255)
    route_version_before: Optional[int] = Field(default=None, ge=0)
    route_version_after: Optional[int] = Field(default=None, ge=0)
    payload_json: Optional[dict[str, Any]] = None

    @field_validator("occurred_at_utc", "resolved_at_utc")
    @classmethod
    def normalize_dt(cls, v: datetime | None) -> datetime | None:
        return _ensure_utc(v)


class TripEventBatchRequest(BaseModel):
    events: list[TripEventBatchItem] = Field(min_length=1, max_length=200)


class TripRouteBatchItem(BaseModel):
    model_config = ConfigDict(extra="ignore")

    route_id: UUID
    trip_id: UUID
    version_no: int = Field(ge=1)
    origin_lat: float = Field(ge=-90.0, le=90.0)
    origin_lng: float = Field(ge=-180.0, le=180.0)
    destination_lat: float = Field(ge=-90.0, le=90.0)
    destination_lng: float = Field(ge=-180.0, le=180.0)
    geometry_json: str = Field(min_length=2)
    distance_m: float = Field(ge=0.0)
    duration_s: float = Field(ge=0.0)
    router_origin: str = Field(min_length=1, max_length=64)
    created_at_utc: datetime

    @field_validator("created_at_utc")
    @classmethod
    def normalize_dt(cls, v: datetime) -> datetime:
        return _ensure_utc(v)  # type: ignore[return-value]


class TripRouteBatchRequest(BaseModel):
    routes: list[TripRouteBatchItem] = Field(min_length=1, max_length=50)


class RejectedRecordResponse(BaseModel):
    id: str
    reason: str


class BatchAckResponse(BaseModel):
    trip_id: UUID
    accepted_ids: list[str] = Field(default_factory=list)
    duplicate_ids: list[str] = Field(default_factory=list)
    rejected: list[RejectedRecordResponse] = Field(default_factory=list)
    status: Optional[str] = None


class TripSosEventSummarySchema(BaseModel):
    event_id: UUID
    event_type: str
    occurred_at_utc: datetime
    place_label: Optional[str] = None
    note: Optional[str] = None


class TripSummaryResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    trip_id: UUID
    owner_user_id: UUID
    status: str
    started_at_utc: datetime
    ended_at_utc: Optional[datetime] = None
    origin_label: Optional[str] = None
    destination_label: Optional[str] = None
    current_route_version: int
    offline_package_id: Optional[str] = None
    has_sos: bool = False
    sos_status: TripSosStatusLiteral = "none"
    sos_triggered_at_utc: Optional[datetime] = None
    sos_resolved_at_utc: Optional[datetime] = None
    sos_resolution_note: Optional[str] = None
    sos_events: list[TripSosEventSummarySchema] = Field(default_factory=list)
    client_updated_at_utc: datetime


class TripDetailResponse(BaseModel):
    trip: TripSummaryResponse
    point_count: int
    event_count: int
    route_count: int
