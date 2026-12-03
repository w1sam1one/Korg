"""Datamodell: Korg (Bin), Leg (Area), Personal (Staff), tömningslogg (Emptying),
ytuppgifter (AreaTask) med logg (TaskCompletion) och ärenden (Issue) med bilder (IssuePhoto)."""

from __future__ import annotations

from datetime import UTC, datetime
from zoneinfo import ZoneInfo

from sqlalchemy import JSON, Boolean, DateTime, Float, ForeignKey, Integer, String, TypeDecorator
from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column, relationship


def utcnow() -> datetime:
    return datetime.now(UTC)


class UTCDateTime(TypeDecorator):
    """Lagrar alltid UTC utan tidszon och returnerar tidszonsmedvetna datum.

    Fungerar likadant i SQLite och Postgres, så jämförelser blir korrekta.
    """

    impl = DateTime
    cache_ok = True

    def process_bind_param(self, value, dialect):
        if value is None:
            return None
        if value.tzinfo is None:
            value = value.replace(tzinfo=UTC)
        return value.astimezone(UTC).replace(tzinfo=None)

    def process_result_value(self, value, dialect):
        if value is None:
            return None
        return value.replace(tzinfo=UTC)


class Base(DeclarativeBase):
    pass


BIN_STATUSES = ("ok", "snart_full", "full")
# Typer av ytuppgifter: plocka skräp för hand, eller blåsa skräpet till en sopmaskin.
TASK_KINDS = ("plocka", "blasa")
# Ärendens allvarlighetsgrad och status.
ISSUE_SEVERITIES = ("lag", "medel", "hog")
ISSUE_STATUSES = ("oppen", "avslutad")


class Area(Base):
    """Leg – ett arbetsområde med en grupp korgar (hette "läge" före version 1.3)."""

    __tablename__ = "areas"

    id: Mapped[int] = mapped_column(primary_key=True)
    name: Mapped[str] = mapped_column(String(120), unique=True)

    bins: Mapped[list[Bin]] = relationship(back_populates="area")

    @property
    def bin_ids(self) -> list[int]:
        return sorted(b.id for b in self.bins if b.active)

    @property
    def bin_order(self) -> list[int]:
        """Admins tömningsordning (korg-id i ordning). Tom lista = ingen ordning satt."""
        ordered = [b for b in self.bins if b.active and b.sort_order is not None]
        return [b.id for b in sorted(ordered, key=lambda b: (b.sort_order, b.id))]

    @property
    def bin_count(self) -> int:
        return len(self.bin_ids)


class Staff(Base):
    __tablename__ = "staff"

    id: Mapped[int] = mapped_column(primary_key=True)
    name: Mapped[str] = mapped_column(String(120))
    username: Mapped[str] = mapped_column(String(40), unique=True, index=True)
    password_hash: Mapped[str] = mapped_column(String(255))
    role: Mapped[str] = mapped_column(String(10), default="staff")  # staff | admin
    default_area_id: Mapped[int | None] = mapped_column(ForeignKey("areas.id", ondelete="SET NULL"), nullable=True)
    active: Mapped[bool] = mapped_column(Boolean, default=True)
    # Ökas vid lösenordsbyte/inaktivering så att gamla token slutar gälla.
    token_version: Mapped[int] = mapped_column(Integer, default=0)
    # Leget som personen senast valde i appen, och när. Används för att skicka admins
    # ärenden till dem som har leget idag. Rapporteras av appen (sync-händelsen area_day).
    current_area_id: Mapped[int | None] = mapped_column(
        ForeignKey("areas.id", ondelete="SET NULL"), nullable=True, index=True
    )
    current_area_at: Mapped[datetime | None] = mapped_column(UTCDateTime, nullable=True)

    default_area: Mapped[Area | None] = relationship(foreign_keys=[default_area_id])
    current_area: Mapped[Area | None] = relationship(foreign_keys=[current_area_id])

    @property
    def default_area_name(self) -> str | None:
        return self.default_area.name if self.default_area else None

    @property
    def current_area_name(self) -> str | None:
        return self.current_area.name if self.current_area else None

    @property
    def current_area_today(self) -> bool:
        """Valde personen leget idag (lokal tid)? Bara då skickas admins ärenden dit."""
        if self.current_area_id is None or self.current_area_at is None:
            return False
        from .config import settings  # sen import: config läser miljön vid start

        tz = ZoneInfo(settings.timezone)
        return self.current_area_at.astimezone(tz).date() == utcnow().astimezone(tz).date()


class Bin(Base):
    """Korg – en papperskorg på en fast plats."""

    __tablename__ = "bins"

    id: Mapped[int] = mapped_column(primary_key=True)
    name: Mapped[str] = mapped_column(String(200))  # namn/plats
    lat: Mapped[float] = mapped_column(Float)
    lng: Mapped[float] = mapped_column(Float)
    area_id: Mapped[int | None] = mapped_column(ForeignKey("areas.id", ondelete="SET NULL"), nullable=True, index=True)
    status: Mapped[str] = mapped_column(String(20), default="ok")
    # Plats i admins tömningsordning inom leget (1, 2, 3 …). None = ingen plats satt.
    sort_order: Mapped[int | None] = mapped_column(Integer, nullable=True)
    status_updated_at: Mapped[datetime | None] = mapped_column(UTCDateTime, nullable=True)
    last_emptied_at: Mapped[datetime | None] = mapped_column(UTCDateTime, nullable=True)
    last_emptied_by: Mapped[int | None] = mapped_column(ForeignKey("staff.id", ondelete="SET NULL"), nullable=True)
    # Löst fält för framtida RFID-koppling. Ingen låslogik byggs i denna fas.
    lock_method: Mapped[str] = mapped_column(String(50), default="nyckel")
    active: Mapped[bool] = mapped_column(Boolean, default=True)
    created_at: Mapped[datetime] = mapped_column(UTCDateTime, default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(UTCDateTime, default=utcnow, onupdate=utcnow)

    area: Mapped[Area | None] = relationship(back_populates="bins")
    emptied_by_staff: Mapped[Staff | None] = relationship()

    @property
    def area_name(self) -> str | None:
        return self.area.name if self.area else None

    @property
    def last_emptied_by_name(self) -> str | None:
        return self.emptied_by_staff.name if self.emptied_by_staff else None


class Emptying(Base):
    """Tömningslogg. client_event_id gör att offline-köade händelser kan skickas om utan dubbletter."""

    __tablename__ = "emptyings"

    id: Mapped[int] = mapped_column(primary_key=True)
    client_event_id: Mapped[str] = mapped_column(String(64), unique=True, index=True)
    bin_id: Mapped[int] = mapped_column(ForeignKey("bins.id", ondelete="CASCADE"), index=True)
    staff_id: Mapped[int | None] = mapped_column(ForeignKey("staff.id", ondelete="SET NULL"), nullable=True, index=True)
    emptied_at: Mapped[datetime] = mapped_column(UTCDateTime, index=True)  # när det hände ute
    received_at: Mapped[datetime] = mapped_column(UTCDateTime, default=utcnow)  # när servern fick det
    undone_at: Mapped[datetime | None] = mapped_column(UTCDateTime, nullable=True)
    # Korgens fyllnadsgrad precis före tömningen, om tömningen ändrade den till "ok".
    # Används för att ställa tillbaka fyllnadsgraden när tömningen ångras.
    prev_status: Mapped[str | None] = mapped_column(String(20), nullable=True)
    prev_status_updated_at: Mapped[datetime | None] = mapped_column(UTCDateTime, nullable=True)

    bin: Mapped[Bin] = relationship()
    staff: Mapped[Staff | None] = relationship()

    @property
    def bin_name(self) -> str:
        return self.bin.name if self.bin else ""

    @property
    def area_name(self) -> str | None:
        return self.bin.area_name if self.bin else None

    @property
    def staff_name(self) -> str | None:
        return self.staff.name if self.staff else None


class AreaTask(Base):
    """Ytuppgift – en yta i ett leg där personalen ska plocka skräp eller blåsa skräp till en sopmaskin."""

    __tablename__ = "area_tasks"

    id: Mapped[int] = mapped_column(primary_key=True)
    area_id: Mapped[int | None] = mapped_column(ForeignKey("areas.id", ondelete="SET NULL"), nullable=True, index=True)
    kind: Mapped[str] = mapped_column(String(20), default="plocka")  # plocka | blasa
    name: Mapped[str] = mapped_column(String(200))
    note: Mapped[str] = mapped_column(String(500), default="")
    # Ytan som polygon: [[lat, lng], ...] (minst 3 punkter).
    polygon: Mapped[list] = mapped_column(JSON, default=list)
    sort_order: Mapped[int | None] = mapped_column(Integer, nullable=True)
    last_done_at: Mapped[datetime | None] = mapped_column(UTCDateTime, nullable=True)
    last_done_by: Mapped[int | None] = mapped_column(ForeignKey("staff.id", ondelete="SET NULL"), nullable=True)
    active: Mapped[bool] = mapped_column(Boolean, default=True)
    created_at: Mapped[datetime] = mapped_column(UTCDateTime, default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(UTCDateTime, default=utcnow, onupdate=utcnow)

    area: Mapped[Area | None] = relationship()
    done_by_staff: Mapped[Staff | None] = relationship()

    @property
    def area_name(self) -> str | None:
        return self.area.name if self.area else None

    @property
    def last_done_by_name(self) -> str | None:
        return self.done_by_staff.name if self.done_by_staff else None


class TaskCompletion(Base):
    """Logg över utförda ytuppgifter. Fungerar som Emptying: idempotent via client_event_id, ångra sätter undone_at."""

    __tablename__ = "task_completions"

    id: Mapped[int] = mapped_column(primary_key=True)
    client_event_id: Mapped[str] = mapped_column(String(64), unique=True, index=True)
    task_id: Mapped[int] = mapped_column(ForeignKey("area_tasks.id", ondelete="CASCADE"), index=True)
    staff_id: Mapped[int | None] = mapped_column(ForeignKey("staff.id", ondelete="SET NULL"), nullable=True, index=True)
    done_at: Mapped[datetime] = mapped_column(UTCDateTime, index=True)
    received_at: Mapped[datetime] = mapped_column(UTCDateTime, default=utcnow)
    undone_at: Mapped[datetime | None] = mapped_column(UTCDateTime, nullable=True)

    task: Mapped[AreaTask] = relationship()
    staff: Mapped[Staff | None] = relationship()

    @property
    def task_name(self) -> str:
        return self.task.name if self.task else ""

    @property
    def task_kind(self) -> str:
        return self.task.kind if self.task else ""

    @property
    def area_name(self) -> str | None:
        return self.task.area_name if self.task else None

    @property
    def staff_name(self) -> str | None:
        return self.staff.name if self.staff else None


class SyncState(Base):
    """En enda rad (id 1) med en ändringsräknare. Den ökas i samma transaktion som varje
    ändring av leg, korgar eller ytor (se app/changes.py). Appen frågar efter räknaren
    och hämtar allt bara när den har ändrats."""

    __tablename__ = "sync_state"

    id: Mapped[int] = mapped_column(primary_key=True)
    rev: Mapped[int] = mapped_column(Integer, default=0)


class Issue(Base):
    """Ärende – något personalen hittat ute (eller som admin vill ha åtgärdat) på en plats i ett leg.

    Personalen skapar ärenden via /api/sync (issue_create), så att det fungerar offline.
    client_id är klientens UUID och gör det idempotent. Admin skapar via /api/issues.
    """

    __tablename__ = "issues"

    id: Mapped[int] = mapped_column(primary_key=True)
    client_id: Mapped[str] = mapped_column(String(64), unique=True, index=True)
    area_id: Mapped[int | None] = mapped_column(ForeignKey("areas.id", ondelete="SET NULL"), nullable=True, index=True)
    lat: Mapped[float] = mapped_column(Float)
    lng: Mapped[float] = mapped_column(Float)
    description: Mapped[str] = mapped_column(String(500), default="")
    severity: Mapped[str] = mapped_column(String(10), default="medel")  # lag | medel | hog
    status: Mapped[str] = mapped_column(String(10), default="oppen", index=True)  # oppen | avslutad
    source: Mapped[str] = mapped_column(String(10), default="personal")  # personal | admin
    created_by: Mapped[int | None] = mapped_column(ForeignKey("staff.id", ondelete="SET NULL"), nullable=True)
    created_at: Mapped[datetime] = mapped_column(UTCDateTime, index=True)  # när det hände ute
    received_at: Mapped[datetime] = mapped_column(UTCDateTime, default=utcnow)
    closed_at: Mapped[datetime | None] = mapped_column(UTCDateTime, nullable=True, index=True)
    closed_by: Mapped[int | None] = mapped_column(ForeignKey("staff.id", ondelete="SET NULL"), nullable=True)
    close_note: Mapped[str] = mapped_column(String(500), default="")
    # Händelse-id för avslutet, så att samma avslut kan skickas flera gånger.
    close_event_id: Mapped[str | None] = mapped_column(String(64), nullable=True)
    # När admin öppnade ärendet igen. Ett avslut som gjordes före det räknas inte.
    reopened_at: Mapped[datetime | None] = mapped_column(UTCDateTime, nullable=True)
    updated_at: Mapped[datetime] = mapped_column(UTCDateTime, default=utcnow, onupdate=utcnow)

    area: Mapped[Area | None] = relationship()
    creator: Mapped[Staff | None] = relationship(foreign_keys=[created_by])
    closer: Mapped[Staff | None] = relationship(foreign_keys=[closed_by])
    photos: Mapped[list[IssuePhoto]] = relationship(
        back_populates="issue", cascade="all, delete-orphan", order_by="IssuePhoto.id"
    )

    @property
    def area_name(self) -> str | None:
        return self.area.name if self.area else None

    @property
    def created_by_name(self) -> str | None:
        return self.creator.name if self.creator else None

    @property
    def closed_by_name(self) -> str | None:
        return self.closer.name if self.closer else None


class IssuePhoto(Base):
    """Bild till ett ärende. Själva bilden ligger som fil i DATA_DIR/issue_photos (inte i databasen).

    Servern sparar alltid om bilden som JPEG, så att metadata (t.ex. GPS och telefonmodell) försvinner.
    """

    __tablename__ = "issue_photos"

    id: Mapped[int] = mapped_column(primary_key=True)
    client_id: Mapped[str] = mapped_column(String(64), unique=True, index=True)
    issue_id: Mapped[int] = mapped_column(ForeignKey("issues.id", ondelete="CASCADE"), index=True)
    kind: Mapped[str] = mapped_column(String(10), default="rapport")  # rapport | avslut
    filename: Mapped[str] = mapped_column(String(80))
    size: Mapped[int] = mapped_column(Integer, default=0)
    width: Mapped[int] = mapped_column(Integer, default=0)
    height: Mapped[int] = mapped_column(Integer, default=0)
    staff_id: Mapped[int | None] = mapped_column(ForeignKey("staff.id", ondelete="SET NULL"), nullable=True)
    created_at: Mapped[datetime] = mapped_column(UTCDateTime, default=utcnow)

    issue: Mapped[Issue] = relationship(back_populates="photos")
