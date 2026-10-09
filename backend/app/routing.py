"""Ruttoptimering.

Flöde för OSRM (standard):
  1. /table  -> gångtid mellan alla punkter (verkliga gator)
  2. lokal lösare (närmaste granne + 2-opt + or-opt) väljer ordning
  3. /route  -> gatugeometri för den valda ordningen

Varför inte OSRM /trip direkt? /trip stöder inte en öppen rutt med fri slutpunkt
(roundtrip=false kräver fast slutpunkt). Personalen slutar oftast vid sista korgen,
inte där de började, så en öppen rutt ger kortare promenad.

Google-spåret använder Routes API (computeRoutes + optimizeWaypointOrder).
Det gamla Directions API är "legacy" sedan mars 2025 och går inte att aktivera i nya projekt.

Om vald leverantör inte svarar används en lokal beräkning på fågelvägen
så att personalen alltid får en ordning.
"""

from __future__ import annotations

import logging
import math
import time
from dataclasses import dataclass, field

import httpx

from .config import Settings

Point = tuple[float, float]  # (lat, lng)
log = logging.getLogger("korgrundan.routing")


class RoutingError(Exception):
    pass


@dataclass
class Plan:
    provider: str
    order: list[int]  # index i points-listan
    distance_m: float
    duration_s: float | None
    geometry: list[list[float]]  # [[lat, lng], ...]
    road_geometry: bool
    warnings: list[str] = field(default_factory=list)


# ---------------------------------------------------------------- avstånd
def haversine_m(a: Point, b: Point) -> float:
    r = 6_371_000.0
    la1, lo1, la2, lo2 = map(math.radians, (a[0], a[1], b[0], b[1]))
    h = math.sin((la2 - la1) / 2) ** 2 + math.cos(la1) * math.cos(la2) * math.sin((lo2 - lo1) / 2) ** 2
    return 2 * r * math.asin(min(1.0, math.sqrt(h)))


def haversine_matrix(points: list[Point]) -> list[list[float]]:
    return [[haversine_m(a, b) for b in points] for a in points]


# ---------------------------------------------------------------- lösare
def path_cost(order: list[int], d: list[list[float]], roundtrip: bool) -> float:
    c = sum(d[order[k]][order[k + 1]] for k in range(len(order) - 1))
    if roundtrip and len(order) > 1:
        c += d[order[-1]][order[0]]
    return c


def _nearest_neighbour(s: list[list[float]], first: int, nodes: list[int]) -> list[int]:
    order = [first]
    left = set(nodes) - {first}
    cur = first
    while left:
        cur = min(left, key=lambda j: (s[cur][j], j))
        order.append(cur)
        left.remove(cur)
    return order


def _improve(o: list[int], s: list[list[float]], roundtrip: bool, deadline: float) -> list[int]:
    """2-opt och or-opt (flytta en punkt). Position 0 är alltid låst."""
    m = len(o)
    eps = 1e-9

    def e(a: int, b: int | None) -> float:
        return 0.0 if b is None else s[a][b]

    improved = True
    while improved and time.monotonic() < deadline:
        improved = False
        # --- 2-opt: vänd segmentet o[i..j]
        for i in range(1, m - 1):
            for j in range(i + 1, m):
                a, b, c = o[i - 1], o[i], o[j]
                nxt = o[j + 1] if j + 1 < m else (o[0] if roundtrip else None)
                delta = s[a][c] + e(b, nxt) - s[a][b] - e(c, nxt)
                if delta < -eps:
                    o[i : j + 1] = reversed(o[i : j + 1])
                    improved = True
            if time.monotonic() > deadline:
                break
        # --- or-opt: flytta en enskild punkt till bästa plats
        i = 1
        while i < m and time.monotonic() < deadline:
            x, p = o[i], o[i - 1]
            nx = o[i + 1] if i + 1 < m else (o[0] if roundtrip else None)
            gain = s[p][x] + e(x, nx) - e(p, nx)
            r = o[:i] + o[i + 1 :]
            best_k, best_add = None, gain - eps
            for k in range(len(r)):
                if k == i - 1:
                    continue
                u = r[k]
                v = r[k + 1] if k + 1 < len(r) else (r[0] if roundtrip else None)
                add = s[u][x] + e(x, v) - e(u, v)
                if add < best_add:
                    best_k, best_add = k, add
            if best_k is not None:
                o[:] = r[: best_k + 1] + [x] + r[best_k + 1 :]
                improved = True
            i += 1
    return o


def solve_order(
    d: list[list[float]],
    fixed_start: int | None,
    roundtrip: bool,
    time_limit_s: float = 1.5,
) -> list[int]:
    """Returnerar en besöksordning (index) som minimerar total kostnad.

    fixed_start: index som måste komma först (t.ex. personalens position), annars fri start.
    roundtrip:   räkna med återresa till första punkten.
    Matrisen symmetriseras (gång är i praktiken symmetriskt).
    """
    n = len(d)
    if n <= 2:
        order = list(range(n))
        if fixed_start is not None and n == 2 and fixed_start == 1:
            order = [1, 0]
        return order
    deadline = time.monotonic() + time_limit_s
    s = [[(d[i][j] + d[j][i]) / 2 for j in range(n)] for i in range(n)]

    if fixed_start is not None:
        order = _nearest_neighbour(s, fixed_start, list(range(n)))
        return _improve(order, s, roundtrip, deadline)

    if roundtrip:  # en rundtur har ingen början – börja var som helst
        order = _nearest_neighbour(s, 0, list(range(n)))
        return _improve(order, s, True, deadline)

    # Fri start och fritt slut: lägg till en låtsasnod med kostnad 0 till alla.
    dummy = n
    s2 = [row + [0.0] for row in s] + [[0.0] * (n + 1)]
    # Prova några olika startpunkter: de mest perifera punkterna är bra kandidater.
    spread = sorted(range(n), key=lambda i: -max(s[i]))
    candidates = spread[: min(n, 6)]
    best, best_cost = None, math.inf
    per_try = max(0.05, time_limit_s / len(candidates))
    for cand in candidates:
        rest = _nearest_neighbour(s, cand, list(range(n)))
        o = _improve([dummy] + rest, s2, False, min(deadline, time.monotonic() + per_try))
        cost = path_cost(o, s2, False)
        if cost < best_cost - 1e-9:
            best, best_cost = o, cost
    if best is None:  # kan inte hända när n > 2, men var tydlig
        return list(range(n))
    return [x for x in best if x != dummy]


# ---------------------------------------------------------------- leverantörer
def _straight_geometry(points: list[Point], seq: list[int]) -> list[list[float]]:
    return [[points[i][0], points[i][1]] for i in seq]


def plan_local(points: list[Point], fixed_start: int | None, roundtrip: bool) -> Plan:
    d = haversine_matrix(points)
    order = solve_order(d, fixed_start, roundtrip)
    seq = order + ([order[0]] if roundtrip and len(order) > 1 else [])
    dist = sum(d[seq[k]][seq[k + 1]] for k in range(len(seq) - 1))
    return Plan("local", order, round(dist, 1), None, _straight_geometry(points, seq), False)


def _coords(points: list[Point]) -> str:
    return ";".join(f"{lng:.6f},{lat:.6f}" for lat, lng in points)


def plan_osrm(
    points: list[Point],
    fixed_start: int | None,
    roundtrip: bool,
    cfg: Settings,
    client: httpx.Client | None = None,
) -> Plan:
    own_client = client is None
    client = client or httpx.Client(timeout=15.0)
    try:
        base = f"{cfg.osrm_url}"
        prof = cfg.osrm_profile
        if len(points) == 1:
            order = [0]
        else:
            r = client.get(f"{base}/table/v1/{prof}/{_coords(points)}", params={"annotations": "duration"})
            data = _osrm_json(r)
            dur = data.get("durations")
            if not dur or len(dur) != len(points) or any(len(row) != len(points) for row in dur):
                raise RoutingError("OSRM gav en ofullständig tidsmatris")
            # Punkter som inte går att nå (null) får ett högt värde baserat på fågelvägen.
            fixed = [
                [float(v) if v is not None else haversine_m(points[i], points[j]) * 10 for j, v in enumerate(row)]
                for i, row in enumerate(dur)
            ]
            order = solve_order(fixed, fixed_start, roundtrip)
        seq = order + ([order[0]] if roundtrip and len(order) > 1 else [])
        if len(seq) < 2:
            return Plan("osrm", order, 0.0, 0.0, _straight_geometry(points, seq), False)
        r = client.get(
            f"{base}/route/v1/{prof}/{_coords([points[i] for i in seq])}",
            params={"overview": "full", "geometries": "geojson", "steps": "false"},
        )
        data = _osrm_json(r)
        route = data["routes"][0]
        geometry = [[lat, lng] for lng, lat in route["geometry"]["coordinates"]]
        return Plan("osrm", order, float(route["distance"]), float(route["duration"]), geometry, True)
    except (httpx.HTTPError, KeyError, IndexError, ValueError, TypeError) as exc:
        raise RoutingError(f"OSRM: {exc}") from exc
    finally:
        if own_client:
            client.close()


def _osrm_json(r: httpx.Response) -> dict:
    try:
        data = r.json()
    except ValueError:
        raise RoutingError(f"OSRM svarade med HTTP {r.status_code}") from None
    if r.status_code != 200 or data.get("code") != "Ok":
        raise RoutingError(f"OSRM: {data.get('code')} {data.get('message', '')}".strip())
    return data


def decode_polyline(encoded: str, precision: int = 5) -> list[list[float]]:
    coords, index, lat, lng = [], 0, 0, 0
    factor = 10**precision
    while index < len(encoded):
        for which in (0, 1):
            shift = result = 0
            while True:
                b = ord(encoded[index]) - 63
                index += 1
                result |= (b & 0x1F) << shift
                shift += 5
                if b < 0x20:
                    break
            delta = ~(result >> 1) if result & 1 else result >> 1
            if which == 0:
                lat += delta
            else:
                lng += delta
        coords.append([lat / factor, lng / factor])
    return coords


def plan_google(
    points: list[Point],
    fixed_start: int | None,
    roundtrip: bool,
    cfg: Settings,
    client: httpx.Client | None = None,
) -> Plan:
    if not cfg.google_api_key:
        raise RoutingError("GOOGLE_MAPS_API_KEY saknas")
    if len(points) < 2:
        return plan_local(points, fixed_start, roundtrip)
    # Google kräver fast start och mål. Vi väljer dem med en snabb lokal beräkning
    # och låter Google optimera ordningen på mellanstoppen.
    rough = solve_order(haversine_matrix(points), fixed_start, roundtrip, time_limit_s=0.3)
    origin = rough[0]
    dest = origin if roundtrip else rough[-1]
    mids = [i for i in rough if i not in (origin, dest)]
    if len(mids) > cfg.google_max_intermediates:
        raise RoutingError(f"Google tillåter högst {cfg.google_max_intermediates} mellanstopp")

    def wp(i: int) -> dict:
        return {"location": {"latLng": {"latitude": points[i][0], "longitude": points[i][1]}}}

    body = {
        "origin": wp(origin),
        "destination": wp(dest),
        "intermediates": [wp(i) for i in mids],
        "travelMode": cfg.google_travel_mode,
        "optimizeWaypointOrder": True,
        "polylineEncoding": "ENCODED_POLYLINE",
    }
    headers = {
        "Content-Type": "application/json",
        "X-Goog-Api-Key": cfg.google_api_key,
        "X-Goog-FieldMask": "routes.optimizedIntermediateWaypointIndex,routes.distanceMeters,"
        "routes.duration,routes.polyline.encodedPolyline",
    }
    own_client = client is None
    client = client or httpx.Client(timeout=20.0)
    try:
        r = client.post("https://routes.googleapis.com/directions/v2:computeRoutes", json=body, headers=headers)
        if r.status_code != 200:
            raise RoutingError(f"Google: HTTP {r.status_code} {r.text[:200]}")
        route = r.json()["routes"][0]
        opt = route.get("optimizedIntermediateWaypointIndex") or list(range(len(mids)))
        order = [origin] + [mids[k] for k in opt] + ([] if roundtrip else [dest])
        duration = float(str(route.get("duration", "0s")).rstrip("s") or 0)
        geometry = decode_polyline(route["polyline"]["encodedPolyline"])
        return Plan("google", order, float(route.get("distanceMeters", 0)), duration, geometry, True)
    except (httpx.HTTPError, KeyError, IndexError, ValueError, TypeError) as exc:
        raise RoutingError(f"Google: {exc}") from exc
    finally:
        if own_client:
            client.close()


def plan_route(
    points: list[Point],
    fixed_start: int | None,
    roundtrip: bool,
    cfg: Settings,
    provider: str | None = None,
) -> Plan:
    provider = (provider or cfg.route_provider).lower()
    if provider == "local" or len(points) <= 1:
        return plan_local(points, fixed_start, roundtrip)
    try:
        if provider == "google":
            return plan_google(points, fixed_start, roundtrip, cfg)
        return plan_osrm(points, fixed_start, roundtrip, cfg)
    except RoutingError as exc:
        log.warning("Ruttoptimering via %s misslyckades: %s", provider, exc)
        plan = plan_local(points, fixed_start, roundtrip)
        plan.warnings.append("Ruttservern svarade inte. Ordningen är beräknad på fågelvägen.")
        return plan
