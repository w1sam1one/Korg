from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy import select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session, selectinload

from ..db import get_db
from ..models import Area, Bin, Staff
from ..schemas import AreaIn, AreaOut, BinOut
from ..security import current_staff, require_admin

router = APIRouter(prefix="/api/areas", tags=["lägen"])


def _get(db: Session, area_id: int) -> Area:
    a = db.get(Area, area_id)
    if a is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Läget finns inte")
    return a


@router.get("", response_model=list[AreaOut])
def list_areas(_: Staff = Depends(current_staff), db: Session = Depends(get_db)):
    return db.scalars(select(Area).options(selectinload(Area.bins)).order_by(Area.name)).all()


@router.get("/{area_id}/bins", response_model=list[BinOut])
def area_bins(area_id: int, _: Staff = Depends(current_staff), db: Session = Depends(get_db)):
    """Korgarna som hör till ett läge – det appen visar för dagens läge."""
    _get(db, area_id)
    return db.scalars(
        select(Bin)
        .options(selectinload(Bin.area), selectinload(Bin.emptied_by_staff))
        .where(Bin.area_id == area_id, Bin.active.is_(True))
        .order_by(Bin.name)
    ).all()


@router.post("", response_model=AreaOut, status_code=201)
def create_area(body: AreaIn, _: Staff = Depends(require_admin), db: Session = Depends(get_db)):
    a = Area(name=body.name.strip())
    db.add(a)
    try:
        db.commit()
    except IntegrityError:
        db.rollback()
        raise HTTPException(status.HTTP_409_CONFLICT, "Det finns redan ett läge med det namnet") from None
    db.refresh(a)
    return a


@router.patch("/{area_id}", response_model=AreaOut)
def rename_area(area_id: int, body: AreaIn, _: Staff = Depends(require_admin), db: Session = Depends(get_db)):
    a = _get(db, area_id)
    a.name = body.name.strip()
    try:
        db.commit()
    except IntegrityError:
        db.rollback()
        raise HTTPException(status.HTTP_409_CONFLICT, "Det finns redan ett läge med det namnet") from None
    db.refresh(a)
    return a


@router.delete("/{area_id}", status_code=204)
def delete_area(area_id: int, _: Staff = Depends(require_admin), db: Session = Depends(get_db)):
    """Tar bort läget. Korgarna finns kvar men blir utan läge."""
    a = _get(db, area_id)
    for b in a.bins:
        b.area_id = None
    db.delete(a)
    db.commit()
