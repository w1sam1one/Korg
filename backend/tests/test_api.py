from datetime import UTC, datetime, timedelta

from conftest import PASSWORD, login


def iso(dt: datetime) -> str:
    return dt.astimezone(UTC).isoformat()


def now() -> datetime:
    return datetime.now(UTC)


# ------------------------------------------------------------------ inloggning
def test_login_and_me(client):
    h = login(client, "anna")
    me = client.get("/api/me", headers=h).json()
    assert me["username"] == "anna"
    assert me["default_area_name"] == "Centrum Nord"
    assert me["role"] == "staff"


def test_wrong_password_and_lockout(client):
    for _ in range(8):
        r = client.post("/api/auth/login", json={"username": "bertil", "password": "fel"})
        assert r.status_code == 401
    r = client.post("/api/auth/login", json={"username": "bertil", "password": PASSWORD})
    assert r.status_code == 429


def test_requires_token(client):
    assert client.get("/api/areas").status_code == 401
    assert client.get("/api/areas", headers={"Authorization": "Bearer skrap"}).status_code == 401


def test_password_change_revokes_tokens(client):
    admin = login(client, "admin")
    anna = login(client, "anna")
    staff = client.get("/api/staff", headers=admin).json()
    anna_id = next(s["id"] for s in staff if s["username"] == "anna")
    r = client.patch(f"/api/staff/{anna_id}", json={"password": "nyttlosen456"}, headers=admin)
    assert r.status_code == 200
    assert client.get("/api/me", headers=anna).status_code == 401


# ------------------------------------------------------------------ leg och korgar
def test_areas_and_bins(client):
    h = login(client, "anna")
    areas = client.get("/api/areas", headers=h).json()
    assert {a["name"] for a in areas} == {"Centrum Nord", "Centrum Syd", "Haga/Linné"}
    nord = next(a for a in areas if a["name"] == "Centrum Nord")
    bins = client.get(f"/api/areas/{nord['id']}/bins", headers=h).json()
    assert len(bins) == nord["bin_count"] == len(nord["bin_ids"])
    assert all(b["area_id"] == nord["id"] for b in bins)
    assert {b["lock_method"] for b in bins} == {"nyckel"}


def test_staff_cannot_edit_bins(client):
    h = login(client, "anna")
    r = client.post("/api/bins", json={"name": "x", "lat": 57.7, "lng": 11.9}, headers=h)
    assert r.status_code == 403


def test_admin_crud_bin(client):
    h = login(client, "admin")
    areas = client.get("/api/areas", headers=h).json()
    syd = next(a for a in areas if a["name"] == "Centrum Syd")
    r = client.post(
        "/api/bins",
        json={"name": "Ny korg", "lat": 57.7, "lng": 11.97, "area_id": syd["id"], "lock_method": "nyckel"},
        headers=h,
    )
    assert r.status_code == 201, r.text
    b = r.json()
    # korrigera position och flytta till annat leg
    r = client.patch(f"/api/bins/{b['id']}", json={"lat": 57.701, "area_id": None}, headers=h)
    assert r.status_code == 200
    assert r.json()["lat"] == 57.701 and r.json()["area_id"] is None
    unassigned = client.get("/api/bins", params={"unassigned": True}, headers=h).json()
    assert [x["id"] for x in unassigned] == [b["id"]]
    # ogiltigt leg
    assert client.patch(f"/api/bins/{b['id']}", json={"area_id": 9999}, headers=h).status_code == 422
    # utan historik -> raderas på riktigt
    r = client.delete(f"/api/bins/{b['id']}", headers=h)
    assert r.json() == {"deleted": True, "archived": False}
    assert client.get(f"/api/bins/{b['id']}", headers=h).status_code == 404


def test_delete_bin_with_history_archives(client):
    admin = login(client, "admin")
    anna = login(client, "anna")
    bin_id = client.get("/api/bins", headers=admin).json()[0]["id"]
    client.post(
        "/api/sync",
        json={"ops": [{"id": "evt-arch-1", "type": "empty", "bin_id": bin_id, "at": iso(now())}]},
        headers=anna,
    )
    r = client.delete(f"/api/bins/{bin_id}", headers=admin)
    assert r.json() == {"deleted": False, "archived": True}
    log = client.get("/api/emptyings", params={"bin_id": bin_id}, headers=admin).json()
    assert len(log) == 1


# ------------------------------------------------------------------ synk / tömning
def _first_bin(client, h):
    areas = client.get("/api/areas", headers=h).json()
    nord = next(a for a in areas if a["name"] == "Centrum Nord")
    return client.get(f"/api/areas/{nord['id']}/bins", headers=h).json()[0]


def test_sync_empty_is_idempotent(client):
    h = login(client, "anna")
    b = _first_bin(client, h)
    op = {"id": "evt-0001-abcd", "type": "empty", "bin_id": b["id"], "at": iso(now())}
    r1 = client.post("/api/sync", json={"ops": [op]}, headers=h).json()
    r2 = client.post("/api/sync", json={"ops": [op]}, headers=h).json()
    assert r1["results"][0]["ok"] and r2["results"][0]["ok"]
    admin = login(client, "admin")
    log = client.get("/api/emptyings", params={"bin_id": b["id"]}, headers=admin).json()
    assert len(log) == 1
    assert log[0]["staff_name"] == "Anna Andersson"
    updated = r1["bins"][0]
    assert updated["last_emptied_by_name"] == "Anna Andersson"
    assert updated["status"] == "ok"


def test_out_of_order_events(client):
    h = login(client, "anna")
    b = _first_bin(client, h)
    t_late, t_early = now() - timedelta(minutes=5), now() - timedelta(minutes=30)
    ops = [
        {"id": "evt-late-0001", "type": "empty", "bin_id": b["id"], "at": iso(t_late)},
        {"id": "evt-early-001", "type": "empty", "bin_id": b["id"], "at": iso(t_early)},
        # status "full" rapporterades före den senaste tömningen -> ska inte vinna
        {
            "id": "evt-stat-0001",
            "type": "status",
            "bin_id": b["id"],
            "status": "full",
            "at": iso(t_early + timedelta(minutes=1)),
        },
    ]
    res = client.post("/api/sync", json={"ops": ops}, headers=h).json()
    assert all(r["ok"] for r in res["results"])
    got = client.get(f"/api/bins/{b['id']}", headers=h).json()
    assert datetime.fromisoformat(got["last_emptied_at"]) == t_late
    assert got["status"] == "ok"
    # en nyare statusrapport vinner
    client.post(
        "/api/sync",
        json={
            "ops": [{"id": "evt-stat-0002", "type": "status", "bin_id": b["id"], "status": "full", "at": iso(now())}]
        },
        headers=h,
    )
    assert client.get(f"/api/bins/{b['id']}", headers=h).json()["status"] == "full"


def test_future_timestamp_is_clamped(client):
    h = login(client, "anna")
    b = _first_bin(client, h)
    future = now() + timedelta(days=2)
    client.post(
        "/api/sync",
        json={"ops": [{"id": "evt-future-01", "type": "empty", "bin_id": b["id"], "at": iso(future)}]},
        headers=h,
    )
    got = client.get(f"/api/bins/{b['id']}", headers=h).json()
    assert datetime.fromisoformat(got["last_emptied_at"]) < now() + timedelta(minutes=1)


def test_undo(client):
    h = login(client, "anna")
    b = _first_bin(client, h)
    t1 = now() - timedelta(minutes=20)
    client.post(
        "/api/sync",
        json={"ops": [{"id": "evt-undo-old1", "type": "empty", "bin_id": b["id"], "at": iso(t1)}]},
        headers=h,
    )
    client.post(
        "/api/sync",
        json={"ops": [{"id": "evt-undo-new1", "type": "empty", "bin_id": b["id"], "at": iso(now())}]},
        headers=h,
    )
    r = client.post(
        "/api/sync",
        json={"ops": [{"id": "evt-undo-op01", "type": "undo_empty", "target_id": "evt-undo-new1", "at": iso(now())}]},
        headers=h,
    ).json()
    assert r["results"][0]["ok"]
    got = client.get(f"/api/bins/{b['id']}", headers=h).json()
    assert datetime.fromisoformat(got["last_emptied_at"]) == t1
    # någon annan får inte ångra Annas tömning
    bertil = login(client, "bertil")
    r = client.post(
        "/api/sync",
        json={"ops": [{"id": "evt-undo-op02", "type": "undo_empty", "target_id": "evt-undo-old1", "at": iso(now())}]},
        headers=bertil,
    ).json()
    assert not r["results"][0]["ok"] and r["results"][0]["permanent"]


def test_unknown_bin_is_permanent_error(client):
    h = login(client, "anna")
    r = client.post(
        "/api/sync",
        json={"ops": [{"id": "evt-missing1", "type": "empty", "bin_id": 99999, "at": iso(now())}]},
        headers=h,
    ).json()
    assert r["results"][0] == {"id": "evt-missing1", "ok": False, "error": "Korg 99999 finns inte", "permanent": True}


def test_history_and_csv(client):
    h = login(client, "anna")
    b = _first_bin(client, h)
    client.post(
        "/api/sync",
        json={"ops": [{"id": "evt-hist-0001", "type": "empty", "bin_id": b["id"], "at": iso(now())}]},
        headers=h,
    )
    hist = client.get("/api/me/history", headers=h).json()
    assert len(hist) == 1 and hist[0]["bin_name"] == b["name"]
    admin = login(client, "admin")
    r = client.get("/api/emptyings", params={"format": "csv"}, headers=admin)
    assert r.status_code == 200
    assert "Anna Andersson" in r.text and r.text.startswith("\ufeff")


# ------------------------------------------------------------------ rutt
def test_route_local_with_start(client):
    h = login(client, "anna")
    areas = client.get("/api/areas", headers=h).json()
    nord = next(a for a in areas if a["name"] == "Centrum Nord")
    bins = client.get(f"/api/areas/{nord['id']}/bins", headers=h).json()
    lilla_bommen = next(b for b in bins if b["name"].startswith("Lilla Bommen"))
    start = {"lat": lilla_bommen["lat"] + 0.0002, "lng": lilla_bommen["lng"]}
    r = client.post("/api/route/optimize", json={"area_id": nord["id"], "start": start}, headers=h)
    assert r.status_code == 200, r.text
    plan = r.json()
    assert plan["provider"] == "local"
    assert sorted(plan["order"]) == sorted(b["id"] for b in bins)
    assert plan["order"][0] == lilla_bommen["id"]  # närmast startpunkten först
    assert plan["geometry"][0] == [start["lat"], start["lng"]]
    assert plan["road_geometry"] is False


def test_route_falls_back_when_osrm_down(client):
    # OSRM_URL pekar på en port där inget lyssnar (se conftest.py).
    # Bara admin får välja leverantör i anropet.
    h = login(client, "admin")
    areas = client.get("/api/areas", headers=h).json()
    r = client.post("/api/route/optimize", json={"area_id": areas[0]["id"], "provider": "osrm"}, headers=h)
    plan = r.json()
    assert plan["provider"] == "local"
    assert plan["warnings"] and "fågelvägen" in plan["warnings"][0]


def test_purge_log_removes_old_entries_and_orphaned_archived_bins(client, capsys):
    from app.cli import purge_log
    from app.db import SessionLocal
    from app.models import Emptying

    admin = login(client, "admin")
    anna = login(client, "anna")
    bins = client.get("/api/bins", headers=admin).json()
    old_bin, new_bin = bins[0]["id"], bins[1]["id"]
    for ev, b in (("evt-purge-old1", old_bin), ("evt-purge-new1", new_bin)):
        client.post(
            "/api/sync", json={"ops": [{"id": ev, "type": "empty", "bin_id": b, "at": iso(now())}]}, headers=anna
        )
    client.delete(f"/api/bins/{old_bin}", headers=admin)  # arkiveras (har historik)
    with SessionLocal() as db:  # låtsas att den gamla tömningen är 400 dagar gammal
        e = db.query(Emptying).filter_by(client_event_id="evt-purge-old1").one()
        e.emptied_at = now() - timedelta(days=400)
        db.commit()
    purge_log(365, dry_run=False)
    assert "1 tömningar" in capsys.readouterr().out
    log = client.get("/api/emptyings", headers=admin).json()
    assert [x["client_event_id"] for x in log] == ["evt-purge-new1"]
    assert client.get(f"/api/bins/{old_bin}", headers=admin).status_code == 404
    # Korgar vars senaste tömning gallrats visar inte längre vem som tömde.
    with SessionLocal() as db:
        e = db.query(Emptying).filter_by(client_event_id="evt-purge-new1").one()
        e.emptied_at = now() - timedelta(days=400)
        db.commit()
    purge_log(365, dry_run=False)
    b = client.get(f"/api/bins/{new_bin}", headers=admin).json()
    assert b["last_emptied_at"] is None and b["last_emptied_by_name"] is None


def _sync(client, headers, *ops):
    r = client.post("/api/sync", json={"ops": list(ops)}, headers=headers)
    assert r.status_code == 200, r.text
    return r.json()


def test_undo_restores_fill_level(client):
    """En full korg som bockas av av misstag ska vara full igen efter ångra."""
    h = login(client, "anna")
    b = _first_bin(client, h)
    t0 = now() - timedelta(minutes=10)
    _sync(client, h, {"id": "evt-fill-stat1", "type": "status", "bin_id": b["id"], "status": "full", "at": iso(t0)})
    r = _sync(
        client, h, {"id": "evt-fill-emp01", "type": "empty", "bin_id": b["id"], "at": iso(now() - timedelta(minutes=5))}
    )
    assert r["bins"][0]["status"] == "ok"
    _sync(client, h, {"id": "evt-fill-undo1", "type": "undo_empty", "target_id": "evt-fill-emp01", "at": iso(now())})
    got = client.get(f"/api/bins/{b['id']}", headers=h).json()
    assert got["status"] == "full"
    assert datetime.fromisoformat(got["status_updated_at"]) == t0
    # samma ångra en gång till ändrar ingenting (idempotent)
    _sync(client, h, {"id": "evt-fill-undo2", "type": "undo_empty", "target_id": "evt-fill-emp01", "at": iso(now())})
    assert client.get(f"/api/bins/{b['id']}", headers=h).json()["status"] == "full"


def test_undo_keeps_newer_status_report(client):
    """Har någon rapporterat fyllnadsgrad efter tömningen gäller rapporten, även efter ångra."""
    h = login(client, "anna")
    b = _first_bin(client, h)
    t = now() - timedelta(minutes=10)
    _sync(client, h, {"id": "evt-keep-stat1", "type": "status", "bin_id": b["id"], "status": "full", "at": iso(t)})
    _sync(client, h, {"id": "evt-keep-emp01", "type": "empty", "bin_id": b["id"], "at": iso(t + timedelta(minutes=2))})
    _sync(
        client,
        h,
        {
            "id": "evt-keep-stat2",
            "type": "status",
            "bin_id": b["id"],
            "status": "snart_full",
            "at": iso(t + timedelta(minutes=4)),
        },
    )
    _sync(client, h, {"id": "evt-keep-undo1", "type": "undo_empty", "target_id": "evt-keep-emp01", "at": iso(now())})
    assert client.get(f"/api/bins/{b['id']}", headers=h).json()["status"] == "snart_full"


def test_admin_save_without_status_change_keeps_offline_report(client):
    """Admin byter namn på en korg. En rapport som personalen gjorde offline strax innan ska ändå gälla."""
    admin = login(client, "admin")
    h = login(client, "anna")
    b = _first_bin(client, h)
    other = "snart_full" if b["status"] != "snart_full" else "full"
    reported = now() - timedelta(minutes=2)
    r = client.patch(f"/api/bins/{b['id']}", json={"name": "Nytt namn", "status": b["status"]}, headers=admin)
    assert r.status_code == 200
    _sync(
        client, h, {"id": "evt-adm-stat01", "type": "status", "bin_id": b["id"], "status": other, "at": iso(reported)}
    )
    assert client.get(f"/api/bins/{b['id']}", headers=h).json()["status"] == other
    # en faktisk statusändring av admin räknas däremot som en ny rapport
    client.patch(f"/api/bins/{b['id']}", json={"status": "ok"}, headers=admin)
    _sync(
        client, h, {"id": "evt-adm-stat02", "type": "status", "bin_id": b["id"], "status": other, "at": iso(reported)}
    )
    assert client.get(f"/api/bins/{b['id']}", headers=h).json()["status"] == "ok"
