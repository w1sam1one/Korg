"""Appens bakgrundsuppdatering: en billig fråga om något ändrats, och allt på en gång."""

from __future__ import annotations

from fastapi import APIRouter, Depends
from sqlalchemy import select
from sqlalchemy.orm import Session, selectinload

from ..changes import current_rev
from ..db import get_db
from ..models import Area, AreaTask, Bin, Staff
from ..schemas import ChangesOut, SnapshotOut
from ..security import current_staff

router = APIRouter(prefix="/api", tags=["synk"])


@router.get("/changes", response_model=ChangesOut)
def changes(_: Staff = Depends(current_staff), db: Session = Depends(get_db)):
    """Ändringsräknaren. Appen frågar ofta och hämtar /api/snapshot bara när den ändrats."""
    return {"rev": current_rev(db)}


@router.get("/snapshot", response_model=SnapshotOut)
def snapshot(_: Staff = Depends(current_staff), db: Session = Depends(get_db)):
    """Alla leg med sina aktiva korgar och ytor.

    Räknaren läses först: ändras något medan svaret byggs är räknaren i svaret
    äldre än datan, och appen hämtar om vid nästa fråga. Den missar alltså aldrig en ändring.
    """
    rev = current_rev(db)
    areas = db.scalars(select(Area).options(selectinload(Area.bins)).order_by(Area.name)).all()
    bins = db.scalars(
        select(Bin)
        .options(selectinload(Bin.area), selectinload(Bin.emptied_by_staff))
        .where(Bin.active.is_(True), Bin.area_id.is_not(None))
        .order_by(Bin.area_id, Bin.sort_order.is_(None), Bin.sort_order, Bin.name)
    ).all()
    tasks = db.scalars(
        select(AreaTask)
        .options(selectinload(AreaTask.area), selectinload(AreaTask.done_by_staff))
        .where(AreaTask.active.is_(True), AreaTask.area_id.is_not(None))
        .order_by(AreaTask.area_id, AreaTask.sort_order.is_(None), AreaTask.sort_order, AreaTask.name)
    ).all()
    return {"rev": rev, "areas": areas, "bins": bins, "tasks": tasks}
