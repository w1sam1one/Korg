from __future__ import annotations

import csv
import io
from datetime import datetime
from zoneinfo import ZoneInfo

from fastapi import APIRouter, Depends, Query
from fastapi.responses import StreamingResponse
from sqlalchemy import select
from sqlalchemy.orm import Session, selectinload

from ..config import settings
from ..db import get_db
from ..models import Bin, Emptying, Staff
from ..schemas import EmptyingOut, SyncIn, SyncOut
from ..security import current_staff, require_admin
from ..services import apply_ops

router = APIRouter(prefix="/api", tags=["tömningslogg"])


def csv_safe(value: object) -> str:
    """Förhindrar CSV-/formelinjektion: Excel tolkar celler som börjar med = + - @ som formler."""
    text = "" if value is None else str(value)
    return "'" + text if text[:1] in ("=", "+", "-", "@", "\t", "\r") else text


@router.post("/sync", response_model=SyncOut)
def sync(body: SyncIn, staff: Staff = Depends(current_staff), db: Session = Depends(get_db)):
    """Tar emot appens offline-kö. Varje händelse har ett klient-UUID och kan skickas flera gånger utan dubbletter."""
    results, bins, tasks, issues = apply_ops(db, staff, body.ops)
    return SyncOut(results=results, bins=bins, tasks=tasks, issues=issues)


@router.get("/emptyings", response_model=list[EmptyingOut])
def list_emptyings(
    area_id: int | None = None,
    staff_id: int | None = None,
    bin_id: int | None = None,
    since: datetime | None = None,
    until: datetime | None = None,
    include_undone: bool = False,
    limit: int = Query(500, ge=1, le=10000),
    format: str = Query("json", pattern="^(json|csv)$"),
    _: Staff = Depends(require_admin),
    db: Session = Depends(get_db),
):
    q = (
        select(Emptying)
        .options(selectinload(Emptying.bin).selectinload(Bin.area), selectinload(Emptying.staff))
        .order_by(Emptying.emptied_at.desc())
        .limit(limit)
    )
    if area_id is not None:
        q = q.join(Bin, Bin.id == Emptying.bin_id).where(Bin.area_id == area_id)
    if staff_id is not None:
        q = q.where(Emptying.staff_id == staff_id)
    if bin_id is not None:
        q = q.where(Emptying.bin_id == bin_id)
    if since is not None:
        q = q.where(Emptying.emptied_at >= since)
    if until is not None:
        q = q.where(Emptying.emptied_at < until)
    if not include_undone:
        q = q.where(Emptying.undone_at.is_(None))
    rows = db.scalars(q).all()
    if format == "json":
        return rows

    tz = ZoneInfo(settings.timezone)
    buf = io.StringIO()
    w = csv.writer(buf, delimiter=";")
    w.writerow(["tömd (lokal tid)", "korg-id", "korg", "leg", "personal", "mottagen", "ångrad", "händelse-id"])
    for e in rows:
        w.writerow(
            [
                e.emptied_at.astimezone(tz).strftime("%Y-%m-%d %H:%M"),
                e.bin_id,
                csv_safe(e.bin_name),
                csv_safe(e.area_name),
                csv_safe(e.staff_name),
                e.received_at.astimezone(tz).strftime("%Y-%m-%d %H:%M"),
                e.undone_at.astimezone(tz).strftime("%Y-%m-%d %H:%M") if e.undone_at else "",
                e.client_event_id,
            ]
        )
    data = "\ufeff" + buf.getvalue()  # BOM så att Excel visar å/ä/ö rätt
    return StreamingResponse(
        iter([data]),
        media_type="text/csv; charset=utf-8",
        headers={"Content-Disposition": 'attachment; filename="tomningslogg.csv"'},
    )
