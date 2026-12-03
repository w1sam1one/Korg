"""Ärenden med bilder, och personalens leg idag (staff.current_area_id).

Revision ID: 0004
Revises: 0003
Skapad: 2026-12-03 21:29:01.907670
"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

revision: str = "0004"
down_revision: str | None = "0003"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    op.create_table(
        "issues",
        sa.Column("id", sa.Integer(), nullable=False),
        sa.Column("client_id", sa.String(length=64), nullable=False),
        sa.Column("area_id", sa.Integer(), nullable=True),
        sa.Column("lat", sa.Float(), nullable=False),
        sa.Column("lng", sa.Float(), nullable=False),
        sa.Column("description", sa.String(length=500), nullable=False),
        sa.Column("severity", sa.String(length=10), nullable=False),
        sa.Column("status", sa.String(length=10), nullable=False),
        sa.Column("source", sa.String(length=10), nullable=False),
        sa.Column("created_by", sa.Integer(), nullable=True),
        sa.Column("created_at", sa.DateTime(), nullable=False),
        sa.Column("received_at", sa.DateTime(), nullable=False),
        sa.Column("closed_at", sa.DateTime(), nullable=True),
        sa.Column("closed_by", sa.Integer(), nullable=True),
        sa.Column("close_note", sa.String(length=500), nullable=False),
        sa.Column("close_event_id", sa.String(length=64), nullable=True),
        sa.Column("reopened_at", sa.DateTime(), nullable=True),
        sa.Column("updated_at", sa.DateTime(), nullable=False),
        sa.ForeignKeyConstraint(["area_id"], ["areas.id"], ondelete="SET NULL"),
        sa.ForeignKeyConstraint(["closed_by"], ["staff.id"], ondelete="SET NULL"),
        sa.ForeignKeyConstraint(["created_by"], ["staff.id"], ondelete="SET NULL"),
        sa.PrimaryKeyConstraint("id"),
    )
    with op.batch_alter_table("issues", schema=None) as batch_op:
        batch_op.create_index(batch_op.f("ix_issues_area_id"), ["area_id"], unique=False)
        batch_op.create_index(batch_op.f("ix_issues_client_id"), ["client_id"], unique=True)
        batch_op.create_index(batch_op.f("ix_issues_closed_at"), ["closed_at"], unique=False)
        batch_op.create_index(batch_op.f("ix_issues_created_at"), ["created_at"], unique=False)
        batch_op.create_index(batch_op.f("ix_issues_status"), ["status"], unique=False)

    op.create_table(
        "issue_photos",
        sa.Column("id", sa.Integer(), nullable=False),
        sa.Column("client_id", sa.String(length=64), nullable=False),
        sa.Column("issue_id", sa.Integer(), nullable=False),
        sa.Column("kind", sa.String(length=10), nullable=False),
        sa.Column("filename", sa.String(length=80), nullable=False),
        sa.Column("size", sa.Integer(), nullable=False),
        sa.Column("width", sa.Integer(), nullable=False),
        sa.Column("height", sa.Integer(), nullable=False),
        sa.Column("staff_id", sa.Integer(), nullable=True),
        sa.Column("created_at", sa.DateTime(), nullable=False),
        sa.ForeignKeyConstraint(["issue_id"], ["issues.id"], ondelete="CASCADE"),
        sa.ForeignKeyConstraint(["staff_id"], ["staff.id"], ondelete="SET NULL"),
        sa.PrimaryKeyConstraint("id"),
    )
    with op.batch_alter_table("issue_photos", schema=None) as batch_op:
        batch_op.create_index(batch_op.f("ix_issue_photos_client_id"), ["client_id"], unique=True)
        batch_op.create_index(batch_op.f("ix_issue_photos_issue_id"), ["issue_id"], unique=False)

    with op.batch_alter_table("staff", schema=None) as batch_op:
        batch_op.add_column(sa.Column("current_area_id", sa.Integer(), nullable=True))
        batch_op.add_column(sa.Column("current_area_at", sa.DateTime(), nullable=True))
        batch_op.create_index(batch_op.f("ix_staff_current_area_id"), ["current_area_id"], unique=False)
        batch_op.create_foreign_key(
            "fk_staff_current_area_id", "areas", ["current_area_id"], ["id"], ondelete="SET NULL"
        )


def downgrade() -> None:
    with op.batch_alter_table("staff", schema=None) as batch_op:
        batch_op.drop_constraint("fk_staff_current_area_id", type_="foreignkey")
        batch_op.drop_index(batch_op.f("ix_staff_current_area_id"))
        batch_op.drop_column("current_area_at")
        batch_op.drop_column("current_area_id")

    with op.batch_alter_table("issue_photos", schema=None) as batch_op:
        batch_op.drop_index(batch_op.f("ix_issue_photos_issue_id"))
        batch_op.drop_index(batch_op.f("ix_issue_photos_client_id"))

    op.drop_table("issue_photos")
    with op.batch_alter_table("issues", schema=None) as batch_op:
        batch_op.drop_index(batch_op.f("ix_issues_status"))
        batch_op.drop_index(batch_op.f("ix_issues_created_at"))
        batch_op.drop_index(batch_op.f("ix_issues_closed_at"))
        batch_op.drop_index(batch_op.f("ix_issues_client_id"))
        batch_op.drop_index(batch_op.f("ix_issues_area_id"))

    op.drop_table("issues")
