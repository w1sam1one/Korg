from __future__ import annotations

from datetime import UTC, datetime
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator

Status = Literal["ok", "snart_full", "full"]
TaskKind = Literal["plocka", "blasa"]
Role = Literal["staff", "admin"]
# Ärenden: allvarlighetsgrad låg/medel/hög och status öppen/avslutad.
Severity = Literal["lag", "medel", "hog"]
IssueStatus = Literal["oppen", "avslutad"]
PhotoKind = Literal["rapport", "avslut"]


def _aware(v: datetime | None) -> datetime | None:
    if v is not None and v.tzinfo is None:
        return v.replace(tzinfo=UTC)
    return v


class ORM(BaseModel):
    model_config = ConfigDict(from_attributes=True)


# ---------- Leg (hette "läge" före version 1.3; i API:t heter det area) ----------
class AreaOut(ORM):
    id: int
    name: str
    bin_ids: list[int]
    bin_count: int
    # Admins tömningsordning (korg-id i ordning). Tom = ingen ordning satt. Ny i API 1.2.
    bin_order: list[int] = []


class AreaOrderIn(BaseModel):
    """Hela tömningsordningen för ett leg. Korgar i leget som inte finns med blir utan plats."""

    bin_ids: list[int] = Field(max_length=1000)


class AreaIn(BaseModel):
    name: str = Field(min_length=1, max_length=120)


# ---------- Korg ----------
class BinOut(ORM):
    id: int
    name: str
    lat: float
    lng: float
    area_id: int | None
    area_name: str | None
    status: Status
    sort_order: int | None = None
    status_updated_at: datetime | None
    last_emptied_at: datetime | None
    last_emptied_by: int | None
    last_emptied_by_name: str | None
    lock_method: str
    active: bool


class BinCreate(BaseModel):
    name: str = Field(min_length=1, max_length=200)
    lat: float = Field(ge=-90, le=90)
    lng: float = Field(ge=-180, le=180)
    area_id: int | None = None
    status: Status = "ok"
    lock_method: str = Field(default="nyckel", max_length=50)


class BinUpdate(BaseModel):
    name: str | None = Field(default=None, min_length=1, max_length=200)
    lat: float | None = Field(default=None, ge=-90, le=90)
    lng: float | None = Field(default=None, ge=-180, le=180)
    area_id: int | None = None
    status: Status | None = None
    lock_method: str | None = Field(default=None, max_length=50)
    active: bool | None = None


# ---------- Ytuppgift ----------
Polygon = list[list[float]]


def _check_polygon(v: Polygon | None) -> Polygon | None:
    if v is None:
        return v
    if not 3 <= len(v) <= 200:
        raise ValueError("Ytan måste ha mellan 3 och 200 punkter")
    for p in v:
        if len(p) != 2 or not (-90 <= p[0] <= 90) or not (-180 <= p[1] <= 180):
            raise ValueError("Varje punkt ska vara [lat, lng]")
    return [[float(p[0]), float(p[1])] for p in v]


class TaskOut(ORM):
    id: int
    area_id: int | None
    area_name: str | None
    kind: TaskKind
    name: str
    note: str
    polygon: Polygon
    sort_order: int | None
    last_done_at: datetime | None
    last_done_by: int | None
    last_done_by_name: str | None
    active: bool


class TaskCreate(BaseModel):
    area_id: int
    kind: TaskKind
    name: str = Field(min_length=1, max_length=200)
    note: str = Field(default="", max_length=500)
    polygon: Polygon
    sort_order: int | None = Field(default=None, ge=1, le=10000)

    @field_validator("polygon")
    @classmethod
    def check_polygon(cls, v):
        return _check_polygon(v)


class TaskUpdate(BaseModel):
    area_id: int | None = None
    kind: TaskKind | None = None
    name: str | None = Field(default=None, min_length=1, max_length=200)
    note: str | None = Field(default=None, max_length=500)
    polygon: Polygon | None = None
    sort_order: int | None = Field(default=None, ge=1, le=10000)
    active: bool | None = None

    @field_validator("polygon")
    @classmethod
    def check_polygon(cls, v):
        return _check_polygon(v)


class TaskCompletionOut(ORM):
    id: int
    client_event_id: str
    task_id: int
    task_name: str
    task_kind: str
    area_name: str | None
    staff_id: int | None
    staff_name: str | None
    done_at: datetime
    received_at: datetime
    undone_at: datetime | None


# ---------- Ärenden ----------
class IssuePhotoOut(ORM):
    id: int
    client_id: str
    kind: PhotoKind
    width: int
    height: int
    created_at: datetime


class IssueOut(ORM):
    id: int
    client_id: str
    area_id: int | None
    area_name: str | None
    lat: float
    lng: float
    description: str
    severity: Severity
    status: IssueStatus
    source: Literal["personal", "admin"]
    created_by: int | None
    created_by_name: str | None
    created_at: datetime
    received_at: datetime
    closed_at: datetime | None
    closed_by: int | None
    closed_by_name: str | None
    close_note: str
    updated_at: datetime
    photos: list[IssuePhotoOut] = []


class IssueCreate(BaseModel):
    """Admin skapar ett ärende och skickar det till dem som har leget idag."""

    area_id: int
    lat: float = Field(ge=-90, le=90)
    lng: float = Field(ge=-180, le=180)
    severity: Severity = "medel"
    description: str = Field(min_length=1, max_length=500)


class IssueUpdate(BaseModel):
    area_id: int | None = None
    lat: float | None = Field(default=None, ge=-90, le=90)
    lng: float | None = Field(default=None, ge=-180, le=180)
    severity: Severity | None = None
    description: str | None = Field(default=None, max_length=500)
    status: IssueStatus | None = None
    close_note: str | None = Field(default=None, max_length=500)


# ---------- Personal ----------
class StaffOut(ORM):
    id: int
    name: str
    username: str
    role: Role
    default_area_id: int | None
    default_area_name: str | None
    active: bool
    # Leget personen valde senast i appen (ny i API 1.3). Se current_area_today.
    current_area_id: int | None = None
    current_area_name: str | None = None
    current_area_at: datetime | None = None
    # Har personen valt leget idag (lokal tid)? Då får den admins ärenden i det leget.
    current_area_today: bool = False


class StaffCreate(BaseModel):
    name: str = Field(min_length=1, max_length=120)
    username: str = Field(pattern=r"^[a-z0-9._-]{2,40}$")
    password: str = Field(min_length=8, max_length=200)
    role: Role = "staff"
    default_area_id: int | None = None


class StaffUpdate(BaseModel):
    name: str | None = Field(default=None, min_length=1, max_length=120)
    password: str | None = Field(default=None, min_length=8, max_length=200)
    role: Role | None = None
    default_area_id: int | None = None
    active: bool | None = None


# ---------- Inloggning ----------
class LoginIn(BaseModel):
    username: str = Field(min_length=1, max_length=40)
    password: str = Field(min_length=1, max_length=200)


class TokenOut(BaseModel):
    access_token: str
    token_type: str = "bearer"  # noqa: S105 – inte ett lösenord
    expires_at: datetime
    staff: StaffOut


# ---------- Tömning / synk ----------
class EmptyingOut(ORM):
    id: int
    client_event_id: str
    bin_id: int
    bin_name: str
    area_name: str | None
    staff_id: int | None
    staff_name: str | None
    emptied_at: datetime
    received_at: datetime
    undone_at: datetime | None


class EmptyingIn(BaseModel):
    client_event_id: str = Field(min_length=8, max_length=64)
    bin_id: int
    emptied_at: datetime

    @field_validator("emptied_at")
    @classmethod
    def make_aware(cls, v):
        return _aware(v)


class SyncOp(BaseModel):
    """En köad händelse från appen. id = klientens UUID (idempotensnyckel)."""

    id: str = Field(min_length=8, max_length=64)
    type: Literal[
        "empty",
        "undo_empty",
        "status",
        "task_done",
        "undo_task_done",
        # Nya i API 1.3:
        "issue_create",  # nytt ärende (id = ärendets klient-UUID)
        "issue_close",  # avsluta ärende (target_id = ärendets klient-UUID)
        "area_day",  # personen har valt leget area_id idag
    ]
    at: datetime
    bin_id: int | None = None
    task_id: int | None = None
    status: Status | None = None
    target_id: str | None = Field(default=None, max_length=64)
    # För ärenden och area_day:
    area_id: int | None = None
    lat: float | None = Field(default=None, ge=-90, le=90)
    lng: float | None = Field(default=None, ge=-180, le=180)
    severity: Severity | None = None
    text: str | None = Field(default=None, max_length=500)

    @field_validator("at")
    @classmethod
    def make_aware(cls, v):
        return _aware(v)


class SyncIn(BaseModel):
    ops: list[SyncOp] = Field(max_length=500)


class SyncResult(BaseModel):
    id: str
    ok: bool
    error: str | None = None
    # permanent=True betyder att appen ska sluta försöka (t.ex. korgen finns inte).
    permanent: bool = False


class SyncOut(BaseModel):
    results: list[SyncResult]
    bins: list[BinOut]
    tasks: list[TaskOut] = []
    issues: list[IssueOut] = []


class StatusIn(BaseModel):
    status: Status
    reported_at: datetime | None = None

    @field_validator("reported_at")
    @classmethod
    def make_aware(cls, v):
        return _aware(v)


# ---------- Rutt ----------
class LatLng(BaseModel):
    lat: float = Field(ge=-90, le=90)
    lng: float = Field(ge=-180, le=180)


class RouteIn(BaseModel):
    area_id: int | None = None
    bin_ids: list[int] | None = Field(default=None, max_length=300)
    start: LatLng | None = None
    roundtrip: bool = False
    provider: Literal["osrm", "google", "local"] | None = None


class RouteOut(BaseModel):
    provider: str
    order: list[int]
    distance_m: float
    duration_s: float | None
    geometry: list[list[float]]  # [[lat, lng], ...]
    road_geometry: bool
    warnings: list[str]


# ---------- Ändringar och ögonblicksbild (ny i API 1.3) ----------
class ChangesOut(BaseModel):
    """Ändringsräknaren. Ökar när leg, korgar eller ytor ändras."""

    rev: int


class SnapshotOut(BaseModel):
    """Allt appen behöver för att arbeta offline i vilket leg som helst."""

    rev: int
    areas: list[AreaOut]
    bins: list[BinOut]
    tasks: list[TaskOut]


SyncOut.model_rebuild()
