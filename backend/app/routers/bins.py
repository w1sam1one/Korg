from __future__ import annotations

import uuid

from fastapi import APIRouter, Depends, HTTPException, Query, status
from sqlalchemy import func, select
from sqlalchemy.orm import Session, selectinload

from ..db import get_db
from ..models import Area, Bin, Emptying, Staff, utcnow
from ..schemas import BinCreate, BinOut, BinUpdate, EmptyingIn, StatusIn
from ..security import current_staff, require_admin
from ..services import OpError, record_emptying, report_status

router = APIRouter(prefix="/api/bins", tags=["korgar"])


def _get(db: Session, bin_id: int) -> Bin:
    b = db.get(Bin, bin_id)
    if b is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Korgen finns inte")
    return b


def _check_area(db: Session, area_id: int | None) -> None:
    if area_id is not None and db.get(Area, area_id) is None:
        raise HTTPException(422, "Leget finns inte")


@router.get("", response_model=list[BinOut])
def list_bins(
    area_id: int | None = Query(None, description="Filtrera på leg"),
    unassigned: bool = Query(False, description="Bara korgar utan leg"),
    include_inactive: bool = False,
    _: Staff = Depends(current_staff),
    db: Session = Depends(get_db),
):
    q = select(Bin).options(selectinload(Bin.area), selectinload(Bin.emptied_by_staff)).order_by(Bin.name)
    if unassigned:
        q = q.where(Bin.area_id.is_(None))
    elif area_id is not None:
        q = q.where(Bin.area_id == area_id)
    if not include_inactive:
        q = q.where(Bin.active.is_(True))
    return db.scalars(q).all()


@router.get("/{bin_id}", response_model=BinOut)
def get_bin(bin_id: int, _: Staff = Depends(current_staff), db: Session = Depends(get_db)):
    return _get(db, bin_id)


@router.post("", response_model=BinOut, status_code=201)
def create_bin(body: BinCreate, _: Staff = Depends(require_admin), db: Session = Depends(get_db)):
    _check_area(db, body.area_id)
    b = Bin(**body.model_dump(), status_updated_at=utcnow())
    db.add(b)
    db.commit()
    db.refresh(b)
    return b


@router.patch("/{bin_id}", response_model=BinOut)
def update_bin(bin_id: int, body: BinUpdate, _: Staff = Depends(require_admin), db: Session = Depends(get_db)):
    b = _get(db, bin_id)
    data = body.model_dump(exclude_unset=True)
    if "area_id" in data:
        _check_area(db, data["area_id"])
        if data["area_id"] != b.area_id:
            b.sort_order = None  # ny plats i ordningen sätts i det nya leget
    # Admin-vyn skickar alltid med status. Bara en faktisk ändring räknas som en ny
    # rapport, annars skulle ett namnbyte skriva över det personalen rapporterat offline.
    status_changed = data.get("status") is not None and data["status"] != b.status
    for key, value in data.items():
        if key in {"name", "lat", "lng", "lock_method", "status", "active"} and value is None:
            continue  # dessa fält kan inte nollställas
        setattr(b, key, value)
    if status_changed:
        b.status_updated_at = utcnow()
    db.commit()
    db.refresh(b)
    return b


@router.delete("/{bin_id}")
def delete_bin(bin_id: int, _: Staff = Depends(require_admin), db: Session = Depends(get_db)):
    """Tar bort korgen. Har den tömningshistorik arkiveras den i stället,
    så att loggen (beviset för utfört arbete) finns kvar."""
    b = _get(db, bin_id)
    has_log = db.scalar(select(func.count()).select_from(Emptying).where(Emptying.bin_id == b.id))
    if has_log:
        b.active = False
        b.area_id = None
        b.sort_order = None
        db.commit()
        return {"deleted": False, "archived": True}
    db.delete(b)
    db.commit()
    return {"deleted": True, "archived": False}


@router.post("/{bin_id}/status", response_model=BinOut)
def set_status(bin_id: int, body: StatusIn, _: Staff = Depends(current_staff), db: Session = Depends(get_db)):
    """Personal rapporterar fyllnadsgrad (ok / snart_full / full)."""
    try:
        b = report_status(db, bin_id, body.status, body.reported_at or utcnow())
    except OpError as exc:
        raise HTTPException(status.HTTP_404_NOT_FOUND, exc.msg) from None
    db.commit()
    db.refresh(b)
    return b


@router.post("/{bin_id}/empty", response_model=BinOut)
def empty_bin(
    bin_id: int,
    body: EmptyingIn | None = None,
    staff: Staff = Depends(current_staff),
    db: Session = Depends(get_db),
):
    """Markera en korg som tömd direkt (utan kö). Appen använder /api/sync."""
    event_id = body.client_event_id if body else str(uuid.uuid4())
    at = body.emptied_at if body else utcnow()
    try:
        b = record_emptying(db, staff, event_id, bin_id, at)
    except OpError as exc:
        raise HTTPException(status.HTTP_400_BAD_REQUEST, exc.msg) from None
    db.commit()
    db.refresh(b)
    return b
