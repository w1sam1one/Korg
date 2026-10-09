from __future__ import annotations

from datetime import UTC, datetime, timedelta

from fastapi import APIRouter, Depends, HTTPException, Query, Request, status
from sqlalchemy import select
from sqlalchemy.orm import Session, selectinload

from ..db import get_db
from ..models import Emptying, Staff
from ..schemas import EmptyingOut, LoginIn, StaffOut, TokenOut
from ..security import create_token, current_staff, ip_throttle, user_throttle, verify_dummy, verify_password

router = APIRouter(prefix="/api", tags=["inloggning"])


@router.post("/auth/login", response_model=TokenOut)
def login(body: LoginIn, request: Request, db: Session = Depends(get_db)):
    username = body.username.strip().lower()
    ip = request.client.host if request.client else "?"
    user_throttle.check(username)
    ip_throttle.check(ip)
    staff = db.scalars(select(Staff).where(Staff.username == username)).first()
    if staff is None:
        verify_dummy()
        ok = False
    else:
        ok = verify_password(body.password, staff.password_hash) and staff.active
    if not ok:
        user_throttle.fail(username)
        ip_throttle.fail(ip)
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Fel användarnamn eller lösenord")
    user_throttle.success(username)
    token, exp = create_token(staff)
    return TokenOut(access_token=token, expires_at=exp, staff=StaffOut.model_validate(staff))


@router.get("/me", response_model=StaffOut)
def me(staff: Staff = Depends(current_staff)):
    return staff


@router.get("/me/history", response_model=list[EmptyingOut])
def my_history(
    days: int = Query(7, ge=1, le=90),
    staff: Staff = Depends(current_staff),
    db: Session = Depends(get_db),
):
    """Personalens egen historik av tömda korgar."""
    since = datetime.now(UTC) - timedelta(days=days)
    rows = db.scalars(
        select(Emptying)
        .options(selectinload(Emptying.bin), selectinload(Emptying.staff))
        .where(Emptying.staff_id == staff.id, Emptying.emptied_at >= since, Emptying.undone_at.is_(None))
        .order_by(Emptying.emptied_at.desc())
        .limit(500)
    ).all()
    return rows
