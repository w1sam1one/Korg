"""Demodata för Göteborg centrum.

OBS: Positionerna är ungefärliga exempel, inte kommunens riktiga korgar.
Flytta eller ersätt dem i admin-vyn (dra i markören) eller importera en CSV.
"""

from __future__ import annotations

import os
import secrets
from datetime import timedelta

from sqlalchemy import func, select
from sqlalchemy.orm import Session

from .models import Area, AreaTask, Bin, Staff, utcnow
from .security import hash_password

DEMO_AREAS: dict[str, list[tuple[str, float, float]]] = {
    "Centrum Nord": [
        ("Brunnsparken, vid hållplats A", 57.70700, 11.96840),
        ("Brunnsparken, vid fontänen", 57.70670, 11.96900),
        ("Gustaf Adolfs torg, norra sidan", 57.70740, 11.96660),
        ("Gustaf Adolfs torg, vid statyn", 57.70710, 11.96700),
        ("Östra Hamngatan / Södra Hamngatan", 57.70580, 11.96980),
        ("Lilla Bommen, kajen", 57.71180, 11.96680),
        ("Götaälvbron, södra fästet", 57.71120, 11.96930),
        ("Nils Ericson-terminalen, entré", 57.70980, 11.97380),
        ("Drottningtorget, mot Centralen", 57.70870, 11.97230),
        ("Stora Hamnkanalen, Västra Hamngatan", 57.70620, 11.96500),
        ("Packhusplatsen", 57.70880, 11.96350),
    ],
    "Centrum Syd": [
        ("Kungsportsplatsen, vid statyn", 57.70420, 11.96960),
        ("Kungsportsbron", 57.70360, 11.97060),
        ("Avenyn / Vasagatan", 57.70120, 11.97340),
        ("Avenyn / Kristinelundsgatan", 57.70020, 11.97460),
        ("Avenyn / Engelbrektsgatan", 57.69880, 11.97620),
        ("Götaplatsen, vid fontänen", 57.69690, 11.97960),
        ("Götaplatsen, vid trappan", 57.69660, 11.98010),
        ("Trädgårdsföreningen, entré Nya Allén", 57.70470, 11.97380),
        ("Heden, norra hörnet", 57.70250, 11.98070),
    ],
    "Haga/Linné": [
        ("Järntorget, fontänen", 57.69990, 11.95300),
        ("Järntorget, hållplatsen", 57.70020, 11.95380),
        ("Haga Nygata, västra delen", 57.69850, 11.95650),
        ("Haga Nygata, östra delen", 57.69870, 11.95850),
        ("Hagakyrkan", 57.69960, 11.96040),
        ("Skanstorget", 57.69620, 11.95940),
        ("Linnégatan / Olivedalsgatan", 57.69520, 11.95150),
        ("Linnéplatsen", 57.69290, 11.95180),
        ("Vasaplatsen", 57.70040, 11.96590),
    ],
}

# Ytuppgifter: (leg, typ, namn, instruktion, polygon). Ungefärliga ytor, bara för test.
DEMO_TASKS: list[tuple[str, str, str, str, list[list[float]]]] = [
    (
        "Centrum Nord",
        "plocka",
        "Brunnsparken, gräsytan",
        "Plocka skräp på gräset och runt bänkarna.",
        [[57.70720, 11.96800], [57.70720, 11.96930], [57.70650, 11.96930], [57.70650, 11.96800]],
    ),
    (
        "Centrum Syd",
        "blasa",
        "Kungsportsplatsen, trottoaren",
        "Blås skräpet ut mot gatan innan sopmaskinen kommer.",
        [[57.70440, 11.96920], [57.70440, 11.97010], [57.70400, 11.97010], [57.70400, 11.96920]],
    ),
    (
        "Haga/Linné",
        "plocka",
        "Järntorget, runt fontänen",
        "",
        [[57.70010, 11.95260], [57.70010, 11.95340], [57.69970, 11.95340], [57.69970, 11.95260]],
    ),
]

DEMO_STAFF = [
    ("Admin", "admin", "admin", None),
    ("Anna Andersson", "anna", "staff", "Centrum Nord"),
    ("Bertil Berg", "bertil", "staff", "Centrum Syd"),
    ("Cecilia Carlsson", "cecilia", "staff", "Haga/Linné"),
]


def seed_demo(db: Session, password: str | None = None) -> dict[str, str] | None:
    """Fyller en tom databas med demodata. Returnerar användarnamn -> lösenord."""
    if db.scalar(select(func.count()).select_from(Staff)):
        return None
    now = utcnow()
    areas: dict[str, Area] = {}
    for area_name, bins in DEMO_AREAS.items():
        a = Area(name=area_name)
        db.add(a)
        db.flush()
        areas[area_name] = a
        for i, (name, lat, lng) in enumerate(bins):
            status = "full" if i % 5 == 1 else "snart_full" if i % 4 == 2 else "ok"
            db.add(
                Bin(
                    name=name,
                    lat=lat,
                    lng=lng,
                    area_id=a.id,
                    status=status,
                    status_updated_at=now - timedelta(hours=1),
                    lock_method="nyckel",
                )
            )
    for area_name, kind, name, note, polygon in DEMO_TASKS:
        db.add(AreaTask(area_id=areas[area_name].id, kind=kind, name=name, note=note, polygon=polygon))
    creds: dict[str, str] = {}
    for name, username, role, area in DEMO_STAFF:
        pw = password or os.environ.get("DEMO_PASSWORD") or secrets.token_urlsafe(9)
        creds[username] = pw
        db.add(
            Staff(
                name=name,
                username=username,
                role=role,
                password_hash=hash_password(pw),
                default_area_id=areas[area].id if area else None,
            )
        )
    db.commit()
    return creds
