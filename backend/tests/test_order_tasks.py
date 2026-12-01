"""Admins tömningsordning per leg och ytuppgifter (plocka skräp / blåsa till sopmaskin)."""

from datetime import timedelta

from conftest import login
from test_api import iso, now

SQUARE = [[57.7071, 11.9680], [57.7071, 11.9690], [57.7065, 11.9690], [57.7065, 11.9680]]


def _area(client, h, name="Centrum Nord"):
    return next(a for a in client.get("/api/areas", headers=h).json() if a["name"] == name)


# ------------------------------------------------------------------ ordning
def test_admin_sets_order_and_app_gets_bins_in_that_order(client):
    admin = login(client, "admin")
    nord = _area(client, admin)
    assert nord["bin_order"] == []  # ingen ordning satt från början
    wanted = list(reversed(nord["bin_ids"]))
    r = client.put(f"/api/areas/{nord['id']}/order", json={"bin_ids": wanted}, headers=admin)
    assert r.status_code == 200, r.text
    assert r.json()["bin_order"] == wanted

    anna = login(client, "anna")
    bins = client.get(f"/api/areas/{nord['id']}/bins", headers=anna).json()
    assert [b["id"] for b in bins] == wanted
    assert [b["sort_order"] for b in bins] == list(range(1, len(wanted) + 1))
    assert _area(client, anna)["bin_order"] == wanted


def test_partial_order_puts_unordered_bins_last(client):
    admin = login(client, "admin")
    nord = _area(client, admin)
    first, second = nord["bin_ids"][-1], nord["bin_ids"][-2]
    client.put(f"/api/areas/{nord['id']}/order", json={"bin_ids": [first, second]}, headers=admin)
    bins = client.get(f"/api/areas/{nord['id']}/bins", headers=admin).json()
    assert [b["id"] for b in bins[:2]] == [first, second]
    assert all(b["sort_order"] is None for b in bins[2:])
    # En tom lista tar bort ordningen.
    client.put(f"/api/areas/{nord['id']}/order", json={"bin_ids": []}, headers=admin)
    assert _area(client, admin)["bin_order"] == []


def test_only_admin_can_set_order(client):
    anna = login(client, "anna")
    nord = _area(client, anna)
    r = client.put(f"/api/areas/{nord['id']}/order", json={"bin_ids": nord["bin_ids"]}, headers=anna)
    assert r.status_code == 403


def test_order_rejects_duplicates_and_bins_from_other_leg(client):
    admin = login(client, "admin")
    nord, syd = _area(client, admin), _area(client, admin, "Centrum Syd")
    url = f"/api/areas/{nord['id']}/order"
    assert client.put(url, json={"bin_ids": [nord["bin_ids"][0]] * 2}, headers=admin).status_code == 422
    assert client.put(url, json={"bin_ids": [syd["bin_ids"][0]]}, headers=admin).status_code == 422
    assert client.put("/api/areas/99999/order", json={"bin_ids": []}, headers=admin).status_code == 404


def test_moving_bin_to_other_leg_clears_its_place(client):
    admin = login(client, "admin")
    nord, syd = _area(client, admin), _area(client, admin, "Centrum Syd")
    client.put(f"/api/areas/{nord['id']}/order", json={"bin_ids": nord["bin_ids"]}, headers=admin)
    moved = nord["bin_ids"][0]
    b = client.patch(f"/api/bins/{moved}", json={"area_id": syd["id"]}, headers=admin).json()
    assert b["sort_order"] is None
    assert moved not in _area(client, admin)["bin_order"]


# ------------------------------------------------------------------ ytuppgifter (admin)
def _create_task(client, admin, area_id, **kw):
    body = {"area_id": area_id, "kind": "blasa", "name": "Torget", "polygon": SQUARE} | kw
    r = client.post("/api/tasks", json=body, headers=admin)
    assert r.status_code == 201, r.text
    return r.json()


def test_admin_creates_task_and_staff_sees_it_in_the_leg(client):
    admin = login(client, "admin")
    nord = _area(client, admin)
    t = _create_task(client, admin, nord["id"], note=" Innan sopmaskinen kl 7 ", sort_order=1)
    assert t["kind"] == "blasa" and t["note"] == "Innan sopmaskinen kl 7" and t["polygon"] == SQUARE
    anna = login(client, "anna")
    tasks = client.get(f"/api/areas/{nord['id']}/tasks", headers=anna).json()
    assert tasks[0]["id"] == t["id"]  # sort_order 1 kommer före demouppgiften utan plats
    assert {x["kind"] for x in tasks} == {"blasa", "plocka"}


def test_staff_cannot_manage_tasks(client):
    anna = login(client, "anna")
    nord = _area(client, anna)
    body = {"area_id": nord["id"], "kind": "plocka", "name": "x", "polygon": SQUARE}
    assert client.post("/api/tasks", json=body, headers=anna).status_code == 403
    assert client.get("/api/tasks", headers=anna).status_code == 403
    assert client.get("/api/task-completions", headers=anna).status_code == 403
    tid = client.get(f"/api/areas/{nord['id']}/tasks", headers=anna).json()[0]["id"]
    assert client.patch(f"/api/tasks/{tid}", json={"name": "y"}, headers=anna).status_code == 403
    assert client.delete(f"/api/tasks/{tid}", headers=anna).status_code == 403


def test_task_validation(client):
    admin = login(client, "admin")
    nord = _area(client, admin)
    base = {"area_id": nord["id"], "kind": "plocka", "name": "x"}
    assert client.post("/api/tasks", json=base | {"polygon": SQUARE[:2]}, headers=admin).status_code == 422
    assert client.post("/api/tasks", json=base | {"polygon": [[99, 0]] * 3}, headers=admin).status_code == 422
    assert client.post("/api/tasks", json=base | {"kind": "lasa", "polygon": SQUARE}, headers=admin).status_code == 422
    assert (
        client.post("/api/tasks", json=base | {"area_id": 99999, "polygon": SQUARE}, headers=admin).status_code == 422
    )


def test_update_and_delete_task(client):
    admin = login(client, "admin")
    nord = _area(client, admin)
    t = _create_task(client, admin, nord["id"])
    t2 = client.patch(f"/api/tasks/{t['id']}", json={"kind": "plocka", "name": "Nytt namn"}, headers=admin).json()
    assert t2["kind"] == "plocka" and t2["name"] == "Nytt namn"
    assert client.delete(f"/api/tasks/{t['id']}", headers=admin).json() == {"deleted": True, "archived": False}


def test_task_with_history_is_archived_not_deleted(client):
    admin, anna = login(client, "admin"), login(client, "anna")
    nord = _area(client, admin)
    t = _create_task(client, admin, nord["id"])
    client.post("/api/sync", json={"ops": [_done("evt-task-arch1", t["id"])]}, headers=anna)
    assert client.delete(f"/api/tasks/{t['id']}", headers=admin).json() == {"deleted": False, "archived": True}
    assert t["id"] not in [x["id"] for x in client.get(f"/api/areas/{nord['id']}/tasks", headers=anna).json()]
    log = client.get("/api/task-completions", headers=admin).json()
    assert [x["client_event_id"] for x in log] == ["evt-task-arch1"]


# ------------------------------------------------------------------ ytuppgifter (synk från appen)
def _done(ev, task_id, at=None):
    return {"id": ev, "type": "task_done", "task_id": task_id, "at": iso(at or now())}


def _undo(ev, target):
    return {"id": ev, "type": "undo_task_done", "target_id": target, "at": iso(now())}


def _first_task(client, h):
    return client.get(f"/api/areas/{_area(client, h)['id']}/tasks", headers=h).json()[0]


def test_task_done_is_idempotent_and_returned_in_sync(client):
    anna = login(client, "anna")
    t = _first_task(client, anna)
    op = _done("evt-task-dup1", t["id"])
    r1 = client.post("/api/sync", json={"ops": [op]}, headers=anna).json()
    r2 = client.post("/api/sync", json={"ops": [op]}, headers=anna).json()
    assert r1["results"][0]["ok"] and r2["results"][0]["ok"]
    assert r1["tasks"][0]["id"] == t["id"] and r1["tasks"][0]["last_done_by_name"] == "Anna Andersson"
    assert r1["bins"] == []
    admin = login(client, "admin")
    assert len(client.get("/api/task-completions", headers=admin).json()) == 1


def test_task_done_out_of_order_keeps_newest(client):
    anna = login(client, "anna")
    t = _first_task(client, anna)
    new, old = now() - timedelta(minutes=1), now() - timedelta(minutes=30)
    client.post("/api/sync", json={"ops": [_done("evt-task-new1", t["id"], new)]}, headers=anna)
    r = client.post("/api/sync", json={"ops": [_done("evt-task-old1", t["id"], old)]}, headers=anna).json()
    assert r["tasks"][0]["last_done_at"].startswith(iso(new)[:19])


def test_task_undo(client):
    anna, bertil = login(client, "anna"), login(client, "bertil")
    t = _first_task(client, anna)
    client.post("/api/sync", json={"ops": [_done("evt-task-und1", t["id"])]}, headers=anna)
    # Någon annan får inte ångra Annas uppgift.
    r = client.post("/api/sync", json={"ops": [_undo("evt-task-und2", "evt-task-und1")]}, headers=bertil).json()
    assert not r["results"][0]["ok"] and r["results"][0]["permanent"]
    r = client.post("/api/sync", json={"ops": [_undo("evt-task-und3", "evt-task-und1")]}, headers=anna).json()
    assert r["results"][0]["ok"] and r["tasks"][0]["last_done_at"] is None
    admin = login(client, "admin")
    assert client.get("/api/task-completions", headers=admin).json() == []
    log = client.get("/api/task-completions?include_undone=true", headers=admin).json()
    assert log[0]["undone_at"] is not None  # loggen är bevis: ångrat, inte raderat


def test_task_done_and_undo_in_same_batch(client):
    anna = login(client, "anna")
    t = _first_task(client, anna)
    ops = [_done("evt-task-bat1", t["id"]), _undo("evt-task-bat2", "evt-task-bat1")]
    r = client.post("/api/sync", json={"ops": ops}, headers=anna).json()
    assert all(x["ok"] for x in r["results"])
    assert r["tasks"][0]["last_done_at"] is None


def test_unknown_task_is_permanent_error(client):
    anna = login(client, "anna")
    r = client.post("/api/sync", json={"ops": [_done("evt-task-miss", 99999)]}, headers=anna).json()
    assert r["results"][0] == {
        "id": "evt-task-miss",
        "ok": False,
        "error": "Uppgift 99999 finns inte",
        "permanent": True,
    }


def test_event_id_shared_between_emptying_and_task_is_not_mixed_up(client):
    """Ett ångra letar bara i sin egen logg: undo_task_done träffar aldrig en tömning."""
    anna = login(client, "anna")
    b = client.get(f"/api/areas/{_area(client, anna)['id']}/bins", headers=anna).json()[0]
    client.post(
        "/api/sync",
        json={"ops": [{"id": "evt-mix-0001", "type": "empty", "bin_id": b["id"], "at": iso(now())}]},
        headers=anna,
    )
    r = client.post("/api/sync", json={"ops": [_undo("evt-mix-0002", "evt-mix-0001")]}, headers=anna).json()
    assert r["results"][0]["ok"] and r["bins"] == [] and r["tasks"] == []
    assert client.get(f"/api/bins/{b['id']}", headers=anna).json()["last_emptied_at"] is not None


def test_purge_log_also_purges_task_log(client, capsys):
    from app.cli import purge_log
    from app.db import SessionLocal
    from app.models import TaskCompletion

    anna = login(client, "anna")
    t = _first_task(client, anna)
    client.post("/api/sync", json={"ops": [_done("evt-task-purg", t["id"])]}, headers=anna)
    with SessionLocal() as db:
        c = db.query(TaskCompletion).filter_by(client_event_id="evt-task-purg").one()
        c.done_at = now() - timedelta(days=400)
        db.commit()
    purge_log(365, dry_run=False)
    assert "1 utförda uppgifter" in capsys.readouterr().out
    t2 = client.get(f"/api/areas/{_area(client, anna)['id']}/tasks", headers=anna).json()[0]
    assert t2["last_done_at"] is None and t2["last_done_by_name"] is None
