"""Kör databasmigreringar (Alembic) vid start, så att en befintlig databas
uppgraderas automatiskt när nya versioner av backend driftsätts."""

from __future__ import annotations

from pathlib import Path

from alembic import command
from alembic.config import Config
from sqlalchemy import inspect

from .db import engine

BACKEND_DIR = Path(__file__).resolve().parent.parent
FIRST_REVISION = "0001"


def alembic_config() -> Config:
    cfg = Config(str(BACKEND_DIR / "alembic.ini"))
    cfg.set_main_option("script_location", str(BACKEND_DIR / "migrations"))
    return cfg


def upgrade_database() -> None:
    cfg = alembic_config()
    tables = set(inspect(engine).get_table_names())
    if "bins" in tables and "alembic_version" not in tables:
        # Databasen skapades innan migreringar fanns – markera den som första versionen.
        command.stamp(cfg, FIRST_REVISION)
    command.upgrade(cfg, "head")
