"""Inställningar läses från miljövariabler (se .env.example)."""

from __future__ import annotations

import os
import secrets
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import urlsplit


def _env(name: str, default: str = "") -> str:
    return os.environ.get(name, default).strip()


def _env_bool(name: str, default: bool = False) -> bool:
    raw = _env(name, "1" if default else "0").lower()
    return raw in {"1", "true", "yes", "ja", "on"}


def _load_or_create_secret(data_dir: Path) -> str:
    """Använd JWT_SECRET om den finns, annars en slumpad hemlighet som sparas i data-katalogen.

    På så sätt överlever inloggningar en omstart utan att någon hemlighet
    behöver checkas in i koden.
    """
    explicit = _env("JWT_SECRET")
    if explicit:
        return explicit
    data_dir.mkdir(parents=True, exist_ok=True)
    path = data_dir / "jwt_secret"
    if path.exists():
        return path.read_text().strip()
    secret = secrets.token_urlsafe(48)
    path.write_text(secret)
    try:
        path.chmod(0o600)
    except OSError:
        pass
    return secret


@dataclass(frozen=True)
class Settings:
    data_dir: Path
    database_url: str
    jwt_secret: str
    token_ttl_hours: int
    route_provider: str  # osrm | google | local
    osrm_url: str
    osrm_profile: str
    google_api_key: str
    google_travel_mode: str
    google_max_intermediates: int
    demo_seed: bool
    timezone: str
    docs_enabled: bool  # Swagger på /docs – stäng av i skarp drift
    min_app_version: str  # t.ex. "1.2.0" – äldre appar får 426 och uppmanas uppdatera
    tile_url: str  # kartbilder för admin-vyn (styr även CSP)
    route_rate_per_min: int  # max ruttberäkningar per person och minut (skydd mot kostnad/överlast)

    @property
    def tile_origin(self) -> str:
        """Ursprunget (schema + värd) för kartservern, för Content-Security-Policy."""
        parts = urlsplit(self.tile_url.replace("{z}", "0").replace("{x}", "0").replace("{y}", "0"))
        host = parts.netloc
        if "{s}" in host:  # t.ex. {s}.tile.example.org -> *.tile.example.org
            host = "*" + host.split("{s}", 1)[1]
        return f"{parts.scheme}://{host}"


def load_settings() -> Settings:
    data_dir = Path(_env("DATA_DIR", "./data")).resolve()
    data_dir.mkdir(parents=True, exist_ok=True)
    return Settings(
        data_dir=data_dir,
        database_url=_env("DATABASE_URL", f"sqlite:///{data_dir / 'korgrundan.db'}"),
        jwt_secret=_load_or_create_secret(data_dir),
        token_ttl_hours=int(_env("TOKEN_TTL_HOURS", "16")),
        route_provider=_env("ROUTE_PROVIDER", "osrm").lower(),
        osrm_url=_env("OSRM_URL", "http://localhost:5000").rstrip("/"),
        osrm_profile=_env("OSRM_PROFILE", "foot"),
        google_api_key=_env("GOOGLE_MAPS_API_KEY"),
        google_travel_mode=_env("GOOGLE_TRAVEL_MODE", "WALK").upper(),
        google_max_intermediates=int(_env("GOOGLE_MAX_INTERMEDIATES", "25")),
        demo_seed=_env_bool("DEMO_SEED", False),
        timezone=_env("TZ_NAME", "Europe/Stockholm"),
        docs_enabled=_env_bool("DOCS_ENABLED", False),
        min_app_version=_env("MIN_APP_VERSION"),
        tile_url=_env("TILE_URL", "https://tile.openstreetmap.org/{z}/{x}/{y}.png"),
        route_rate_per_min=int(_env("ROUTE_RATE_PER_MIN", "10")),
    )


settings = load_settings()
