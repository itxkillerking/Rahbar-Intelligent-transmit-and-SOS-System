"""Add guardian_links, emergency_contacts, location_view_audit_logs, and user RBAC/share fields

Revision ID: c3d4e5f6a7b8
Revises: b2c3d4e5f6a7
Create Date: 2026-12-10 02:00:00.000000

"""
import secrets
from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa


# revision identifiers, used by Alembic.
revision: str = "c3d4e5f6a7b8"
down_revision: Union[str, Sequence[str], None] = "b2c3d4e5f6a7"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None

_ACCOUNT_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"


def _next_account_code(used: set[str]) -> str:
    while True:
        code = "RHB-" + "".join(secrets.choice(_ACCOUNT_ALPHABET) for _ in range(6))
        if code not in used:
            used.add(code)
            return code


def upgrade() -> None:
    op.add_column(
        "users",
        sa.Column("rahbar_account_number", sa.String(length=20), nullable=True),
    )
    op.add_column(
        "users",
        sa.Column("role", sa.String(length=32), nullable=False, server_default="user"),
    )
    op.add_column(
        "users",
        sa.Column(
            "live_share_enabled",
            sa.Boolean(),
            nullable=False,
            server_default=sa.text("true"),
        ),
    )
    op.create_check_constraint(
        "ck_users_role",
        "users",
        "role IN ('user', 'command_center', 'admin')",
    )

    # Backfill existing users safely with unique RHB-XXXXXX account numbers before NOT NULL/UNIQUE.
    bind = op.get_bind()
    existing_rows = bind.execute(
        sa.text("SELECT id, rahbar_account_number FROM users")
    ).fetchall()
    used_codes: set[str] = {
        row[1] for row in existing_rows if row[1] is not None and str(row[1]).strip() != ""
    }
    for row in existing_rows:
        if row[1] is None or str(row[1]).strip() == "":
            bind.execute(
                sa.text(
                    "UPDATE users SET rahbar_account_number = :code WHERE id = :uid"
                ),
                {"code": _next_account_code(used_codes), "uid": row[0]},
            )

    op.alter_column(
        "users",
        "rahbar_account_number",
        existing_type=sa.String(length=20),
        nullable=False,
    )
    op.create_index(
        "ix_users_rahbar_account_number",
        "users",
        ["rahbar_account_number"],
        unique=True,
    )

    op.create_table(
        "guardian_links",
        sa.Column("id", sa.UUID(), nullable=False),
        sa.Column("requester_user_id", sa.UUID(), nullable=False),
        sa.Column("guardian_user_id", sa.UUID(), nullable=False),
        sa.Column("relationship", sa.String(length=64), nullable=False),
        sa.Column("status", sa.String(length=20), nullable=False, server_default="pending"),
        sa.Column(
            "is_primary",
            sa.Boolean(),
            nullable=False,
            server_default=sa.text("false"),
        ),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("responded_at", sa.DateTime(timezone=True), nullable=True),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.CheckConstraint(
            "status IN ('pending', 'accepted', 'rejected', 'revoked')",
            name="ck_guardian_links_status",
        ),
        sa.CheckConstraint(
            "requester_user_id <> guardian_user_id",
            name="ck_guardian_links_no_self",
        ),
        sa.ForeignKeyConstraint(["guardian_user_id"], ["users.id"], ondelete="CASCADE"),
        sa.ForeignKeyConstraint(["requester_user_id"], ["users.id"], ondelete="CASCADE"),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index(
        "ix_guardian_links_requester_user_id",
        "guardian_links",
        ["requester_user_id"],
        unique=False,
    )
    op.create_index(
        "ix_guardian_links_guardian_user_id",
        "guardian_links",
        ["guardian_user_id"],
        unique=False,
    )
    op.create_index(
        "uq_guardian_links_active_or_pending",
        "guardian_links",
        ["requester_user_id", "guardian_user_id"],
        unique=True,
        postgresql_where=sa.text("status IN ('pending', 'accepted')"),
    )

    op.create_table(
        "emergency_contacts",
        sa.Column("id", sa.UUID(), nullable=False),
        sa.Column("owner_user_id", sa.UUID(), nullable=False),
        sa.Column("name", sa.String(length=120), nullable=False),
        sa.Column("phone_number", sa.String(length=32), nullable=False),
        sa.Column("relationship", sa.String(length=64), nullable=False),
        sa.Column("created_at", sa.DateTime(timezone=True), nullable=False),
        sa.Column("updated_at", sa.DateTime(timezone=True), nullable=False),
        sa.ForeignKeyConstraint(["owner_user_id"], ["users.id"], ondelete="CASCADE"),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index(
        "ix_emergency_contacts_owner_user_id",
        "emergency_contacts",
        ["owner_user_id"],
        unique=False,
    )

    op.create_table(
        "location_view_audit_logs",
        sa.Column("id", sa.UUID(), nullable=False),
        sa.Column("viewer_user_id", sa.UUID(), nullable=False),
        sa.Column("viewer_role", sa.String(length=32), nullable=False),
        sa.Column("target_user_id", sa.UUID(), nullable=False),
        sa.Column("trip_id", sa.UUID(), nullable=True),
        sa.Column("access_reason", sa.String(length=64), nullable=False),
        sa.Column("viewed_at_utc", sa.DateTime(timezone=True), nullable=False),
        sa.CheckConstraint(
            "viewer_role IN ('guardian', 'command_center')",
            name="ck_location_view_audit_viewer_role",
        ),
        sa.ForeignKeyConstraint(["target_user_id"], ["users.id"], ondelete="CASCADE"),
        sa.ForeignKeyConstraint(["viewer_user_id"], ["users.id"], ondelete="CASCADE"),
        sa.PrimaryKeyConstraint("id"),
    )
    op.create_index(
        "ix_location_view_audit_logs_viewer_user_id",
        "location_view_audit_logs",
        ["viewer_user_id"],
        unique=False,
    )
    op.create_index(
        "ix_location_view_audit_logs_target_user_id",
        "location_view_audit_logs",
        ["target_user_id"],
        unique=False,
    )
    op.create_index(
        "ix_location_view_audit_target_time",
        "location_view_audit_logs",
        ["target_user_id", "viewed_at_utc"],
        unique=False,
    )


def downgrade() -> None:
    op.drop_index("ix_location_view_audit_target_time", table_name="location_view_audit_logs")
    op.drop_index("ix_location_view_audit_logs_target_user_id", table_name="location_view_audit_logs")
    op.drop_index("ix_location_view_audit_logs_viewer_user_id", table_name="location_view_audit_logs")
    op.drop_table("location_view_audit_logs")

    op.drop_index("ix_emergency_contacts_owner_user_id", table_name="emergency_contacts")
    op.drop_table("emergency_contacts")

    op.drop_index("uq_guardian_links_active_or_pending", table_name="guardian_links")
    op.drop_index("ix_guardian_links_guardian_user_id", table_name="guardian_links")
    op.drop_index("ix_guardian_links_requester_user_id", table_name="guardian_links")
    op.drop_table("guardian_links")

    op.drop_index("ix_users_rahbar_account_number", table_name="users")
    op.drop_constraint("ck_users_role", "users", type_="check")
    op.drop_column("users", "live_share_enabled")
    op.drop_column("users", "role")
    op.drop_column("users", "rahbar_account_number")
