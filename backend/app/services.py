"""Affärslogik för tömningar, statusrapporter, ytuppgifter och ärenden.

Allt är idempotent och tål att händelser kommer i fel ordning, eftersom
appen köar händelser offline och skickar dem när täckningen kommer tillbaka.
"""

from __future__ import annotations

from datetime import UTC, datetime, timedelta

from sqlalchemy import select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session

from .models import Area, AreaTask, Bin, Emptying, Issue, Staff, TaskCompletion, utcnow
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
    e = Emptying(client_event_id=event_id, bin_id=b.id, staff_id=staff.id, emptied_at=at)
    db.add(e)
    # Händelser kan komma i fel ordning: uppdatera bara om denna är nyare.
    if b.last_emptied_at is None or at >= b.last_emptied_at:
        b.last_emptied_at = at
        b.last_emptied_by = staff.id
    if b.status_updated_at is None or at >= b.status_updated_at:
        # Spara fyllnadsgraden före tömningen, så att ett ångra kan ställa tillbaka den.
        e.prev_status = b.status
        e.prev_status_updated_at = b.status_updated_at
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
        _restore_status(e)
    return e.bin


def _restore_status(e: Emptying) -> None:
    """Ställer tillbaka fyllnadsgraden som gällde före en ångrad tömning.

    Bara om tömningen fortfarande är det senaste som satte fyllnadsgraden. Har någon
    rapporterat en ny fyllnadsgrad eller tömt korgen igen efteråt gäller den i stället.
    """
    b = e.bin
    if e.prev_status is None or b.status != "ok" or b.status_updated_at != e.emptied_at:
        return
    b.status = e.prev_status
    b.status_updated_at = e.prev_status_updated_at


def report_status(db: Session, bin_id: int | None, status: str | None, at: datetime) -> Bin:
    if status not in ("ok", "snart_full", "full"):
        raise OpError("Ogiltig status")
    b = _get_bin(db, bin_id)
    at = _clamp(at)
    if b.status_updated_at is None or at >= b.status_updated_at:
        b.status = status
        b.status_updated_at = at
    return b


def _get_task(db: Session, task_id: int | None) -> AreaTask:
    if task_id is None:
        raise OpError("task_id saknas")
    t = db.get(AreaTask, task_id)
    if t is None:
        raise OpError(f"Uppgift {task_id} finns inte")
    return t


def recompute_last_done(db: Session, t: AreaTask) -> None:
    latest = db.scalars(
        select(TaskCompletion)
        .where(TaskCompletion.task_id == t.id, TaskCompletion.undone_at.is_(None))
        .order_by(TaskCompletion.done_at.desc())
        .limit(1)
    ).first()
    t.last_done_at = latest.done_at if latest else None
    t.last_done_by = latest.staff_id if latest else None


def record_task_done(db: Session, staff: Staff, event_id: str, task_id: int | None, at: datetime) -> AreaTask:
    """Personalen har gjort klart en ytuppgift. Idempotent på samma sätt som tömningar."""
    existing = db.scalars(select(TaskCompletion).where(TaskCompletion.client_event_id == event_id)).first()
    if existing is not None:
        if existing.staff_id != staff.id:
            raise OpError("Händelse-id används redan av någon annan")
        return existing.task
    t = _get_task(db, task_id)
    at = _clamp(at)
    db.add(TaskCompletion(client_event_id=event_id, task_id=t.id, staff_id=staff.id, done_at=at))
    if t.last_done_at is None or at >= t.last_done_at:
        t.last_done_at = at
        t.last_done_by = staff.id
    return t


def undo_task_done(db: Session, staff: Staff, target_id: str | None) -> AreaTask | None:
    if not target_id:
        raise OpError("target_id saknas")
    c = db.scalars(select(TaskCompletion).where(TaskCompletion.client_event_id == target_id)).first()
    if c is None:
        return None
    if c.staff_id != staff.id and staff.role != "admin":
        raise OpError("Du kan bara ångra dina egna uppgifter")
    if c.undone_at is None:
        if utcnow() - c.received_at > UNDO_WINDOW and staff.role != "admin":
            raise OpError("För gammal uppgift för att ångras – kontakta arbetsledningen")
        c.undone_at = utcnow()
        db.flush()
        recompute_last_done(db, c.task)
    return c.task


# ---------------------------------------------------------------- ärenden
def _get_area(db: Session, area_id: int | None) -> Area:
    if area_id is None:
        raise OpError("area_id saknas")
    a = db.get(Area, area_id)
    if a is None:
        raise OpError(f"Leg {area_id} finns inte")
    return a


def record_area_day(db: Session, staff: Staff, area_id: int | None, at: datetime) -> None:
    """Personen har valt leget i appen. Det senaste valet gäller, även om händelserna kommer i fel ordning."""
    a = _get_area(db, area_id)
    at = _clamp(at)
    if staff.current_area_at is None or at >= staff.current_area_at:
        staff.current_area_id = a.id
        staff.current_area_at = at


def create_issue_from_staff(db: Session, staff: Staff, op: SyncOp) -> Issue:
    """Personalen har skapat ett ärende. op.id är ärendets klient-UUID, så det blir aldrig dubbelt."""
    existing = db.scalars(select(Issue).where(Issue.client_id == op.id)).first()
    if existing is not None:
        if existing.created_by != staff.id:
            raise OpError("Händelse-id används redan av någon annan")
        return existing
    a = _get_area(db, op.area_id)
    if op.lat is None or op.lng is None:
        raise OpError("Platsen saknas")
    at = _clamp(op.at)
    issue = Issue(
        client_id=op.id,
        area_id=a.id,
        lat=op.lat,
        lng=op.lng,
        description=(op.text or "").strip(),
        severity=op.severity or "medel",
        status="oppen",
        source="personal",
        created_by=staff.id,
        created_at=at,
    )
    db.add(issue)
    db.flush()
    return issue


def close_issue(
    db: Session, staff: Staff, event_id: str, target_id: str | None, note: str | None, at: datetime
) -> Issue:
    """Avslutar ett ärende. Idempotent: samma avslut kan skickas flera gånger.

    Ett ärende som redan är avslutat behåller sitt första avslut. Har admin öppnat ärendet igen
    efter att avslutet gjordes ute räknas avslutet inte (det gällde läget före).
    """
    if not target_id:
        raise OpError("target_id saknas")
    issue = db.scalars(select(Issue).where(Issue.client_id == target_id)).first()
    if issue is None:
        raise OpError("Ärendet finns inte längre")
    at = _clamp(at)
    if issue.close_event_id == event_id or issue.status == "avslutad":
        return issue
    if issue.reopened_at is not None and at < issue.reopened_at:
        return issue
    issue.status = "avslutad"
    issue.closed_at = at
    issue.closed_by = staff.id
    issue.close_note = (note or "").strip()
    issue.close_event_id = event_id
    return issue


def apply_ops(
    db: Session, staff: Staff, ops: list[SyncOp]
) -> tuple[list[SyncResult], list[Bin], list[AreaTask], list[Issue]]:
    results: list[SyncResult] = []
    touched: dict[int, Bin] = {}
    touched_tasks: dict[int, AreaTask] = {}
    touched_issues: dict[int, Issue] = {}
    for op in ops:
        try:
            b: Bin | None = None
            t: AreaTask | None = None
            i: Issue | None = None
            with db.begin_nested():
                if op.type == "empty":
                    b = record_emptying(db, staff, op.id, op.bin_id, op.at)  # type: ignore[arg-type]
                elif op.type == "undo_empty":
                    b = undo_emptying(db, staff, op.target_id)
                elif op.type == "task_done":
                    t = record_task_done(db, staff, op.id, op.task_id, op.at)
                elif op.type == "undo_task_done":
                    t = undo_task_done(db, staff, op.target_id)
                elif op.type == "issue_create":
                    i = create_issue_from_staff(db, staff, op)
                elif op.type == "issue_close":
                    i = close_issue(db, staff, op.id, op.target_id, op.text, op.at)
                elif op.type == "area_day":
                    record_area_day(db, staff, op.area_id, op.at)
                else:
                    b = report_status(db, op.bin_id, op.status, op.at)
            if b is not None:
                touched[b.id] = b
            if t is not None:
                touched_tasks[t.id] = t
            if i is not None:
                touched_issues[i.id] = i
            results.append(SyncResult(id=op.id, ok=True))
        except OpError as exc:
            results.append(SyncResult(id=op.id, ok=False, error=exc.msg, permanent=exc.permanent))
        except IntegrityError:
            results.append(SyncResult(id=op.id, ok=False, error="Konflikt, försök igen", permanent=False))
    db.commit()
    for b in touched.values():
        db.refresh(b)
    for t in touched_tasks.values():
        db.refresh(t)
    for i in touched_issues.values():
        db.refresh(i)
    return results, list(touched.values()), list(touched_tasks.values()), list(touched_issues.values())
