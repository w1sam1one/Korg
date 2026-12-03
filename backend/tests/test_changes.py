"""Ändringsräknaren (/api/changes) och ögonblicksbilden (/api/snapshot) för appens bakgrundsuppdatering."""

from conftest import login
from test_api import iso, now

SQUARE = [[57.7, 11.96], [57.7, 11.97], [57.71, 11.97], [57.71, 11.96]]


def _rev(client, h) -> int:
    r = client.get("/api/changes", headers=h)
    assert r.status_code == 200, r.text
    return r.json()["rev"]


def test_changes_and_snapshot_require_login(client):
    assert client.get("/api/changes").status_code == 401
    assert client.get("/api/snapshot").status_code == 401


def test_reading_does_not_change_rev(client):
    anna = login(client, "anna")
    r0 = _rev(client, anna)
    client.get("/api/areas", headers=anna)
    client.get("/api/snapshot", headers=anna)
    assert _rev(client, anna) == r0


def test_admin_changes_bump_rev(client):
    admin = login(client, "admin")
    anna = login(client, "anna")
    areas = client.get("/api/areas", headers=admin).json()
    nord = next(a for a in areas if a["name"] == "Centrum Nord")

    r0 = _rev(client, anna)
    b = client.post(
        "/api/bins", json={"name": "Ny", "lat": 57.7, "lng": 11.97, "area_id": nord["id"]}, headers=admin
    ).json()
    r1 = _rev(client, anna)
    assert r1 > r0

    client.patch(f"/api/bins/{b['id']}", json={"lat": 57.701}, headers=admin)
    r2 = _rev(client, anna)
    assert r2 > r1

    client.put(f"/api/areas/{nord['id']}/order", json={"bin_ids": [b["id"]]}, headers=admin)
    r3 = _rev(client, anna)
    assert r3 > r2

    t = client.post(
        "/api/tasks", json={"area_id": nord["id"], "kind": "plocka", "name": "Torget", "polygon": SQUARE}, headers=admin
    )
    assert t.status_code == 201, t.text
    r4 = _rev(client, anna)
    assert r4 > r3

    client.post("/api/areas", json={"name": "Nytt leg"}, headers=admin)
    r5 = _rev(client, anna)
    assert r5 > r4

    client.delete(f"/api/bins/{b['id']}", headers=admin)
    assert _rev(client, anna) > r5


def test_failed_change_does_not_bump_rev(client):
    admin = login(client, "admin")
    r0 = _rev(client, admin)
    # Samma namn som ett befintligt leg: rullas tillbaka, och räknaren med den.
    assert client.post("/api/areas", json={"name": "Centrum Nord"}, headers=admin).status_code >= 400
    assert _rev(client, admin) == r0


def test_emptying_bumps_rev_so_colleagues_see_it(client):
    anna = login(client, "anna")
    bertil = login(client, "bertil")
    nord = next(a for a in client.get("/api/areas", headers=anna).json() if a["name"] == "Centrum Nord")
    bin_id = nord["bin_ids"][0]
    r0 = _rev(client, bertil)
    res = client.post(
        "/api/sync",
        json={"ops": [{"id": "evt-rev-0001-abcd", "type": "empty", "bin_id": bin_id, "at": iso(now())}]},
        headers=anna,
    )
    assert res.status_code == 200
    r1 = _rev(client, bertil)
    assert r1 > r0
    # Samma händelse igen (dubblett) ändrar ingenting.
    client.post(
        "/api/sync",
        json={"ops": [{"id": "evt-rev-0001-abcd", "type": "empty", "bin_id": bin_id, "at": iso(now())}]},
        headers=anna,
    )
    assert _rev(client, bertil) == r1


def test_snapshot_has_all_legs_bins_and_tasks(client):
    anna = login(client, "anna")
    snap = client.get("/api/snapshot", headers=anna).json()
    assert snap["rev"] == _rev(client, anna)
    areas = client.get("/api/areas", headers=anna).json()
    assert [a["id"] for a in snap["areas"]] == [a["id"] for a in areas]
    for a in areas:
        per_area = client.get(f"/api/areas/{a['id']}/bins", headers=anna).json()
        assert [b["id"] for b in snap["bins"] if b["area_id"] == a["id"]] == [b["id"] for b in per_area]
        per_area_tasks = client.get(f"/api/areas/{a['id']}/tasks", headers=anna).json()
        assert [t["id"] for t in snap["tasks"] if t["area_id"] == a["id"]] == [t["id"] for t in per_area_tasks]
    assert len(snap["bins"]) > 0 and len(snap["tasks"]) >= len(areas)
