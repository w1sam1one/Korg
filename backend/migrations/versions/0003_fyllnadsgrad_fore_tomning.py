"""Fyllnadsgraden före en tömning sparas i loggen, så att ångra kan ställa tillbaka den.

Revision ID: 0003
Revises: 0002
Skapad: 2026-12-01 22:40:00
"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

revision: str = "0003"
down_revision: str | None = "0002"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None


def upgrade() -> None:
    with op.batch_alter_table("emptyings", schema=None) as batch_op:
        batch_op.add_column(sa.Column("prev_status", sa.String(length=20), nullable=True))
        batch_op.add_column(sa.Column("prev_status_updated_at", sa.DateTime(), nullable=True))


def downgrade() -> None:
    with op.batch_alter_table("emptyings", schema=None) as batch_op:
        batch_op.drop_column("prev_status_updated_at")
        batch_op.drop_column("prev_status")
