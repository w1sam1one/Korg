import itertools
import json
import random

import httpx
import pytest

from app.config import load_settings
from app.routing import (
    RoutingError,
    decode_polyline,
    haversine_matrix,
    path_cost,
    plan_google,
    plan_osrm,
    solve_order,
)


def brute_force(d, fixed_start, roundtrip):
    n = len(d)
    best = None
    for perm in itertools.permutations(range(n)):
        if fixed_start is not None and perm[0] != fixed_start:
            continue
        c = path_cost(list(perm), d, roundtrip)
        if best is None or c < best:
            best = c
    return best


def random_points(rng, n):
    return [(57.69 + rng.random() * 0.02, 11.95 + rng.random() * 0.03) for _ in range(n)]


@pytest.mark.parametrize("fixed_start,roundtrip", [(0, False), (None, False), (0, True), (None, True)])
def test_solver_close_to_optimal(fixed_start, roundtrip):
    rng = random.Random(42)
    ratios = []
    for _ in range(25):
        n = rng.randint(3, 8)
        d = haversine_matrix(random_points(rng, n))
        order = solve_order(d, fixed_start, roundtrip)
        assert sorted(order) == list(range(n))
        if fixed_start is not None:
            assert order[0] == fixed_start
        ratios.append(path_cost(order, d, roundtrip) / brute_force(d, fixed_start, roundtrip))
    assert max(ratios) < 1.10, ratios
    assert sum(ratios) / len(ratios) < 1.02


def test_solver_handles_larger_area_quickly():
    import time

    rng = random.Random(7)
    d = haversine_matrix(random_points(rng, 120))
    t = time.monotonic()
    order = solve_order(d, None, False, time_limit_s=1.5)
    assert time.monotonic() - t < 3
    assert sorted(order) == list(range(120))


def test_solver_trivial_sizes():
    assert solve_order([], None, False) == []
    assert solve_order([[0]], None, False) == [0]
    assert solve_order([[0, 5], [5, 0]], 1, False) == [1, 0]


def test_polyline_decode():
    # Exempel från Googles dokumentation
    assert decode_polyline("_p~iF~ps|U_ulLnnqC_mqNvxq`@") == [
        [38.5, -120.2],
        [40.7, -120.95],
        [43.252, -126.453],
    ]


# ------------------------------------------------------------------ OSRM med fejkad server
def _fake_osrm(points):
    calls = []

    def handler(request: httpx.Request):
        calls.append(request)
        path = request.url.path
        coords = [tuple(map(float, c.split(","))) for c in path.split("/")[-1].split(";")]
        pts = [(lat, lng) for lng, lat in coords]
        if "/table/" in path:
            d = haversine_matrix(pts)
            return httpx.Response(200, json={"code": "Ok", "durations": [[v / 1.4 for v in row] for row in d]})
        if "/route/" in path:
            return httpx.Response(
                200,
                json={
                    "code": "Ok",
                    "routes": [
                        {
                            "distance": 1234.5,
                            "duration": 900.0,
                            "geometry": {"type": "LineString", "coordinates": [[lng, lat] for lat, lng in pts]},
                        }
                    ],
                },
            )
        return httpx.Response(404, json={"code": "InvalidUrl"})

    return calls, httpx.Client(transport=httpx.MockTransport(handler))


def test_osrm_table_then_route(monkeypatch):
    monkeypatch.setenv("OSRM_URL", "http://osrm.test:5000")
    cfg = load_settings()
    rng = random.Random(3)
    pts = random_points(rng, 7)
    calls, client = _fake_osrm(pts)
    plan = plan_osrm(pts, 0, False, cfg, client=client)
    assert plan.provider == "osrm" and plan.road_geometry
    assert plan.order[0] == 0 and sorted(plan.order) == list(range(7))
    assert plan.distance_m == 1234.5 and plan.duration_s == 900.0
    assert "/table/v1/foot/" in str(calls[0].url) and "/route/v1/foot/" in str(calls[1].url)
    # geometrin ska följa den valda ordningen
    assert plan.geometry[0] == [round(pts[0][0], 6), round(pts[0][1], 6)]


def test_osrm_error_raises():
    cfg = load_settings()
    client = httpx.Client(
        transport=httpx.MockTransport(lambda r: httpx.Response(400, json={"code": "TooBig", "message": "x"}))
    )
    with pytest.raises(RoutingError):
        plan_osrm(random_points(random.Random(1), 4), None, False, cfg, client=client)


def test_google_request_shape(monkeypatch):
    monkeypatch.setenv("GOOGLE_MAPS_API_KEY", "test-key")
    cfg = load_settings()
    pts = random_points(random.Random(5), 5)
    seen = {}

    def handler(request: httpx.Request):
        body = json.loads(request.content)
        seen["body"], seen["headers"] = body, request.headers
        k = len(body["intermediates"])
        return httpx.Response(
            200,
            json={
                "routes": [
                    {
                        "optimizedIntermediateWaypointIndex": list(reversed(range(k))),
                        "distanceMeters": 2000,
                        "duration": "1500s",
                        "polyline": {"encodedPolyline": "_p~iF~ps|U_ulLnnqC"},
                    }
                ]
            },
        )

    plan = plan_google(pts, 0, False, cfg, client=httpx.Client(transport=httpx.MockTransport(handler)))
    assert seen["body"]["optimizeWaypointOrder"] is True
    assert seen["body"]["travelMode"] == "WALK"
    assert seen["headers"]["X-Goog-Api-Key"] == "test-key"
    assert "optimizedIntermediateWaypointIndex" in seen["headers"]["X-Goog-FieldMask"]
    assert plan.order[0] == 0 and sorted(plan.order) == list(range(5))
    assert plan.duration_s == 1500.0
