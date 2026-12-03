"""Ärenden: något personalen hittat ute, eller som admin vill ha åtgärdat, på en plats i ett leg.

- Personalen skapar och avslutar ärenden via /api/sync (issue_create, issue_close), så att det
  fungerar utan täckning. Bilder laddas upp separat (PUT .../photos/...) när nätet finns.
- Admin ser alla ärenden, sorterade på allvarlighetsgrad, och kan skapa, ändra, avsluta,
  öppna igen och ta bort.
- Appen hämtar ärendena i dagens leg (GET /api/areas/{id}/issues) och visar en notis för nya.
"""

from __future__ import annotations

import uuid
from datetime import timedelta

from fastapi import APIRouter, Depends, HTTPException, Query, Request, Response, status
from sqlalchemy import case, select
from sqlalchemy.orm import Session, selectinload
from starlette.concurrency import run_in_threadpool

from ..db import get_db
from ..models import Area, Issue, IssuePhoto, Staff, utcnow
from ..photos import MAX_PHOTOS_PER_ISSUE, MAX_UPLOAD_BYTES, PhotoError, delete_file, photo_path, process_and_save
from ..schemas import IssueCreate, IssueOut, IssuePhotoOut, IssueStatus, IssueUpdate, PhotoKind, Severity
from ..security import current_staff, require_admin

router = APIRouter(prefix="/api", tags=["ärenden"])

# Avslutade ärenden syns i appen så här länge, så att personalen ser att de är klara.
CLOSED_VISIBLE_IN_APP = timedelta(hours=24)

_SEVERITY_RANK = case({"hog": 0, "medel": 1, "lag": 2}, value=Issue.severity, else_=3)


def _load(q):
    return q.options(
        selectinload(Issue.area),
        selectinload(Issue.creator),
        selectinload(Issue.closer),
        selectinload(Issue.photos),
    )


def _get(db: Session, issue_id: int) -> Issue:
    issue = db.get(Issue, issue_id)
    if issue is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Ärendet finns inte")
    return issue


def _check_area(db: Session, area_id: int | None) -> None:
    if area_id is not None and db.get(Area, area_id) is None:
        raise HTTPException(422, "Leget finns inte")


@router.get("/issues", response_model=list[IssueOut])
def list_issues(
    status_: IssueStatus | None = Query(None, alias="status", description="oppen eller avslutad"),
    area_id: int | None = None,
    severity: Severity | None = None,
    limit: int = Query(500, ge=1, le=5000),
    _: Staff = Depends(require_admin),
    db: Session = Depends(get_db),
):
    """Alla ärenden (bara admin): öppna först, sedan hög → låg allvarlighetsgrad, nyast först."""
    q = _load(select(Issue)).order_by(
        (Issue.status == "avslutad"), _SEVERITY_RANK, Issue.created_at.desc(), Issue.id.desc()
    )
    if status_ is not None:
        q = q.where(Issue.status == status_)
    if area_id is not None:
        q = q.where(Issue.area_id == area_id)
    if severity is not None:
        q = q.where(Issue.severity == severity)
    return db.scalars(q.limit(limit)).all()


@router.get("/areas/{area_id}/issues", response_model=list[IssueOut])
def area_issues(area_id: int, _: Staff = Depends(current_staff), db: Session = Depends(get_db)):
    """Ärendena i ett leg, för appen: alla öppna, och de som avslutats det senaste dygnet."""
    _check_area(db, area_id)
    since = utcnow() - CLOSED_VISIBLE_IN_APP
    q = (
        _load(select(Issue))
        .where(Issue.area_id == area_id)
        .where((Issue.status == "oppen") | (Issue.closed_at >= since))
        .order_by((Issue.status == "avslutad"), _SEVERITY_RANK, Issue.created_at.desc())
        .limit(500)
    )
    return db.scalars(q).all()


@router.post("/issues", response_model=IssueOut, status_code=201)
def create_issue(body: IssueCreate, admin: Staff = Depends(require_admin), db: Session = Depends(get_db)):
    """Admin skapar ett ärende. Det syns direkt i appen hos dem som har leget (de får en notis)."""
    _check_area(db, body.area_id)
    issue = Issue(
        client_id=str(uuid.uuid4()),
        area_id=body.area_id,
        lat=body.lat,
        lng=body.lng,
        description=body.description.strip(),
        severity=body.severity,
        status="oppen",
        source="admin",
        created_by=admin.id,
        created_at=utcnow(),
    )
    db.add(issue)
    db.commit()
    db.refresh(issue)
    return issue


@router.patch("/issues/{issue_id}", response_model=IssueOut)
def update_issue(
    issue_id: int, body: IssueUpdate, admin: Staff = Depends(require_admin), db: Session = Depends(get_db)
):
    issue = _get(db, issue_id)
    data = body.model_dump(exclude_unset=True)
    if "area_id" in data:
        if data["area_id"] is None:
            raise HTTPException(422, "Ett ärende måste höra till ett leg")
        _check_area(db, data["area_id"])
        issue.area_id = data["area_id"]
    for key in ("lat", "lng", "severity"):
        if data.get(key) is not None:
            setattr(issue, key, data[key])
    if data.get("description") is not None:
        issue.description = data["description"].strip()
    new_status = data.get("status")
    if new_status == "avslutad" and issue.status != "avslutad":
        issue.status = "avslutad"
        issue.closed_at = utcnow()
        issue.closed_by = admin.id
        issue.close_note = (data.get("close_note") or "").strip()
        issue.close_event_id = None
    elif new_status == "oppen" and issue.status != "oppen":
        # Öppna igen. Ett avslut från appen som gjordes före detta räknas inte.
        issue.status = "oppen"
        issue.reopened_at = utcnow()
        issue.closed_at = None
        issue.closed_by = None
        issue.close_note = ""
        issue.close_event_id = None
    elif data.get("close_note") is not None and issue.status == "avslutad":
        issue.close_note = data["close_note"].strip()
    db.commit()
    db.refresh(issue)
    return issue


@router.delete("/issues/{issue_id}", status_code=204)
def delete_issue(issue_id: int, _: Staff = Depends(require_admin), db: Session = Depends(get_db)):
    """Tar bort ärendet och dess bilder."""
    issue = _get(db, issue_id)
    files = [p.filename for p in issue.photos]
    db.delete(issue)
    db.commit()
    for f in files:
        delete_file(f)
    return Response(status_code=204)


async def _read_body(request: Request) -> bytes:
    """Läser bilden men slutar vid gränsen, även om klienten inte skickar Content-Length."""
    declared = request.headers.get("content-length")
    if declared and declared.isdigit() and int(declared) > MAX_UPLOAD_BYTES:
        raise HTTPException(413, "Bilden är för stor (högst 6 MB)")
    chunks: list[bytes] = []
    total = 0
    async for chunk in request.stream():
        total += len(chunk)
        if total > MAX_UPLOAD_BYTES:
            raise HTTPException(413, "Bilden är för stor (högst 6 MB)")
        chunks.append(chunk)
    return b"".join(chunks)


@router.put("/issues/{issue_client_id}/photos/{photo_client_id}", response_model=IssuePhotoOut)
async def upload_photo(
    issue_client_id: str,
    photo_client_id: str,
    request: Request,
    kind: PhotoKind = Query("rapport"),
    staff: Staff = Depends(current_staff),
    db: Session = Depends(get_db),
):
    """Laddar upp en bild till ett ärende. Kroppen är själva bilden (Content-Type image/jpeg eller image/png).

    Idempotent: samma photo_client_id kan skickas flera gånger. Bara den som skapade ärendet får lägga
    till rapportbilder, och bara den som avslutade det får lägga till en avslutsbild (admin får alltid).
    """
    if not (8 <= len(issue_client_id) <= 64 and 8 <= len(photo_client_id) <= 64):
        raise HTTPException(422, "Ogiltigt id")
    issue = db.scalars(select(Issue).where(Issue.client_id == issue_client_id)).first()
    if issue is None:
        # Ärendet har inte hunnit synkas (eller är borttaget). Appen försöker igen senare.
        raise HTTPException(404, "Ärendet finns inte (än)")
    existing = db.scalars(select(IssuePhoto).where(IssuePhoto.client_id == photo_client_id)).first()
    if existing is not None:
        if existing.issue_id != issue.id or existing.staff_id != staff.id:
            raise HTTPException(409, "Bild-id används redan")
        return existing
    is_admin = staff.role == "admin"
    if kind == "rapport" and not (is_admin or issue.created_by == staff.id):
        raise HTTPException(403, "Bara den som skapade ärendet kan lägga till bilder")
    if kind == "avslut" and not (is_admin or (issue.status == "avslutad" and issue.closed_by == staff.id)):
        raise HTTPException(403, "Bara den som avslutade ärendet kan lägga till en avslutsbild")
    if len(issue.photos) >= MAX_PHOTOS_PER_ISSUE:
        raise HTTPException(409, f"Ärendet har redan {MAX_PHOTOS_PER_ISSUE} bilder")

    data = await _read_body(request)
    try:
        saved = await run_in_threadpool(process_and_save, data, request.headers.get("content-type", ""))
    except PhotoError as exc:
        raise HTTPException(exc.status, exc.msg) from None
    photo = IssuePhoto(
        client_id=photo_client_id,
        issue_id=issue.id,
        kind=kind,
        filename=saved.filename,
        size=saved.size,
        width=saved.width,
        height=saved.height,
        staff_id=staff.id,
    )
    db.add(photo)
    try:
        db.commit()
    except Exception:
        db.rollback()
        delete_file(saved.filename)
        raise
    db.refresh(photo)
    return photo


@router.get("/issues/{issue_id}/photos/{photo_id}")
def get_photo(issue_id: int, photo_id: int, _: Staff = Depends(current_staff), db: Session = Depends(get_db)):
    """Visar en bild. Kräver inloggning; bilderna är aldrig öppna länkar."""
    photo = db.get(IssuePhoto, photo_id)
    if photo is None or photo.issue_id != issue_id:
        raise HTTPException(404, "Bilden finns inte")
    try:
        data = photo_path(photo.filename).read_bytes()
    except (OSError, PhotoError):
        raise HTTPException(404, "Bilden finns inte") from None
    return Response(
        content=data,
        media_type="image/jpeg",
        headers={"Content-Security-Policy": "default-src 'none'", "Cache-Control": "private, no-store"},
    )
