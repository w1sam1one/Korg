"""Affärslogik för tömningar och statusrapporter.

Allt är idempotent och tål att händelser kommer i fel ordning, eftersom
appen köar händelser offline och skickar dem när täckningen kommer tillbaka.
"""

from __future__ import annotations

from datetime import UTC, datetime, timedelta

from sqlalchemy import select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from .models import Bin, Emptying, Staff, utcnow
from .schemas import SyncOp, SyncResult

# Klockan i en telefon kan gå fel. Händelser långt fram i tiden sätts till serverns tid.
MAX_CLOCK_SKEW = timedelta(minutes=5)
# Händelser äldre än så här avvisas. Annars skulle någon kunna "efterregistrera"
# tömningar långt i efterhand. Loggen visar dessutom alltid när servern tog emot händelsen.
MAX_BACKDATE = timedelta(days=7)
# Ångra är bara tillåtet en kort tid efter tömningen.
UNDO_WINDOW = timedelta(hours=12)


class OpError(Exception):
    def __init__(self, msg: str, permanent: bool = True):
        super().__init__(msg)
        self.msg = msg
        self.permanent = permanent


def _clamp(at: datetime) -> datetime:
    now = utcnow()
    if at.tzinfo is None:
        at = at.replace(tzinfo=UTC)
    if at < now - MAX_BACKDATE:
        raise OpError(f"Händelsen är äldre än {MAX_BACKDATE.days} dygn och kan inte registreras")
    return now if at > now + MAX_CLOCK_SKEW else at


def _get_bin(db: Session, bin_id: int | None) -> Bin:
    if bin_id is None:
        raise OpError("bin_id saknas")
    b = db.get(Bin, bin_id)
    if b is None:
        raise OpError(f"Korg {bin_id} finns inte")
    return b


def recompute_last_emptied(db: Session, b: Bin) -> None:
    latest = db.scalars(
        select(Emptying)
        .where(Emptying.bin_id == b.id, Emptying.undone_at.is_(None))
        .order_by(Emptying.emptied_at.desc())
        .limit(1)
    ).first()
    b.last_emptied_at = latest.emptied_at if latest else None
    b.last_emptied_by = latest.staff_id if latest else None


def record_emptying(db: Session, staff: Staff, event_id: str, bin_id: int, at: datetime) -> Bin:
    existing = db.scalars(select(Emptying).where(Emptying.client_event_id == event_id)).first()
    if existing is not None:
        if existing.staff_id != staff.id:
            raise OpError("Händelse-id används redan av någon annan")
        return existing.bin  # redan registrerad – idempotent
    b = _get_bin(db, bin_id)
    at = _clamp(at)
    db.add(Emptying(client_event_id=event_id, bin_id=b.id, staff_id=staff.id, emptied_at=at))
    # Händelser kan komma i fel ordning: uppdatera bara om denna är nyare.
    if b.last_emptied_at is None or at >= b.last_emptied_at:
        b.last_emptied_at = at
        b.last_emptied_by = staff.id
    if b.status_updated_at is None or at >= b.status_updated_at:
        b.status = "ok"
        b.status_updated_at = at
    return b


def undo_emptying(db: Session, staff: Staff, target_id: str | None) -> Bin | None:
    if not target_id:
        raise OpError("target_id saknas")
    e = db.scalars(select(Emptying).where(Emptying.client_event_id == target_id)).first()
    if e is None:
        return None  # finns inte (t.ex. togs bort innan synk) – inget att ångra
    if e.staff_id != staff.id and staff.role != "admin":
        raise OpError("Du kan bara ångra dina egna tömningar")
    if e.undone_at is None:
        if utcnow() - e.received_at > UNDO_WINDOW and staff.role != "admin":
            raise OpError("För gammal tömning för att ångras – kontakta arbetsledningen")
        e.undone_at = utcnow()
        db.flush()
        recompute_last_emptied(db, e.bin)
    return e.bin


def report_status(db: Session, bin_id: int | None, status: str | None, at: datetime) -> Bin:
    if status not in ("ok", "snart_full", "full"):
        raise OpError("Ogiltig status")
    b = _get_bin(db, bin_id)
    at = _clamp(at)
    if b.status_updated_at is None or at >= b.status_updated_at:
        b.status = status
        b.status_updated_at = at
    return b


def apply_ops(db: Session, staff: Staff, ops: list[SyncOp]) -> tuple[list[SyncResult], list[Bin]]:
    results: list[SyncResult] = []
    touched: dict[int, Bin] = {}
    for op in ops:
        try:
            with db.begin_nested():
                if op.type == "empty":
                    b = record_emptying(db, staff, op.id, op.bin_id, op.at)  # type: ignore[arg-type]
                elif op.type == "undo_empty":
                    b = undo_emptying(db, staff, op.target_id)
                else:
                    b = report_status(db, op.bin_id, op.status, op.at)
            if b is not None:
                touched[b.id] = b
            results.append(SyncResult(id=op.id, ok=True))
        except OpError as exc:
            results.append(SyncResult(id=op.id, ok=False, error=exc.msg, permanent=exc.permanent))
        except IntegrityError:
            results.append(SyncResult(id=op.id, ok=False, error="Konflikt, försök igen", permanent=False))
    db.commit()
    for b in touched.values():
        db.refresh(b)
    return results, list(touched.values())
