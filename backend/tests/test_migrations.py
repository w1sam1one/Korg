"""Säkerställer att databasmigreringarna ger exakt samma schema som modellerna.

Faller detta test har någon ändrat app/models.py utan att skapa en migrering:
    cd backend && alembic revision --autogenerate -m "beskrivning"
"""

from alembic import command
from alembic.autogenerate import compare_metadata
from alembic.runtime.migration import MigrationContext
from sqlalchemy import create_engine, event, inspect

from app.migrate import alembic_config
from app.models import Base


def _engine(path):
    eng = create_engine(f"sqlite:///{path}")

    @event.listens_for(eng, "connect")
    def _fk(dbapi_conn, _):
        dbapi_conn.execute("PRAGMA foreign_keys=ON")

    return eng


def test_migrations_match_models(tmp_path):
    eng = _engine(tmp_path / "mig.db")
    cfg = alembic_config()
    with eng.begin() as conn:
        cfg.attributes["connection"] = conn
        command.upgrade(cfg, "head")
    with eng.connect() as conn:
        diff = compare_metadata(MigrationContext.configure(conn, opts={"compare_type": True}), Base.metadata)
    assert diff == [], f"Modellerna och migreringarna skiljer sig: {diff}"


def test_downgrade_and_upgrade_again(tmp_path):
    eng = _engine(tmp_path / "mig2.db")
    cfg = alembic_config()
    with eng.begin() as conn:
        cfg.attributes["connection"] = conn
        command.upgrade(cfg, "head")
        command.downgrade(cfg, "base")
        command.upgrade(cfg, "head")
    assert {"areas", "bins", "staff", "emptyings"} <= set(inspect(eng).get_table_names())
