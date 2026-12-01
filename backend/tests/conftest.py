import os
import sys
import tempfile
from pathlib import Path

import pytest

# Isolerad databas och data-katalog per testkörning.
_tmp = tempfile.mkdtemp(prefix="korgrundan-test-")
os.environ["DATA_DIR"] = _tmp
os.environ["DATABASE_URL"] = f"sqlite:///{_tmp}/test.db"
os.environ["ROUTE_PROVIDER"] = "local"
os.environ["OSRM_URL"] = "http://127.0.0.1:9"
os.environ["DEMO_SEED"] = "0"
sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

from alembic import command  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

from app.db import SessionLocal, engine  # noqa: E402
from app.main import app  # noqa: E402
from app.migrate import alembic_config  # noqa: E402
from app.models import Base  # noqa: E402
from app.routers.route import route_limiter  # noqa: E402
from app.security import ip_throttle, user_throttle  # noqa: E402
from app.seed import seed_demo  # noqa: E402

PASSWORD = "testlosen123"


@pytest.fixture()
def client():
    Base.metadata.drop_all(engine)
    Base.metadata.create_all(engine)
    # Tabellerna är skapade direkt från modellerna, alltså redan på senaste migreringen.
    command.stamp(alembic_config(), "head")
    with SessionLocal() as db:
        seed_demo(db, password=PASSWORD)
    user_throttle.reset()
    ip_throttle.reset()
    route_limiter.reset()
    with TestClient(app) as c:
        yield c


def login(client, username: str) -> dict:
    r = client.post("/api/auth/login", json={"username": username, "password": PASSWORD})
    assert r.status_code == 200, r.text
    return {"Authorization": f"Bearer {r.json()['access_token']}"}
