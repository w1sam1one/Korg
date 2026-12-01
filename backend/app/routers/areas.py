from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy import select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session, selectinload

from ..db import get_db
from ..models import Area, AreaTask, Bin, Staff
from ..schemas import AreaIn, AreaOrderIn, AreaOut, BinOut, TaskOut
from ..security import current_staff, require_admin

router = APIRouter(prefix="/api/areas", tags=["leg"])


def _get(db: Session, area_id: int) -> Area:
    a = db.get(Area, area_id)
    if a is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Leget finns inte")
    return a


@router.get("", response_model=list[AreaOut])
def list_areas(_: Staff = Depends(current_staff), db: Session = Depends(get_db)):
    return db.scalars(select(Area).options(selectinload(Area.bins)).order_by(Area.name)).all()


@router.get("/{area_id}/bins", response_model=list[BinOut])
def area_bins(area_id: int, _: Staff = Depends(current_staff), db: Session = Depends(get_db)):
    """Korgarna som hör till ett leg – det appen visar för dagens leg. I admins ordning, sedan på namn."""
    _get(db, area_id)
    return db.scalars(
        select(Bin)
        .options(selectinload(Bin.area), selectinload(Bin.emptied_by_staff))
        .where(Bin.area_id == area_id, Bin.active.is_(True))
        .order_by(Bin.sort_order.is_(None), Bin.sort_order, Bin.name)
    ).all()


@router.get("/{area_id}/tasks", response_model=list[TaskOut])
def area_tasks(area_id: int, _: Staff = Depends(current_staff), db: Session = Depends(get_db)):
    """Ytuppgifterna i ett leg (plocka skräp, blåsa till sopmaskin)."""
    _get(db, area_id)
    return db.scalars(
        select(AreaTask)
        .options(selectinload(AreaTask.area), selectinload(AreaTask.done_by_staff))
        .where(AreaTask.area_id == area_id, AreaTask.active.is_(True))
        .order_by(AreaTask.sort_order.is_(None), AreaTask.sort_order, AreaTask.name)
    ).all()


@router.put("/{area_id}/order", response_model=AreaOut)
def set_order(area_id: int, body: AreaOrderIn, _: Staff = Depends(require_admin), db: Session = Depends(get_db)):
    """Admin bestämmer tömningsordningen. bin_ids i ordning; en tom lista tar bort ordningen."""
    a = _get(db, area_id)
    if len(set(body.bin_ids)) != len(body.bin_ids):
        raise HTTPException(422, "Samma korg finns flera gånger i ordningen")
    in_area = {b.id: b for b in a.bins if b.active}
    unknown = [i for i in body.bin_ids if i not in in_area]
    if unknown:
        raise HTTPException(422, f"Korgarna {unknown} hör inte till leget")
    pos = {bin_id: n for n, bin_id in enumerate(body.bin_ids, start=1)}
    for b in in_area.values():
        b.sort_order = pos.get(b.id)
    db.commit()
    db.refresh(a)
    return a


@router.post("", response_model=AreaOut, status_code=201)
def create_area(body: AreaIn, _: Staff = Depends(require_admin), db: Session = Depends(get_db)):
    a = Area(name=body.name.strip())
    db.add(a)
    try:
        db.commit()
    except IntegrityError:
        db.rollback()
        raise HTTPException(status.HTTP_409_CONFLICT, "Det finns redan ett leg med det namnet") from None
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
        raise HTTPException(status.HTTP_409_CONFLICT, "Det finns redan ett leg med det namnet") from None
    db.refresh(a)
    return a


@router.delete("/{area_id}", status_code=204)
def delete_area(area_id: int, _: Staff = Depends(require_admin), db: Session = Depends(get_db)):
    """Tar bort leget. Korgarna och uppgifterna finns kvar men blir utan leg."""
    a = _get(db, area_id)
    for b in a.bins:
        b.area_id = None
        b.sort_order = None
    for t in db.scalars(select(AreaTask).where(AreaTask.area_id == a.id)):
        t.area_id = None
    db.delete(a)
    db.commit()
