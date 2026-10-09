#!/usr/bin/env python3
"""Röktest mot en körande Korgrundan-server (lokalt, på Proxmox eller i produktion).

Kräver bara Python 3 – inga extra paket.

  python3 scripts/smoke_test.py --url http://localhost:8000 --user anna --password demo12345
  python3 scripts/smoke_test.py --url https://korgrundan.example.se --user anna --password ... --read-only

Kontrollerar att servern svarar, att säkerhetsheaders finns, att behörigheter
fungerar, att offline-synken tar emot och ångrar en tömning och att
ruttoptimeringen når OSRM. Utan --read-only skapas en tömning som direkt ångras
(den syns i loggen som ångrad).

Avslutas med kod 1 om något test misslyckas – går att köra i CI eller cron.
"""

from __future__ import annotations

import argparse
import json
import ssl
import sys
import urllib.error
import urllib.request
import uuid
from datetime import UTC, datetime
from urllib.parse import urlsplit

RESULTS: list[tuple[str, str, str]] = []


def report(level: str, name: str, detail: str = "") -> None:
    RESULTS.append((level, name, detail))
    mark = {"PASS": "✔", "WARN": "!", "FAIL": "✘"}[level]
    print(f"[{level}] {mark} {name}" + (f" – {detail}" if detail else ""))


class Client:
    def __init__(self, base: str, cafile: str | None):
        self.base = base.rstrip("/")
        self.ctx = ssl.create_default_context(cafile=cafile) if cafile else None
        self.token: str | None = None

    def request(self, method: str, path: str, body: object | None = None, token: str | None = None):
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(self.base + path, data=data, method=method)  # noqa: S310 – URL från användaren
        req.add_header("Accept", "application/json")
        if data is not None:
            req.add_header("Content-Type", "application/json")
        tok = token if token is not None else self.token
        if tok:
            req.add_header("Authorization", f"Bearer {tok}")
        try:
            with urllib.request.urlopen(req, timeout=20, context=self.ctx) as res:  # noqa: S310
                raw = res.read()
                return res.status, dict(res.headers), (json.loads(raw) if raw[:1] in (b"{", b"[") else raw)
        except urllib.error.HTTPError as e:
            raw = e.read()
            try:
                payload = json.loads(raw)
            except ValueError:
                payload = raw
            return e.code, dict(e.headers), payload


def now_iso() -> str:
    return datetime.now(UTC).isoformat()


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--url", required=True)
    ap.add_argument("--user", required=True, help="ett personalkonto (inte admin)")
    ap.add_argument("--password", required=True)
    ap.add_argument("--read-only", action="store_true", help="skapa inga tömningar")
    ap.add_argument("--cafile", help="egen CA-fil om servern har internt certifikat")
    args = ap.parse_args()
    c = Client(args.url, args.cafile)

    # --- Anslutning och transport
    parts = urlsplit(args.url)
    local = parts.hostname in ("localhost", "127.0.0.1", "::1")
    if parts.scheme != "https" and not local:
        report("WARN", "HTTPS", "servern nås över okrypterad http – använd en omvänd proxy med TLS i drift")

    try:
        code, _, health = c.request("GET", "/api/health")
    except (urllib.error.URLError, OSError) as e:
        report("FAIL", "Servern svarar", str(e))
        return 1
    if code == 200:
        report("PASS", "Servern svarar", f"API-version {health.get('api_version')}")
    else:
        report("FAIL", "Servern svarar", f"HTTP {code}")
        return 1

    # --- Säkerhetsheaders
    code, headers, _ = c.request("GET", "/admin/")
    h = {k.lower(): v for k, v in headers.items()}
    missing = [k for k in ("content-security-policy", "x-frame-options", "x-content-type-options") if k not in h]
    if code == 200 and not missing:
        report("PASS", "Säkerhetsheaders på admin-vyn")
    else:
        report("FAIL", "Säkerhetsheaders på admin-vyn", f"saknas: {', '.join(missing) or '-'} (HTTP {code})")
    code, _, _ = c.request("GET", "/docs")
    if code == 200:
        report("WARN", "API-dokumentation", "/docs är påslagen – sätt DOCS_ENABLED=0 i skarp drift")
    else:
        report("PASS", "API-dokumentation avstängd")

    # --- Behörigheter
    code, _, _ = c.request("GET", "/api/areas", token="")
    report("PASS" if code == 401 else "FAIL", "Kräver inloggning", f"HTTP {code}")
    code, _, _ = c.request("POST", "/api/auth/login", {"username": args.user, "password": "fel-" + uuid.uuid4().hex})
    report("PASS" if code == 401 else "FAIL", "Fel lösenord nekas", f"HTTP {code}")

    code, _, login = c.request("POST", "/api/auth/login", {"username": args.user, "password": args.password})
    if code != 200:
        report("FAIL", "Inloggning", f"HTTP {code}: {login}")
        return summary()
    c.token = login["access_token"]
    me = login["staff"]
    report("PASS", "Inloggning", f"{me['name']} ({me['role']})")
    if me["role"] == "admin":
        report("WARN", "Kontotyp", "testa helst med ett vanligt personalkonto")
    else:
        code, _, _ = c.request("GET", "/api/staff")
        report("PASS" if code == 403 else "FAIL", "Personal stoppas från admin-funktioner", f"HTTP {code}")

    # --- Lägen och korgar
    code, _, areas = c.request("GET", "/api/areas")
    if code != 200 or not areas:
        report("FAIL", "Hämta lägen", f"HTTP {code}, {len(areas) if isinstance(areas, list) else 0} lägen")
        return summary()
    area = next((a for a in areas if a["id"] == me.get("default_area_id")), areas[0])
    code, _, bins = c.request("GET", f"/api/areas/{area['id']}/bins")
    if code == 200 and bins:
        report("PASS", "Hämta korgar", f"{area['name']}: {len(bins)} korgar")
    else:
        report("FAIL", "Hämta korgar", f"HTTP {code}")
        return summary()

    # --- Synk: tömning + ångra
    if args.read_only:
        report("WARN", "Synk", "hoppades över (--read-only)")
    else:
        b = bins[0]
        ev = str(uuid.uuid4())
        op = {"id": ev, "type": "empty", "bin_id": b["id"], "at": now_iso()}
        code, _, res = c.request("POST", "/api/sync", {"ops": [op, op]})  # samma händelse två gånger
        ok = code == 200 and all(r["ok"] for r in res["results"])
        report("PASS" if ok else "FAIL", "Synk tar emot tömning (dubblett ignoreras)", f"HTTP {code}")
        undo = {"id": str(uuid.uuid4()), "type": "undo_empty", "bin_id": b["id"], "target_id": ev, "at": now_iso()}
        code, _, res = c.request("POST", "/api/sync", {"ops": [undo]})
        _, _, after = c.request("GET", f"/api/bins/{b['id']}")
        restored = after.get("last_emptied_at") == b.get("last_emptied_at")
        report(
            "PASS" if code == 200 and res["results"][0]["ok"] and restored else "FAIL",
            "Ångra tömning",
            "korgen tillbaka i ursprungsläget" if restored else "korgens tömningstid ändrades",
        )

    # --- Rutt
    ids = [x["id"] for x in bins]
    code, _, plan = c.request("POST", "/api/route/optimize", {"area_id": area["id"], "bin_ids": ids})
    if code != 200:
        report("FAIL", "Ruttoptimering", f"HTTP {code}: {plan}")
    elif sorted(plan["order"]) != sorted(ids):
        report("FAIL", "Ruttoptimering", "alla korgar kom inte med i rutten")
    elif plan["provider"] == "local" and plan["warnings"]:
        report("WARN", "Ruttoptimering", "OSRM/Google svarade inte – reservberäkning (fågelvägen) användes")
    else:
        km = plan["distance_m"] / 1000
        report("PASS", "Ruttoptimering", f"{plan['provider']}, {len(ids)} korgar, {km:.1f} km")

    return summary()


def summary() -> int:
    fails = sum(1 for r in RESULTS if r[0] == "FAIL")
    warns = sum(1 for r in RESULTS if r[0] == "WARN")
    print(f"\n{len(RESULTS) - fails - warns} godkända, {warns} varningar, {fails} fel")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
