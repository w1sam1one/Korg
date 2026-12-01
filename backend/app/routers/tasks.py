"""Ytuppgifter: ytor i ett leg där personalen plockar skräp eller blåser skräp till en sopmaskin.

Admin lägger till, ändrar och tar bort. Personalen bockar av via /api/sync (task_done / undo_task_done).
"""

from __future__ import annotations

from datetime import datetime

from fastapi import APIRouter, Depends, HTTPException, Query, status
from sqlalchemy import func, select
from sqlalchemy.orm import Session, selectinload

from ..db import get_db
from ..models import Area, AreaTask, Staff, TaskCompletion
from ..schemas import TaskCompletionOut, TaskCreate, TaskOut, TaskUpdate
from ..security import require_admin

router = APIRouter(prefix="/api", tags=["ytuppgifter"])


def _get(db: Session, task_id: int) -> AreaTask:
    t = db.get(AreaTask, task_id)
    if t is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Uppgiften finns inte")
    return t


def _check_area(db: Session, area_id: int | None) -> None:
    if area_id is not None and db.get(Area, area_id) is None:
        raise HTTPException(422, "Leget finns inte")


@router.get("/tasks", response_model=list[TaskOut])
def list_tasks(
    area_id: int | None = Query(None, description="Filtrera på leg"),
    include_inactive: bool = False,
    _: Staff = Depends(require_admin),
    db: Session = Depends(get_db),
):
    q = (
        select(AreaTask)
        .options(selectinload(AreaTask.area), selectinload(AreaTask.done_by_staff))
        .order_by(AreaTask.area_id, AreaTask.sort_order.is_(None), AreaTask.sort_order, AreaTask.name)
    )
    if area_id is not None:
        q = q.where(AreaTask.area_id == area_id)
    if not include_inactive:
        q = q.where(AreaTask.active.is_(True))
    return db.scalars(q).all()


@router.post("/tasks", response_model=TaskOut, status_code=201)
def create_task(body: TaskCreate, _: Staff = Depends(require_admin), db: Session = Depends(get_db)):
    _check_area(db, body.area_id)
    t = AreaTask(**body.model_dump())
    t.name = t.name.strip()
    t.note = t.note.strip()
    db.add(t)
    db.commit()
    db.refresh(t)
    return t


@router.patch("/tasks/{task_id}", response_model=TaskOut)
def update_task(task_id: int, body: TaskUpdate, _: Staff = Depends(require_admin), db: Session = Depends(get_db)):
    t = _get(db, task_id)
    data = body.model_dump(exclude_unset=True)
    if "area_id" in data:
        _check_area(db, data["area_id"])
    for key, value in data.items():
        if key in {"kind", "name", "note", "polygon", "active"} and value is None:
            continue  # dessa fält kan inte nollställas
        if isinstance(value, str):
            value = value.strip()
        setattr(t, key, value)
    db.commit()
    db.refresh(t)
    return t


@router.delete("/tasks/{task_id}")
def delete_task(task_id: int, _: Staff = Depends(require_admin), db: Session = Depends(get_db)):
    """Tar bort uppgiften. Har den historik arkiveras den i stället, så att loggen finns kvar."""
    t = _get(db, task_id)
    has_log = db.scalar(select(func.count()).select_from(TaskCompletion).where(TaskCompletion.task_id == t.id))
    if has_log:
        t.active = False
        t.area_id = None
        t.sort_order = None
        db.commit()
        return {"deleted": False, "archived": True}
    db.delete(t)
    db.commit()
    return {"deleted": True, "archived": False}


@router.get("/task-completions", response_model=list[TaskCompletionOut])
def list_completions(
    area_id: int | None = None,
    staff_id: int | None = None,
    task_id: int | None = None,
    since: datetime | None = None,
    until: datetime | None = None,
    include_undone: bool = False,
    limit: int = Query(500, ge=1, le=10000),
    _: Staff = Depends(require_admin),
    db: Session = Depends(get_db),
):
    """Logg över utförda ytuppgifter (bara admin). Personuppgifter: gallras med purge-log."""
    q = (
        select(TaskCompletion)
        .options(selectinload(TaskCompletion.task).selectinload(AreaTask.area), selectinload(TaskCompletion.staff))
        .order_by(TaskCompletion.done_at.desc())
        .limit(limit)
    )
    if area_id is not None:
        q = q.join(AreaTask, AreaTask.id == TaskCompletion.task_id).where(AreaTask.area_id == area_id)
    if staff_id is not None:
        q = q.where(TaskCompletion.staff_id == staff_id)
    if task_id is not None:
        q = q.where(TaskCompletion.task_id == task_id)
    if since is not None:
        q = q.where(TaskCompletion.done_at >= since)
    if until is not None:
        q = q.where(TaskCompletion.done_at < until)
    if not include_undone:
        q = q.where(TaskCompletion.undone_at.is_(None))
    return db.scalars(q).all()
