from __future__ import annotations

import logging
from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import FastAPI, Request
from fastapi.responses import JSONResponse, RedirectResponse
from fastapi.staticfiles import StaticFiles

from . import changes as _changes  # noqa: F401  (registrerar ändringsräknaren)
from .config import settings
from .db import SessionLocal
from .migrate import upgrade_database
from .routers import areas, auth, bins, changes, emptyings, issues, route, staff, tasks
from .seed import seed_demo

log = logging.getLogger("korgrundan")
ADMIN_DIR = Path(__file__).resolve().parent.parent / "admin"

# Höjs när API:t ändras på ett sätt som appen behöver känna till.
API_VERSION = "1.4"


@asynccontextmanager
async def lifespan(_: FastAPI):
    upgrade_database()
    if settings.demo_seed:
        with SessionLocal() as db:
            creds = seed_demo(db)
        if creds:
            log.warning("Demodata skapad. Inloggningar (byt lösenord innan skarp drift):")
            for u, pw in creds.items():
                log.warning("  %-10s %s", u, pw)
    if settings.docs_enabled:
        log.warning("API-dokumentationen är påslagen på /docs – stäng av (DOCS_ENABLED=0) i skarp drift.")
    yield


app = FastAPI(
    title="Korgrundan API",
    description="Internt driftverktyg för gaturenhållning: korgar, leg, ytuppgifter, ärenden, rutter och tömningslogg.",
    version=API_VERSION,
    lifespan=lifespan,
    docs_url="/docs" if settings.docs_enabled else None,
    redoc_url=None,
    openapi_url="/openapi.json" if settings.docs_enabled else None,
)


def _version_tuple(v: str) -> tuple[int, ...]:
    parts = []
    for p in v.split("+")[0].split("."):
        try:
            parts.append(int(p))
        except ValueError:
            parts.append(0)
    return tuple(parts)


def _admin_csp() -> str:
    # Admin-vyn laddar bara egna filer. Kartbilder får hämtas från kartservern.
    return (
        "default-src 'none'; script-src 'self'; style-src 'self'; "
        f"img-src 'self' data: blob: {settings.tile_origin}; connect-src 'self'; "
        "base-uri 'none'; form-action 'self'; frame-ancestors 'none'"
    )


@app.middleware("http")
async def security_and_version(request: Request, call_next):
    # Appen skickar sin version. Är den för gammal ber vi användaren uppdatera
    # i stället för att låta den prata med ett API den inte förstår.
    app_version = request.headers.get("x-app-version")
    if (
        app_version
        and settings.min_app_version
        and _version_tuple(app_version) < _version_tuple(settings.min_app_version)
    ):
        return JSONResponse(
            {"detail": "Appen är för gammal. Uppdatera Korgrundan för att fortsätta."},
            status_code=426,
        )

    response = await call_next(request)
    h = response.headers
    h.setdefault("X-Content-Type-Options", "nosniff")
    h.setdefault("Referrer-Policy", "no-referrer")
    h.setdefault("X-Frame-Options", "DENY")
    h.setdefault("Permissions-Policy", "geolocation=(), camera=(), microphone=()")
    path = request.url.path
    if path.startswith("/api/"):
        # Svar med personuppgifter eller token ska inte sparas av webbläsare/proxyer.
        h.setdefault("Cache-Control", "no-store")
    if path.startswith("/admin"):
        h["Content-Security-Policy"] = _admin_csp()
    return response


for r in (
    auth.router,
    areas.router,
    bins.router,
    staff.router,
    emptyings.router,
    route.router,
    tasks.router,
    changes.router,
    issues.router,
):
    app.include_router(r)


@app.get("/api/health", tags=["drift"])
def health():
    return {"status": "ok", "api_version": API_VERSION}


@app.get("/api/client-config", tags=["drift"])
def client_config():
    """Inställningar som klienterna (admin-vyn, appen) behöver innan inloggning."""
    return {
        "api_version": API_VERSION,
        "tile_url": settings.tile_url,
        "min_app_version": settings.min_app_version or None,
    }


@app.get("/", include_in_schema=False)
def root():
    return RedirectResponse("/admin/")


app.mount("/admin", StaticFiles(directory=ADMIN_DIR, html=True), name="admin")
