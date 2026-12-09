from datetime import datetime
from typing import Literal, Optional
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field, field_validator


GuardianLookupQueryType = Literal["account_number", "phone", "cnic"]
GuardianLinkStatusLiteral = Literal["pending", "accepted", "rejected", "revoked"]
GuardianRespondAction = Literal["accept", "reject"]
SharingStatusLiteral = Literal["active", "sos_override", "paused_by_user", "no_active_trip"]


class GuardianLookupRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    query_type: GuardianLookupQueryType
    query_value: str = Field(min_length=3, max_length=64)

    @field_validator("query_value")
    @classmethod
    def strip_value(cls, v: str) -> str:
        cleaned = v.strip()
        if not cleaned:
            raise ValueError("query_value must not be empty")
        return cleaned


class GuardianLookupPreview(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    target_user_id: UUID
    display_name: str
    rahbar_account_number: str
    masked_phone: str
    has_verified_profile: bool


class GuardianInviteCreate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    guardian_user_id: UUID
    relationship: str = Field(min_length=1, max_length=64)
    is_primary: bool = False

    @field_validator("relationship")
    @classmethod
    def clean_relationship(cls, v: str) -> str:
        cleaned = v.strip()
        if not cleaned:
            raise ValueError("relationship must not be empty")
        return cleaned


class GuardianRespondRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    action: GuardianRespondAction


class GuardianLinkResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: UUID
    requester_user_id: UUID
    guardian_user_id: UUID
    counterpart_user_id: UUID
    counterpart_display_name: str
    counterpart_rahbar_account_number: str
    counterpart_masked_phone: str
    sms_phone_number: Optional[str] = None
    relationship: str
    status: GuardianLinkStatusLiteral
    is_primary: bool
    created_at: datetime
    responded_at: Optional[datetime] = None


class EmergencyContactCreate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    name: str = Field(min_length=1, max_length=120)
    phone_number: str = Field(min_length=7, max_length=32)
    relationship: str = Field(min_length=1, max_length=64)

    @field_validator("name", "phone_number", "relationship")
    @classmethod
    def strip_fields(cls, v: str) -> str:
        cleaned = v.strip()
        if not cleaned:
            raise ValueError("Field must not be empty")
        return cleaned


class EmergencyContactResponse(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    id: UUID
    owner_user_id: UUID
    name: str
    phone_number: str
    relationship: str
    created_at: datetime
    updated_at: datetime


class LiveShareSettingUpdate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    live_share_enabled: bool


class LiveShareSettingResponse(BaseModel):
    live_share_enabled: bool


class GuardianNetworkOverview(BaseModel):
    rahbar_account_number: str
    live_share_enabled: bool
    my_guardians: list[GuardianLinkResponse] = Field(default_factory=list)
    incoming_requests: list[GuardianLinkResponse] = Field(default_factory=list)
    watched_wards: list[GuardianLinkResponse] = Field(default_factory=list)
    emergency_contacts: list[EmergencyContactResponse] = Field(default_factory=list)


class LiveLocationPointSchema(BaseModel):
    latitude: float
    longitude: float
    accuracy_meters: Optional[float] = None
    speed_mps: Optional[float] = None
    heading_deg: Optional[float] = None
    recorded_at_utc: datetime
    place_label: Optional[str] = None


class ActiveTripSnapshotSchema(BaseModel):
    trip_id: UUID
    status: str
    started_at_utc: datetime
    destination_label: Optional[str] = None
    destination_lat: Optional[float] = None
    destination_lng: Optional[float] = None
    route_version: int = 0
    route_polyline: Optional[str] = None
    eta_seconds: Optional[float] = None
    remaining_distance_meters: Optional[float] = None
    total_distance_meters: Optional[float] = None


class TripRecordEventSchema(BaseModel):
    event_id: UUID
    event_type: str
    occurred_at_utc: datetime
    place_label: Optional[str] = None
    label_source: str
    old_value: Optional[str] = None
    new_value: Optional[str] = None


class TripRecordsSummarySchema(BaseModel):
    stop_count: int = 0
    deviation_count: int = 0
    gps_loss_count: int = 0
    last_event_summary: Optional[str] = None
    events: list[TripRecordEventSchema] = Field(default_factory=list)


class LiveLocationSummaryResponse(BaseModel):
    target_user_id: UUID
    target_display_name: str
    rahbar_account_number: str
    sharing_status: SharingStatusLiteral
    is_sos_active: bool
    live_share_enabled: bool
    server_time_utc: datetime
    current_location: Optional[LiveLocationPointSchema] = None
    active_trip: Optional[ActiveTripSnapshotSchema] = None
    records_summary: TripRecordsSummarySchema = Field(
        default_factory=TripRecordsSummarySchema
    )


class ActiveSosTripItem(BaseModel):
    user_id: UUID
    display_name: str
    rahbar_account_number: str
    trip_id: UUID
    trip_status: str
    started_at_utc: datetime
    sos_occurred_at_utc: datetime
    place_label: Optional[str] = None
