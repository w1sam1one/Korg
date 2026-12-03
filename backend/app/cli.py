"""Kommandon för drift.

  python -m app.cli create-admin --username kim --name "Kim Karlsson"
  python -m app.cli seed-demo
  python -m app.cli import-csv korgar.csv
  python -m app.cli purge-log --older-than-days 365   # gallring (GDPR)

CSV-format (semikolon, rubrikrad):  namn;lat;lng;leg;lås
Leget skapas om det inte finns. Den gamla kolumnrubriken "läge" fungerar också.
Kolumnen lås är valfri (standard "nyckel").
"""

from __future__ import annotations

import argparse
import csv
import getpass
import sys
from datetime import timedelta

from sqlalchemy import delete, func, select

from .db import SessionLocal
from .migrate import upgrade_database
from .models import Area, AreaTask, Bin, Emptying, Issue, Staff, TaskCompletion, utcnow
from .photos import delete_file
from .security import hash_password
from .seed import seed_demo
from .services import recompute_last_done, recompute_last_emptied


def create_admin(username: str, name: str) -> None:
    pw = getpass.getpass("Lösenord (minst 8 tecken): ")
    if len(pw) < 8 or pw != getpass.getpass("Upprepa: "):
        sys.exit("Lösenorden matchar inte eller är för korta.")
    with SessionLocal() as db:
        if db.scalars(select(Staff).where(Staff.username == username)).first():
            sys.exit("Användarnamnet finns redan.")
        db.add(Staff(name=name, username=username, role="admin", password_hash=hash_password(pw)))
        db.commit()
    print(f"Admin {username} skapad.")


def import_csv(path: str) -> None:
    created = 0
    with SessionLocal() as db, open(path, newline="", encoding="utf-8-sig") as f:
        areas = {a.name: a for a in db.scalars(select(Area)).all()}
        for row in csv.DictReader(f, delimiter=";"):
            area_name = (row.get("leg") or row.get("läge") or row.get("lage") or "").strip()
            area = None
            if area_name:
                area = areas.get(area_name)
                if area is None:
                    area = Area(name=area_name)
                    db.add(area)
                    db.flush()
                    areas[area_name] = area
            db.add(
                Bin(
                    name=row["namn"].strip(),
                    lat=float(row["lat"].replace(",", ".")),
                    lng=float(row["lng"].replace(",", ".")),
                    area_id=area.id if area else None,
                    lock_method=(row.get("lås") or row.get("las") or "nyckel").strip() or "nyckel",
                )
            )
            created += 1
        db.commit()
    print(f"{created} korgar importerade.")


def purge_log(days: int, dry_run: bool) -> None:
    """Gallrar tömningsloggen, loggen för ytuppgifter och avslutade ärenden med bilder.

    Loggen visar vem som gjort vad och när, och bilder kan visa personer – det är
    personuppgifter och ska inte sparas längre än verksamheten behöver."""
    if days < 30:
        sys.exit("Ange minst 30 dagar.")
    cutoff = utcnow() - timedelta(days=days)
    with SessionLocal() as db:
        q = select(func.count()).select_from(Emptying).where(Emptying.emptied_at < cutoff)
        n = db.scalar(q) or 0
        nt = db.scalar(select(func.count()).select_from(TaskCompletion).where(TaskCompletion.done_at < cutoff)) or 0
        # Avslutade ärenden med bilder. Bilder kan visa personer eller registreringsskyltar.
        old_issues = db.scalars(select(Issue).where(Issue.status == "avslutad", Issue.closed_at < cutoff)).all()
        ni = len(old_issues)
        if dry_run:
            print(
                f"{n} tömningar, {nt} utförda uppgifter och {ni} avslutade ärenden är äldre än {days} dagar "
                "(inget raderat, --dry-run)."
            )
            return
        files = [p.filename for i in old_issues for p in i.photos]
        for i in old_issues:
            db.delete(i)
        affected = set(db.scalars(select(Emptying.bin_id).where(Emptying.emptied_at < cutoff).distinct()).all())
        db.execute(delete(Emptying).where(Emptying.emptied_at < cutoff))
        # Korgarnas "senast tömd av" räknas om, så att gallrade uppgifter inte ligger kvar där.
        for b in db.scalars(select(Bin).where(Bin.id.in_(affected))).all():
            recompute_last_emptied(db, b)
        # Arkiverade korgar utan kvarvarande historik kan nu tas bort helt.
        orphans = db.scalars(
            select(Bin).where(Bin.active.is_(False), ~Bin.id.in_(select(Emptying.bin_id).distinct()))
        ).all()
        for b in orphans:
            db.delete(b)
        # Samma sak för ytuppgifterna.
        affected_tasks = set(
            db.scalars(select(TaskCompletion.task_id).where(TaskCompletion.done_at < cutoff).distinct()).all()
        )
        db.execute(delete(TaskCompletion).where(TaskCompletion.done_at < cutoff))
        for t in db.scalars(select(AreaTask).where(AreaTask.id.in_(affected_tasks))).all():
            recompute_last_done(db, t)
        task_orphans = db.scalars(
            select(AreaTask).where(
                AreaTask.active.is_(False), ~AreaTask.id.in_(select(TaskCompletion.task_id).distinct())
            )
        ).all()
        for t in task_orphans:
            db.delete(t)
        db.commit()
    for f in files:
        delete_file(f)
    print(
        f"{n} tömningar, {nt} utförda uppgifter och {ni} avslutade ärenden (med bilder) "
        f"äldre än {days} dagar raderade, "
        f"{len(orphans)} arkiverade korgar och {len(task_orphans)} arkiverade uppgifter borttagna."
    )


def main() -> None:
    upgrade_database()
    p = argparse.ArgumentParser(prog="python -m app.cli")
    sub = p.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("create-admin")
    a.add_argument("--username", required=True)
    a.add_argument("--name", required=True)
    sub.add_parser("seed-demo")
    i = sub.add_parser("import-csv")
    i.add_argument("path")
    g = sub.add_parser("purge-log", help="radera tömningar, utförda uppgifter och avslutade ärenden äldre än N dagar")
    g.add_argument("--older-than-days", type=int, required=True)
    g.add_argument("--dry-run", action="store_true")
    args = p.parse_args()

    if args.cmd == "create-admin":
        create_admin(args.username.lower(), args.name)
    elif args.cmd == "seed-demo":
        with SessionLocal() as db:
            creds = seed_demo(db)
        if creds is None:
            print("Databasen har redan personal – hoppar över demodata.")
        else:
            for u, pw in creds.items():
                print(f"  {u:10s} {pw}")
    elif args.cmd == "import-csv":
        import_csv(args.path)
    elif args.cmd == "purge-log":
        purge_log(args.older_than_days, args.dry_run)


if __name__ == "__main__":
    main()
