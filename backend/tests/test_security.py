"""Säkerhetstester: headers, spärrar, kostnadsskydd, bakåtdatering, CSV-injektion, versionskrav."""

import csv
import dataclasses
import io
from datetime import UTC, datetime, timedelta

from conftest import PASSWORD, login


def now_iso(delta: timedelta = timedelta()) -> str:
    return (datetime.now(UTC) + delta).isoformat()


def test_security_headers(client):
    r = client.get("/admin/")
    assert r.status_code == 200
    csp = r.headers["content-security-policy"]
    assert "script-src 'self'" in csp and "frame-ancestors 'none'" in csp
    assert "https://tile.openstreetmap.org" in csp
    assert r.headers["x-frame-options"] == "DENY"
    assert r.headers["x-content-type-options"] == "nosniff"
    api = client.get("/api/health")
    assert api.headers["cache-control"] == "no-store"
    assert "content-security-policy" not in api.headers


def test_admin_map_tiles_send_origin_as_referer(client):
    # OSM:s kartserver blockerar bilder utan Referer (403 "Access blocked").
    # Sidan har Referrer-Policy: no-referrer, så kartlagret måste själv skicka ursprunget
    # (bara värd och port, aldrig sökvägen).
    assert client.get("/admin/").headers["referrer-policy"] == "no-referrer"
    js = client.get("/admin/admin.js").text
    tile_layer = js[js.index("L.tileLayer(") :].split(".addTo(map)")[0]
    assert "referrerPolicy: 'strict-origin'" in tile_layer


def test_docs_off_by_default(client):
    assert client.get("/docs").status_code == 404
    assert client.get("/openapi.json").status_code == 404


def test_client_config_is_public_and_minimal(client):
    cfg = client.get("/api/client-config").json()
    assert set(cfg) == {"api_version", "tile_url", "min_app_version"}


def test_one_user_mistyping_does_not_lock_out_colleagues(client):
    # Alla i testet delar samma IP, precis som personal bakom kommunens NAT.
    for _ in range(8):
        client.post("/api/auth/login", json={"username": "anna", "password": "fel"})
    assert client.post("/api/auth/login", json={"username": "anna", "password": PASSWORD}).status_code == 429
    assert client.post("/api/auth/login", json={"username": "bertil", "password": PASSWORD}).status_code == 200


def test_ip_limit_stops_password_spraying(client):
    # Samma IP som provar många olika konton stoppas till slut.
    codes = [
        client.post("/api/auth/login", json={"username": f"finns-inte-{i}", "password": "x"}).status_code
        for i in range(41)
    ]
    assert codes[:40] == [401] * 40 and codes[40] == 429


def test_staff_cannot_choose_paid_route_provider(client):
    h = login(client, "anna")
    area_id = client.get("/api/areas", headers=h).json()[0]["id"]
    # Om "google" användes skulle det misslyckas (ingen nyckel) och ge en varning.
    plan = client.post("/api/route/optimize", json={"area_id": area_id, "provider": "google"}, headers=h).json()
    assert plan["provider"] == "local" and plan["warnings"] == []


def test_route_rate_limit(client):
    h = login(client, "anna")
    area_id = client.get("/api/areas", headers=h).json()[0]["id"]
    codes = [client.post("/api/route/optimize", json={"area_id": area_id}, headers=h).status_code for _ in range(11)]
    assert codes[:10] == [200] * 10 and codes[10] == 429


def test_backdated_event_rejected(client):
    h = login(client, "anna")
    bin_id = client.get("/api/bins", headers=h).json()[0]["id"]
    op = {"id": "evt-old-00001", "type": "empty", "bin_id": bin_id, "at": now_iso(-timedelta(days=8))}
    res = client.post("/api/sync", json={"ops": [op]}, headers=h).json()["results"][0]
    assert res["ok"] is False and res["permanent"] is True and "7 dygn" in res["error"]


def test_csv_formula_injection_is_neutralised(client):
    admin = login(client, "admin")
    anna = login(client, "anna")
    b = client.post(
        "/api/bins", json={"name": '=HYPERLINK("http://x")', "lat": 57.7, "lng": 11.97}, headers=admin
    ).json()
    client.post(
        "/api/sync",
        json={"ops": [{"id": "evt-csv-00001", "type": "empty", "bin_id": b["id"], "at": now_iso()}]},
        headers=anna,
    )
    text = client.get("/api/emptyings", params={"format": "csv"}, headers=admin).text
    rows = list(csv.reader(io.StringIO(text.lstrip("\ufeff")), delimiter=";"))
    names = [r[2] for r in rows[1:]]
    assert names == ['\'=HYPERLINK("http://x")']


def test_staff_token_cannot_use_admin_endpoints(client):
    h = login(client, "anna")
    assert client.get("/api/staff", headers=h).status_code == 403
    assert client.get("/api/emptyings", headers=h).status_code == 403
    assert client.post("/api/areas", json={"name": "x"}, headers=h).status_code == 403


def test_deactivated_staff_is_logged_out(client):
    admin = login(client, "admin")
    anna = login(client, "anna")
    anna_id = next(s["id"] for s in client.get("/api/staff", headers=admin).json() if s["username"] == "anna")
    client.patch(f"/api/staff/{anna_id}", json={"active": False}, headers=admin)
    assert client.get("/api/me", headers=anna).status_code == 401
    assert client.post("/api/auth/login", json={"username": "anna", "password": PASSWORD}).status_code == 401


def test_too_old_app_is_asked_to_update(client, monkeypatch):
    import app.main as main

    monkeypatch.setattr(main, "settings", dataclasses.replace(main.settings, min_app_version="1.2.0"))
    old = client.get("/api/health", headers={"X-App-Version": "1.1.9"})
    assert old.status_code == 426 and "Uppdatera" in old.json()["detail"]
    assert client.get("/api/health", headers={"X-App-Version": "1.2.0"}).status_code == 200
    # Admin-webben och andra klienter utan versionshuvud påverkas inte.
    assert client.get("/api/health").status_code == 200
