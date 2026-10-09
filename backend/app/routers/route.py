from __future__ import annotations

from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy import select
from sqlalchemy.orm import Session

from ..config import settings
from ..db import get_db
from ..models import Bin, Staff
from ..routing import plan_route
from ..schemas import RouteIn, RouteOut
from ..security import RateLimiter, current_staff

router = APIRouter(prefix="/api/route", tags=["rutt"])

# Varje ruttberäkning kan kosta pengar (Google) eller belasta OSRM – begränsa per person.
route_limiter = RateLimiter(max_calls=settings.route_rate_per_min, per_s=60)


@router.post("/optimize", response_model=RouteOut)
def optimize(body: RouteIn, staff: Staff = Depends(current_staff), db: Session = Depends(get_db)):
    """Föreslår i vilken ordning korgarna ska tömmas.

    Skicka bin_ids (t.ex. bara de som inte är tömda än) eller area_id för hela läget.
    start = personalens position om den är känd.
    """
    route_limiter.hit(staff.id, "Du har räknat om rutten många gånger i rad. Vänta en minut och försök igen.")
    # Bara admin får välja leverantör (t.ex. Google, som kostar per anrop). Övriga följer serverns inställning.
    provider = body.provider if staff.role == "admin" else None

    q = select(Bin).where(Bin.active.is_(True))
    if body.bin_ids:
        q = q.where(Bin.id.in_(body.bin_ids))
    elif body.area_id is not None:
        q = q.where(Bin.area_id == body.area_id)
    else:
        raise HTTPException(422, "Ange area_id eller bin_ids")
    bins = list(db.scalars(q).all())
    if not bins:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Inga korgar att planera")

    points = [(b.lat, b.lng) for b in bins]
    fixed_start = None
    if body.start is not None:
        points = [(body.start.lat, body.start.lng)] + points
        fixed_start = 0

    # Vanlig def-endpoint: FastAPI kör den i en trådpool, så anropet till OSRM/Google blockerar inte servern.
    plan = plan_route(points, fixed_start, body.roundtrip, settings, provider)

    offset = 1 if fixed_start is not None else 0
    order = [bins[i - offset].id for i in plan.order if i >= offset]
    return RouteOut(
        provider=plan.provider,
        order=order,
        distance_m=plan.distance_m,
        duration_s=plan.duration_s,
        geometry=plan.geometry,
        road_geometry=plan.road_geometry,
        warnings=plan.warnings,
    )
