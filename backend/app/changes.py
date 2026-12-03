"""Ändringsräknaren: ökas automatiskt när leg, korgar eller ytor ändras.

Lyssnaren sitter på alla sessioner, så ingen endpoint kan glömma att öka räknaren.
Ökningen görs i samma transaktion som ändringen: rullas ändringen tillbaka gör
räknaren det också.
"""

from __future__ import annotations

from sqlalchemy import event, select, update
from sqlalchemy.orm import Session

from .models import Area, AreaTask, Bin, SyncState

WATCHED = (Area, Bin, AreaTask)


def _touches_app_data(session: Session) -> bool:
    for obj in (*session.new, *session.deleted):
        if isinstance(obj, WATCHED):
            return True
    for obj in session.dirty:
        if isinstance(obj, WATCHED) and session.is_modified(obj, include_collections=False):
            return True
    return False


@event.listens_for(Session, "before_flush")
def _mark(session: Session, _ctx, _instances) -> None:
    if _touches_app_data(session):
        session.info["bump_rev"] = True


@event.listens_for(Session, "after_flush")
def _bump(session: Session, _ctx) -> None:
    if not session.info.pop("bump_rev", False):
        return
    conn = session.connection()
    res = conn.execute(update(SyncState).where(SyncState.id == 1).values(rev=SyncState.rev + 1))
    if res.rowcount == 0:
        conn.execute(SyncState.__table__.insert().values(id=1, rev=1))


def current_rev(db: Session) -> int:
    return db.scalar(select(SyncState.rev).where(SyncState.id == 1)) or 0
