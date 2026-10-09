"""Lösenordshashning (scrypt, standardbiblioteket), JWT och enkel spärr mot lösenordsgissning."""

from __future__ import annotations

import base64
import hashlib
import hmac
import secrets
import threading
import time
from datetime import UTC, datetime, timedelta

import jwt
from fastapi import Depends, HTTPException, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy.orm import Session

from .config import settings
from .db import get_db
from .models import Staff

# ---------- Lösenord ----------
_N, _R, _P = 2**14, 8, 1


def hash_password(password: str) -> str:
    salt = secrets.token_bytes(16)
    digest = hashlib.scrypt(password.encode(), salt=salt, n=_N, r=_R, p=_P, dklen=32)
    b64 = lambda b: base64.b64encode(b).decode()  # noqa: E731
    return f"scrypt${_N}${_R}${_P}${b64(salt)}${b64(digest)}"


def verify_password(password: str, stored: str) -> bool:
    try:
        algo, n, r, p, salt_b64, hash_b64 = stored.split("$")
        if algo != "scrypt":
            return False
        expected = base64.b64decode(hash_b64)
        digest = hashlib.scrypt(
            password.encode(),
            salt=base64.b64decode(salt_b64),
            n=int(n),
            r=int(r),
            p=int(p),
            dklen=len(expected),
        )
        return hmac.compare_digest(digest, expected)
    except (ValueError, TypeError):
        return False


# Används när användarnamnet inte finns, så att svarstiden inte avslöjar vilka konton som finns.
_DUMMY_HASH = hash_password(secrets.token_urlsafe(16))


def verify_dummy() -> None:
    verify_password("x", _DUMMY_HASH)


# ---------- Spärr vid upprepade felinloggningar ----------
class LoginThrottle:
    """Räknar misslyckade inloggningar per nyckel (användarnamn eller IP).

    Två instanser används: en strikt per användarnamn och en generös per IP.
    IP-gränsen måste vara hög eftersom många i personalen kan dela samma
    publika IP (kommunens nät eller mobiloperatörens NAT) – annars skulle en
    person som skriver fel låsa ute alla kollegor.
    """

    MAX_KEYS = 10_000  # skydd mot att minnet växer om någon testar tusentals namn

    def __init__(self, max_failures: int, window_s: int = 900, lockout_s: int = 600):
        self.max_failures = max_failures
        self.window_s = window_s
        self.lockout_s = lockout_s
        self._fails: dict[str, list[float]] = {}
        self._locked_until: dict[str, float] = {}
        self._lock = threading.Lock()

    def check(self, key: str) -> None:
        with self._lock:
            until = self._locked_until.get(key, 0)
            if until > time.monotonic():
                minutes = int(until - time.monotonic()) // 60 + 1
                raise HTTPException(
                    status.HTTP_429_TOO_MANY_REQUESTS,
                    f"För många misslyckade försök. Försök igen om {minutes} min.",
                )

    def fail(self, key: str) -> None:
        now = time.monotonic()
        with self._lock:
            if len(self._fails) > self.MAX_KEYS:
                self._prune(now)
            recent = [t for t in self._fails.get(key, []) if now - t < self.window_s]
            recent.append(now)
            self._fails[key] = recent
            if len(recent) >= self.max_failures:
                self._locked_until[key] = now + self.lockout_s
                self._fails[key] = []

    def success(self, key: str) -> None:
        with self._lock:
            self._fails.pop(key, None)
            self._locked_until.pop(key, None)

    def reset(self) -> None:
        with self._lock:
            self._fails.clear()
            self._locked_until.clear()

    def _prune(self, now: float) -> None:
        self._fails = {k: v for k, v in self._fails.items() if v and now - v[-1] < self.window_s}
        self._locked_until = {k: t for k, t in self._locked_until.items() if t > now}


user_throttle = LoginThrottle(max_failures=8)
ip_throttle = LoginThrottle(max_failures=40)


class RateLimiter:
    """Enkel gräns för hur ofta en person får anropa en dyr funktion (t.ex. ruttberäkning)."""

    def __init__(self, max_calls: int, per_s: float = 60.0):
        self.max_calls = max_calls
        self.per_s = per_s
        self._calls: dict[int, list[float]] = {}
        self._lock = threading.Lock()

    def hit(self, key: int, message: str) -> None:
        now = time.monotonic()
        with self._lock:
            recent = [t for t in self._calls.get(key, []) if now - t < self.per_s]
            if len(recent) >= self.max_calls:
                raise HTTPException(status.HTTP_429_TOO_MANY_REQUESTS, message)
            recent.append(now)
            self._calls[key] = recent

    def reset(self) -> None:
        with self._lock:
            self._calls.clear()


# ---------- JWT ----------
def create_token(staff: Staff) -> tuple[str, datetime]:
    now = datetime.now(UTC)
    exp = now + timedelta(hours=settings.token_ttl_hours)
    payload = {
        "sub": str(staff.id),
        "role": staff.role,
        "tv": staff.token_version,
        "iat": int(now.timestamp()),
        "exp": int(exp.timestamp()),
    }
    return jwt.encode(payload, settings.jwt_secret, algorithm="HS256"), exp


_bearer = HTTPBearer(auto_error=False)


def _unauthorized(msg: str = "Inte inloggad") -> HTTPException:
    return HTTPException(status.HTTP_401_UNAUTHORIZED, msg, headers={"WWW-Authenticate": "Bearer"})


def current_staff(
    creds: HTTPAuthorizationCredentials | None = Depends(_bearer),
    db: Session = Depends(get_db),
) -> Staff:
    if creds is None:
        raise _unauthorized()
    try:
        payload = jwt.decode(creds.credentials, settings.jwt_secret, algorithms=["HS256"])
        staff_id = int(payload["sub"])
    except (jwt.PyJWTError, KeyError, ValueError):
        raise _unauthorized("Inloggningen är ogiltig eller har gått ut") from None
    staff = db.get(Staff, staff_id)
    if staff is None or not staff.active or staff.token_version != payload.get("tv"):
        raise _unauthorized("Inloggningen är inte längre giltig")
    return staff


def require_admin(staff: Staff = Depends(current_staff)) -> Staff:
    if staff.role != "admin":
        raise HTTPException(status.HTTP_403_FORBIDDEN, "Kräver administratörsbehörighet")
    return staff
