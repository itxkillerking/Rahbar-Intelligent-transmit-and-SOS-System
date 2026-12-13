import uuid
from datetime import datetime, timezone

from sqlalchemy import (
    Boolean,
    CheckConstraint,
    Column,
    DateTime,
    ForeignKey,
    Index,
    String,
    text,
)
from sqlalchemy.dialects.postgresql import UUID

from app.core.database import Base


class GuardianLink(Base):
    __tablename__ = "guardian_links"

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    requester_user_id = Column(
        UUID(as_uuid=True),
        ForeignKey("users.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    guardian_user_id = Column(
        UUID(as_uuid=True),
        ForeignKey("users.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    relationship = Column(String(64), nullable=False)
    ward_relationship_label = Column(String(64), nullable=True)
    status = Column(
        String(20),
        nullable=False,
        default="pending",
        server_default="pending",
    )
    is_primary = Column(
        Boolean,
        nullable=False,
        default=False,
        server_default=text("false"),
    )
    created_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
    )
    responded_at = Column(DateTime(timezone=True), nullable=True)
    updated_at = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
        onupdate=lambda: datetime.now(timezone.utc),
    )

    __table_args__ = (
        CheckConstraint(
            "status IN ('pending', 'accepted', 'rejected', 'revoked')",
            name="ck_guardian_links_status",
        ),
        CheckConstraint(
            "requester_user_id <> guardian_user_id",
            name="ck_guardian_links_no_self",
        ),
        Index(
            "uq_guardian_links_active_or_pending",
            "requester_user_id",
            "guardian_user_id",
            unique=True,
            postgresql_where=text("status IN ('pending', 'accepted')"),
        ),
    )


class EmergencyContact(Base):
    __tablename__ = "emergency_contacts"

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    owner_user_id = Column(
        UUID(as_uuid=True),
        ForeignKey("users.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    name = Column(String(120), nullable=False)
    phone_number = Column(String(32), nullable=False)
    relationship = Column(String(64), nullable=False)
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


class LocationViewAuditLog(Base):
    __tablename__ = "location_view_audit_logs"

    id = Column(UUID(as_uuid=True), primary_key=True, default=uuid.uuid4)
    viewer_user_id = Column(
        UUID(as_uuid=True),
        ForeignKey("users.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    viewer_role = Column(String(32), nullable=False)
    target_user_id = Column(
        UUID(as_uuid=True),
        ForeignKey("users.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    trip_id = Column(UUID(as_uuid=True), nullable=True)
    access_reason = Column(String(64), nullable=False)
    viewed_at_utc = Column(
        DateTime(timezone=True),
        nullable=False,
        default=lambda: datetime.now(timezone.utc),
    )

    __table_args__ = (
        CheckConstraint(
            "viewer_role IN ('guardian', 'command_center')",
            name="ck_location_view_audit_viewer_role",
        ),
        Index(
            "ix_location_view_audit_target_time",
            "target_user_id",
            "viewed_at_utc",
        ),
    )
