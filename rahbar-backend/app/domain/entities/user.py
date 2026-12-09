import secrets
import uuid
from datetime import datetime, timezone

from sqlalchemy import Boolean, CheckConstraint, Column, DateTime, String, text
from sqlalchemy.dialects.postgresql import UUID

from app.core.database import Base

_ACCOUNT_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"


def generate_rahbar_account_number() -> str:
    code = "".join(secrets.choice(_ACCOUNT_ALPHABET) for _ in range(6))
    return f"RHB-{code}"


class User(Base):
    __tablename__ = "users"

    id = Column(
        UUID(as_uuid=True),
        primary_key=True,
        default=uuid.uuid4,
    )

    phone_number = Column(
        String,
        unique=True,
        index=True,
        nullable=False,
    )

    rahbar_account_number = Column(
        String(20),
        unique=True,
        index=True,
        nullable=False,
        default=generate_rahbar_account_number,
    )

    role = Column(
        String(32),
        nullable=False,
        default="user",
        server_default="user",
    )

    live_share_enabled = Column(
        Boolean,
        nullable=False,
        default=True,
        server_default=text("true"),
    )

    phone_verified = Column(
        Boolean,
        nullable=False,
        default=False,
    )

    profile_completed = Column(
        Boolean,
        nullable=False,
        default=False,
    )

    preferred_language = Column(
        String,
        nullable=False,
        default="en",
    )

    account_status = Column(
        String,
        nullable=False,
        default="active",
    )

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
            "role IN ('user', 'command_center', 'admin')",
            name="ck_users_role",
        ),
    )
