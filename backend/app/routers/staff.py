from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy import select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.orm import Session, selectinload

from ..db import get_db
from ..models import Area, Staff
from ..schemas import StaffCreate, StaffOut, StaffUpdate
from ..security import hash_password, require_admin

router = APIRouter(prefix="/api/staff", tags=["personal"])


def _check_area(db: Session, area_id: int | None) -> None:
    if area_id is not None and db.get(Area, area_id) is None:
        raise HTTPException(422, "Leget finns inte")


@router.get("", response_model=list[StaffOut])
def list_staff(_: Staff = Depends(require_admin), db: Session = Depends(get_db)):
    return db.scalars(
        select(Staff).options(selectinload(Staff.default_area), selectinload(Staff.current_area)).order_by(Staff.name)
    ).all()


@router.post("", response_model=StaffOut, status_code=201)
def create_staff(body: StaffCreate, _: Staff = Depends(require_admin), db: Session = Depends(get_db)):
    _check_area(db, body.default_area_id)
    s = Staff(
        name=body.name.strip(),
        username=body.username,
        password_hash=hash_password(body.password),
        role=body.role,
        default_area_id=body.default_area_id,
    )
    db.add(s)
    try:
        db.commit()
    except IntegrityError:
        db.rollback()
        raise HTTPException(status.HTTP_409_CONFLICT, "Användarnamnet är upptaget") from None
    db.refresh(s)
    return s


@router.patch("/{staff_id}", response_model=StaffOut)
def update_staff(
    staff_id: int,
    body: StaffUpdate,
    admin: Staff = Depends(require_admin),
    db: Session = Depends(get_db),
):
    s = db.get(Staff, staff_id)
    if s is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Personen finns inte")
    data = body.model_dump(exclude_unset=True)
    if s.id == admin.id and (data.get("active") is False or data.get("role") == "staff"):
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "Du kan inte ta bort din egen admin-behörighet")
    if "default_area_id" in data:
        _check_area(db, data["default_area_id"])
        s.default_area_id = data["default_area_id"]
    if data.get("name"):
        s.name = data["name"].strip()
    if data.get("role"):
        s.role = data["role"]
    if data.get("password"):
        s.password_hash = hash_password(data["password"])
        s.token_version += 1  # logga ut från alla enheter
    if data.get("active") is not None and data["active"] != s.active:
        s.active = data["active"]
        s.token_version += 1
    db.commit()
    db.refresh(s)
    return s
