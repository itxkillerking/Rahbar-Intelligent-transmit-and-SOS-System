from datetime import datetime
from typing import Literal, Optional
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator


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

    guardian_user_id: Optional[UUID] = None
    target_user_id: Optional[UUID] = None
    query_type: Optional[GuardianLookupQueryType] = None
    query_value: Optional[str] = Field(default=None, max_length=64)
    account_number: Optional[str] = Field(default=None, max_length=64)
    rahbar_account_number: Optional[str] = Field(default=None, max_length=64)
    phone: Optional[str] = Field(default=None, max_length=64)
    phone_number: Optional[str] = Field(default=None, max_length=64)
    cnic: Optional[str] = Field(default=None, max_length=64)
    relationship: str = Field(min_length=1, max_length=64)
    is_primary: bool = False

    @field_validator("relationship")
    @classmethod
    def clean_relationship(cls, v: str) -> str:
        cleaned = v.strip()
        if not cleaned:
            raise ValueError("relationship must not be empty")
        return cleaned

    @model_validator(mode="after")
    def resolve_target_selector(self) -> "GuardianInviteCreate":
        if self.guardian_user_id is None and self.target_user_id is not None:
            self.guardian_user_id = self.target_user_id

        if self.guardian_user_id is None:
            if self.query_type and self.query_value and self.query_value.strip():
                self.query_value = self.query_value.strip()
                return self
            for q_type, raw_val in (
                ("account_number", self.rahbar_account_number or self.account_number),
                ("phone", self.phone_number or self.phone),
                ("cnic", self.cnic),
            ):
                if raw_val and raw_val.strip():
                    self.query_type = q_type  # type: ignore[assignment]
                    self.query_value = raw_val.strip()
                    return self
            raise ValueError(
                "Provide guardian_user_id or a guardian account_number/phone/cnic"
            )
        return self


class GuardianRespondRequest(BaseModel):
    model_config = ConfigDict(extra="forbid")

    action: GuardianRespondAction
    ward_relationship_label: Optional[str] = Field(default=None, max_length=64)

    @field_validator("ward_relationship_label")
    @classmethod
    def clean_ward_label(cls, v: Optional[str]) -> Optional[str]:
        if v is None:
            return None
        cleaned = v.strip()
        return cleaned or None


class GuardianLinkLabelUpdate(BaseModel):
    model_config = ConfigDict(extra="forbid")

    ward_relationship_label: str = Field(min_length=1, max_length=64)

    @field_validator("ward_relationship_label")
    @classmethod
    def clean_required_label(cls, v: str) -> str:
        cleaned = v.strip()
        if not cleaned:
            raise ValueError("ward_relationship_label must not be empty")
        return cleaned


class CounterpartProfileSummary(BaseModel):
    model_config = ConfigDict(from_attributes=True)

    full_name: Optional[str] = None
    rahbar_account_number: str = ""
    phone_number: Optional[str] = None
    city: Optional[str] = None
    province: Optional[str] = None
    blood_group: Optional[str] = None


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
    ward_relationship_label: Optional[str] = None
    counterpart_profile: Optional[CounterpartProfileSummary] = None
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
    ward_relationship_label: Optional[str] = None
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
