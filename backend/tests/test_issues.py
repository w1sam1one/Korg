"""Ärenden: personal skapar (offline via /api/sync) med bild och allvarlighetsgrad, admin ser alla,
sorterar, skapar egna till ett leg, och personalen avslutar med valfri bild och text."""

import io
import uuid
from datetime import timedelta

from conftest import login
from PIL import Image
from test_api import iso, now

from app.config import settings


def _area(client, h, name="Centrum Nord"):
    return next(a for a in client.get("/api/areas", headers=h).json() if a["name"] == name)


def _create_op(area_id, severity="hog", text="Trasig bänk", at=None, op_id=None):
    return {
        "id": op_id or str(uuid.uuid4()),
        "type": "issue_create",
        "at": iso(at or now()),
        "area_id": area_id,
        "lat": 57.7071,
        "lng": 11.9685,
        "severity": severity,
        "text": text,
    }


def _jpeg(size=(64, 48), exif_gps=False) -> bytes:
    im = Image.new("RGB", size, (200, 30, 30))
    buf = io.BytesIO()
    if exif_gps:
        exif = Image.Exif()
        exif[0x010F] = "Telefontillverkare"  # Make
        exif[0x8825] = {1: "N", 2: (57.0, 42.0, 0.0)}  # GPSInfo
        im.save(buf, format="JPEG", exif=exif)
    else:
        im.save(buf, format="JPEG")
    return buf.getvalue()


def _sync(client, h, ops):
    r = client.post("/api/sync", json={"ops": ops}, headers=h)
    assert r.status_code == 200, r.text
    return r.json()


# ------------------------------------------------------------------ personal skapar
def test_staff_creates_issue_via_sync_idempotent(client):
    anna = login(client, "anna")
    nord = _area(client, anna)
    op = _create_op(nord["id"])
    r1 = _sync(client, anna, [op])
    r2 = _sync(client, anna, [op])  # samma händelse igen (svaret kom aldrig fram)
    assert r1["results"][0]["ok"] and r2["results"][0]["ok"]
    assert r1["issues"][0]["client_id"] == op["id"]
    assert r1["issues"][0]["severity"] == "hog"
    assert r1["issues"][0]["source"] == "personal"
    admin = login(client, "admin")
    issues = client.get("/api/issues", headers=admin).json()
    assert len(issues) == 1
    assert issues[0]["created_by_name"] == "Anna Andersson"


def test_issue_id_cannot_be_reused_by_someone_else(client):
    anna, bertil = login(client, "anna"), login(client, "bertil")
    nord = _area(client, anna)
    op = _create_op(nord["id"])
    _sync(client, anna, [op])
    res = _sync(client, bertil, [op])["results"][0]
    assert not res["ok"] and res["permanent"]


def test_issue_create_needs_existing_area_and_position(client):
    anna = login(client, "anna")
    bad_area = _create_op(99999)
    no_pos = _create_op(_area(client, anna)["id"])
    no_pos.pop("lat")
    res = _sync(client, anna, [bad_area, no_pos])["results"]
    assert [r["ok"] for r in res] == [False, False]
    assert all(r["permanent"] for r in res)


def test_issue_create_rejects_bad_severity_and_long_text(client):
    anna = login(client, "anna")
    nord = _area(client, anna)
    op = _create_op(nord["id"], severity="akut")
    assert client.post("/api/sync", json={"ops": [op]}, headers=anna).status_code == 422
    op = _create_op(nord["id"], text="x" * 501)
    assert client.post("/api/sync", json={"ops": [op]}, headers=anna).status_code == 422


# ------------------------------------------------------------------ admin
def test_admin_list_sorted_by_severity_and_open_first(client):
    anna, admin = login(client, "anna"), login(client, "admin")
    nord = _area(client, anna)
    ops = [_create_op(nord["id"], severity=s, text=s) for s in ("lag", "hog", "medel", "hog")]
    _sync(client, anna, ops)
    lst = client.get("/api/issues", headers=admin).json()
    assert [i["severity"] for i in lst] == ["hog", "hog", "medel", "lag"]
    # Ett avslutat ärende hamnar sist även om det är allvarligt.
    first = lst[0]
    r = client.patch(f"/api/issues/{first['id']}", json={"status": "avslutad", "close_note": "Fixat"}, headers=admin)
    assert r.status_code == 200 and r.json()["closed_by_name"]
    lst = client.get("/api/issues", headers=admin).json()
    assert lst[-1]["id"] == first["id"]
    # Filter
    assert len(client.get("/api/issues?status=oppen", headers=admin).json()) == 3
    assert len(client.get("/api/issues?severity=lag", headers=admin).json()) == 1


def test_staff_cannot_use_admin_issue_endpoints(client):
    anna = login(client, "anna")
    nord = _area(client, anna)
    assert client.get("/api/issues", headers=anna).status_code == 403
    body = {"area_id": nord["id"], "lat": 57.7, "lng": 11.96, "description": "x"}
    assert client.post("/api/issues", json=body, headers=anna).status_code == 403
    assert client.patch("/api/issues/1", json={"status": "avslutad"}, headers=anna).status_code == 403
    assert client.delete("/api/issues/1", headers=anna).status_code == 403
    assert client.get("/api/issues").status_code == 401


def test_admin_issue_reaches_staff_in_that_area(client):
    admin, anna = login(client, "admin"), login(client, "anna")
    nord, syd = _area(client, admin), _area(client, admin, "Centrum Syd")
    body = {
        "area_id": nord["id"],
        "lat": 57.7,
        "lng": 11.96,
        "severity": "hog",
        "description": "Glas vid busshållplatsen",
    }
    r = client.post("/api/issues", json=body, headers=admin)
    assert r.status_code == 201, r.text
    assert r.json()["source"] == "admin"
    in_nord = client.get(f"/api/areas/{nord['id']}/issues", headers=anna).json()
    assert [i["description"] for i in in_nord] == ["Glas vid busshållplatsen"]
    assert client.get(f"/api/areas/{syd['id']}/issues", headers=anna).json() == []
    assert client.post("/api/issues", json={**body, "description": ""}, headers=admin).status_code == 422
    assert client.post("/api/issues", json={**body, "area_id": 99999}, headers=admin).status_code == 422


def test_area_day_tells_admin_who_has_the_area_today(client):
    admin, anna = login(client, "admin"), login(client, "anna")
    nord, syd = _area(client, admin), _area(client, admin, "Centrum Syd")
    later = now()
    earlier = later - timedelta(minutes=10)
    # Fel ordning: det senaste valet (syd) gäller ändå.
    ops = [
        {"id": str(uuid.uuid4()), "type": "area_day", "at": iso(later), "area_id": syd["id"]},
        {"id": str(uuid.uuid4()), "type": "area_day", "at": iso(earlier), "area_id": nord["id"]},
    ]
    assert all(r["ok"] for r in _sync(client, anna, ops)["results"])
    staff = {s["username"]: s for s in client.get("/api/staff", headers=admin).json()}
    assert staff["anna"]["current_area_id"] == syd["id"]
    assert staff["anna"]["current_area_today"] is True
    assert staff["bertil"]["current_area_today"] is False


# ------------------------------------------------------------------ avsluta
def test_staff_closes_issue_idempotent_and_keeps_first_close(client):
    anna, bertil, admin = login(client, "anna"), login(client, "bertil"), login(client, "admin")
    nord = _area(client, anna)
    create = _create_op(nord["id"])
    _sync(client, anna, [create])
    close = {
        "id": str(uuid.uuid4()),
        "type": "issue_close",
        "at": iso(now()),
        "target_id": create["id"],
        "text": "Klart",
    }
    r1 = _sync(client, bertil, [close])
    r2 = _sync(client, bertil, [close])
    assert r1["results"][0]["ok"] and r2["results"][0]["ok"]
    assert r1["issues"][0]["status"] == "avslutad"
    # Ett andra avslut från någon annan ändrar inte vem som avslutade.
    other = {**close, "id": str(uuid.uuid4()), "text": "Också klart"}
    _sync(client, anna, [other])
    issue = client.get("/api/issues", headers=admin).json()[0]
    assert issue["close_note"] == "Klart"
    assert issue["closed_by_name"] == "Bertil Berg"


def test_create_and_close_in_same_sync(client):
    anna = login(client, "anna")
    nord = _area(client, anna)
    create = _create_op(nord["id"])
    close = {"id": str(uuid.uuid4()), "type": "issue_close", "at": iso(now()), "target_id": create["id"]}
    res = _sync(client, anna, [create, close])
    assert [r["ok"] for r in res["results"]] == [True, True]
    assert res["issues"][0]["status"] == "avslutad"


def test_close_made_before_admin_reopened_does_not_count(client):
    anna, admin = login(client, "anna"), login(client, "admin")
    nord = _area(client, anna)
    create = _create_op(nord["id"], at=now() - timedelta(hours=2))
    _sync(client, anna, [create])
    issue = client.get("/api/issues", headers=admin).json()[0]
    client.patch(f"/api/issues/{issue['id']}", json={"status": "avslutad"}, headers=admin)
    client.patch(f"/api/issues/{issue['id']}", json={"status": "oppen"}, headers=admin)
    # Ett avslut som gjordes offline för en timme sedan kommer fram först nu.
    late = {
        "id": str(uuid.uuid4()),
        "type": "issue_close",
        "at": iso(now() - timedelta(hours=1)),
        "target_id": create["id"],
    }
    assert _sync(client, anna, [late])["results"][0]["ok"]
    assert client.get("/api/issues", headers=admin).json()[0]["status"] == "oppen"


def test_close_unknown_issue_is_permanent_error(client):
    anna = login(client, "anna")
    close = {"id": str(uuid.uuid4()), "type": "issue_close", "at": iso(now()), "target_id": str(uuid.uuid4())}
    res = _sync(client, anna, [close])["results"][0]
    assert not res["ok"] and res["permanent"]


def test_closed_issue_visible_in_app_for_a_day(client):
    anna, admin = login(client, "anna"), login(client, "admin")
    nord = _area(client, anna)
    create = _create_op(nord["id"])
    _sync(client, anna, [create])
    close = {"id": str(uuid.uuid4()), "type": "issue_close", "at": iso(now()), "target_id": create["id"]}
    _sync(client, anna, [close])
    assert len(client.get(f"/api/areas/{nord['id']}/issues", headers=anna).json()) == 1
    from app.db import SessionLocal
    from app.models import Issue

    with SessionLocal() as db:
        i = db.query(Issue).one()
        i.closed_at = now() - timedelta(hours=25)
        db.commit()
    assert client.get(f"/api/areas/{nord['id']}/issues", headers=anna).json() == []
    assert len(client.get("/api/issues", headers=admin).json()) == 1


# ------------------------------------------------------------------ bilder
def _upload(client, h, issue_cid, data, ctype="image/jpeg", kind="rapport", photo_cid=None):
    pid = photo_cid or str(uuid.uuid4())
    return client.put(
        f"/api/issues/{issue_cid}/photos/{pid}?kind={kind}", content=data, headers={**h, "Content-Type": ctype}
    )


def test_photo_upload_strips_metadata_and_is_idempotent(client):
    anna, admin = login(client, "anna"), login(client, "admin")
    nord = _area(client, anna)
    create = _create_op(nord["id"])
    _sync(client, anna, [create])
    pid = str(uuid.uuid4())
    original = _jpeg((3000, 2000), exif_gps=True)
    assert Image.open(io.BytesIO(original)).getexif().get(0x8825) is not None
    r1 = _upload(client, anna, create["id"], original, photo_cid=pid)
    r2 = _upload(client, anna, create["id"], original, photo_cid=pid)
    assert r1.status_code == 200, r1.text
    assert r1.json()["id"] == r2.json()["id"]
    assert max(r1.json()["width"], r1.json()["height"]) == 2048  # förminskad
    issue = client.get("/api/issues", headers=admin).json()[0]
    assert len(issue["photos"]) == 1
    img = client.get(f"/api/issues/{issue['id']}/photos/{issue['photos'][0]['id']}", headers=anna)
    assert img.status_code == 200
    assert img.headers["content-type"] == "image/jpeg"
    assert "no-store" in img.headers["cache-control"]
    saved = Image.open(io.BytesIO(img.content))
    assert len(saved.getexif()) == 0  # ingen GPS, ingen telefonmodell
    # Utan inloggning: ingen bild.
    assert client.get(f"/api/issues/{issue['id']}/photos/{issue['photos'][0]['id']}").status_code == 401


def test_photo_rejects_fake_and_wrong_type_and_too_big(client):
    anna = login(client, "anna")
    nord = _area(client, anna)
    create = _create_op(nord["id"])
    _sync(client, anna, [create])
    cid = create["id"]
    assert _upload(client, anna, cid, b"<script>alert(1)</script>").status_code == 422
    assert _upload(client, anna, cid, _jpeg(), ctype="image/gif").status_code == 415
    assert _upload(client, anna, cid, _jpeg(), ctype="text/html").status_code == 415
    png = io.BytesIO()
    Image.new("RGB", (10, 10)).save(png, format="PNG")
    assert _upload(client, anna, cid, png.getvalue(), ctype="image/jpeg").status_code == 415  # typen ljuger
    assert _upload(client, anna, cid, png.getvalue(), ctype="image/png").status_code == 200
    assert _upload(client, anna, cid, b"\xff\xd8" + b"0" * (6 * 1024 * 1024 + 1)).status_code == 413
    # Bara den godkända bilden sparades som fil.
    from app.db import SessionLocal
    from app.models import IssuePhoto

    with SessionLocal() as db:
        assert db.query(IssuePhoto).count() == 1


def test_photo_permissions(client):
    anna, bertil, admin = login(client, "anna"), login(client, "bertil"), login(client, "admin")
    nord = _area(client, anna)
    create = _create_op(nord["id"])
    _sync(client, anna, [create])
    cid = create["id"]
    assert _upload(client, bertil, cid, _jpeg()).status_code == 403  # inte hans ärende
    assert _upload(client, anna, cid, _jpeg(), kind="avslut").status_code == 403  # inte avslutat
    assert _upload(client, admin, cid, _jpeg()).status_code == 200
    assert _upload(client, anna, str(uuid.uuid4()), _jpeg()).status_code == 404  # ärendet finns inte än
    close = {"id": str(uuid.uuid4()), "type": "issue_close", "at": iso(now()), "target_id": cid}
    _sync(client, bertil, [close])
    assert _upload(client, bertil, cid, _jpeg(), kind="avslut").status_code == 200
    assert _upload(client, anna, cid, _jpeg(), kind="avslut").status_code == 403


def test_photo_limit_per_issue(client):
    anna = login(client, "anna")
    nord = _area(client, anna)
    create = _create_op(nord["id"])
    _sync(client, anna, [create])
    for _ in range(6):
        assert _upload(client, anna, create["id"], _jpeg()).status_code == 200
    assert _upload(client, anna, create["id"], _jpeg()).status_code == 409


def test_delete_issue_removes_photo_files(client):
    anna, admin = login(client, "anna"), login(client, "admin")
    nord = _area(client, anna)
    create = _create_op(nord["id"])
    _sync(client, anna, [create])
    _upload(client, anna, create["id"], _jpeg())
    from app.db import SessionLocal
    from app.models import IssuePhoto

    with SessionLocal() as db:
        filename = db.query(IssuePhoto).one().filename
    path = settings.data_dir / "issue_photos" / filename
    assert path.exists()
    issue = client.get("/api/issues", headers=admin).json()[0]
    assert client.delete(f"/api/issues/{issue['id']}", headers=admin).status_code == 204
    assert not path.exists()
    assert client.get("/api/issues", headers=admin).json() == []


def test_purge_log_removes_old_closed_issues_and_photos(client, capsys):
    from app.cli import purge_log
    from app.db import SessionLocal
    from app.models import Issue, IssuePhoto

    anna = login(client, "anna")
    nord = _area(client, anna)
    old, still_open = _create_op(nord["id"]), _create_op(nord["id"])
    _sync(client, anna, [old, still_open])
    _upload(client, anna, old["id"], _jpeg())
    close = {"id": str(uuid.uuid4()), "type": "issue_close", "at": iso(now()), "target_id": old["id"]}
    _sync(client, anna, [close])
    with SessionLocal() as db:
        i = db.query(Issue).filter_by(client_id=old["id"]).one()
        i.closed_at = now() - timedelta(days=400)
        i.created_at = now() - timedelta(days=401)
        filename = db.query(IssuePhoto).one().filename
        o = db.query(Issue).filter_by(client_id=still_open["id"]).one()
        o.created_at = now() - timedelta(days=400)  # öppna ärenden gallras inte
        db.commit()
    path = settings.data_dir / "issue_photos" / filename
    assert path.exists()
    purge_log(365, dry_run=False)
    assert "1 avslutade ärenden" in capsys.readouterr().out
    assert not path.exists()
    with SessionLocal() as db:
        assert [i.client_id for i in db.query(Issue).all()] == [still_open["id"]]
