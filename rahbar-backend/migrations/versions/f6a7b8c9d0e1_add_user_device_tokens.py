"""Add user_device_tokens table for guardian FCM alerts

Revision ID: f6a7b8c9d0e1
Revises: e5f6a7b8c9d0
Create Date: 2026-12-14 02:15:00.000000

"""
from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa
from sqlalchemy.dialects import postgresql


# revision identifiers, used by Alembic.
revision: str = "f6a7b8c9d0e1"
down_revision: Union[str, Sequence[str], None] = "e5f6a7b8c9d0"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.create_table(
        "user_device_tokens",
        sa.Column("id", postgresql.UUID(as_uuid=True), primary_key=True, nullable=False),
        sa.Column(
            "user_id",
            postgresql.UUID(as_uuid=True),
            sa.ForeignKey("users.id", ondelete="CASCADE"),
            nullable=False,
        ),
        sa.Column("fcm_token", sa.String(length=512), nullable=False),
        sa.Column(
            "platform",
            sa.String(length=32),
            nullable=False,
            server_default="android",
        ),
        sa.Column("device_label", sa.String(length=120), nullable=True),
        sa.Column(
            "created_at",
            sa.DateTime(timezone=True),
            nullable=False,
            server_default=sa.func.now(),
        ),
        sa.Column(
            "updated_at",
            sa.DateTime(timezone=True),
            nullable=False,
            server_default=sa.func.now(),
        ),
        sa.UniqueConstraint("fcm_token", name="uq_user_device_tokens_fcm_token"),
    )
    op.create_index(
        "ix_user_device_tokens_user_id",
        "user_device_tokens",
        ["user_id"],
        unique=False,
    )
    op.create_index(
        "ix_user_device_tokens_fcm_token",
        "user_device_tokens",
        ["fcm_token"],
        unique=True,
    )


def downgrade() -> None:
    op.drop_index("ix_user_device_tokens_fcm_token", table_name="user_device_tokens")
    op.drop_index("ix_user_device_tokens_user_id", table_name="user_device_tokens")
    op.drop_table("user_device_tokens")
