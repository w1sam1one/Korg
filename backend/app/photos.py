"""Bilder till ärenden: kontroll, omkodning och lagring på disk.

Säkerhet:
- Bara JPEG och PNG tas emot, och högst MAX_UPLOAD_BYTES.
- Pillow öppnar bilden och kontrollerar att innehållet verkligen är en bild av rätt typ
  (filändelse och Content-Type räcker inte). Väldigt stora bilder ("dekompressionsbomber") stoppas.
- Bilden sparas alltid om som JPEG och förminskas. Då försvinner all metadata (EXIF), till exempel
  GPS-position, tidpunkt och telefonmodell.
- Filnamnet slumpas på servern. Inget från klienten hamnar i sökvägen.
- Bilderna ligger i DATA_DIR/issue_photos och visas bara för inloggade, via API:t.
"""

from __future__ import annotations

import io
import secrets
import warnings
from dataclasses import dataclass
from pathlib import Path

from PIL import Image, ImageOps, UnidentifiedImageError

from .config import settings

MAX_UPLOAD_BYTES = 6 * 1024 * 1024
MAX_PIXELS = 40_000_000  # t.ex. 8000 x 5000
MAX_SIDE = 2048  # längsta sidan efter förminskning
JPEG_QUALITY = 82
MAX_PHOTOS_PER_ISSUE = 6
ALLOWED_TYPES = {"image/jpeg": "JPEG", "image/png": "PNG"}

Image.MAX_IMAGE_PIXELS = MAX_PIXELS


class PhotoError(Exception):
    def __init__(self, msg: str, status: int = 422):
        super().__init__(msg)
        self.msg = msg
        self.status = status


@dataclass
class SavedPhoto:
    filename: str
    size: int
    width: int
    height: int


def photo_dir() -> Path:
    d = settings.data_dir / "issue_photos"
    d.mkdir(parents=True, exist_ok=True)
    return d


def photo_path(filename: str) -> Path:
    # Filnamnet kommer från databasen (skapat av servern), men kontrollera ändå.
    if not filename or "/" in filename or "\\" in filename or filename.startswith("."):
        raise PhotoError("Ogiltigt filnamn", 500)
    return photo_dir() / filename


def process_and_save(data: bytes, content_type: str) -> SavedPhoto:
    """Kontrollerar bilden, sparar om den som JPEG utan metadata och returnerar filens uppgifter."""
    expected = ALLOWED_TYPES.get(content_type.split(";")[0].strip().lower())
    if expected is None:
        raise PhotoError("Bara JPEG- och PNG-bilder tas emot", 415)
    if not data:
        raise PhotoError("Bilden är tom")
    if len(data) > MAX_UPLOAD_BYTES:
        raise PhotoError("Bilden är för stor (högst 6 MB)", 413)
    try:
        with warnings.catch_warnings():
            warnings.simplefilter("error", Image.DecompressionBombWarning)
            with Image.open(io.BytesIO(data)) as im:
                if im.format != expected:
                    raise PhotoError("Filen är inte en bild av den typ som angavs", 415)
                if im.width * im.height > MAX_PIXELS:
                    raise PhotoError("Bilden har för många pixlar", 413)
                im.load()
                out = ImageOps.exif_transpose(im)  # vänd rätt innan metadata tas bort
                out = out.convert("RGB")
                out.thumbnail((MAX_SIDE, MAX_SIDE))
                buf = io.BytesIO()
                # Ingen exif= och inget icc_profile=: metadata följer inte med.
                out.save(buf, format="JPEG", quality=JPEG_QUALITY, optimize=True)
    except PhotoError:
        raise
    except (UnidentifiedImageError, Image.DecompressionBombError, Image.DecompressionBombWarning):
        raise PhotoError("Filen kunde inte läsas som en bild", 422) from None
    except (OSError, ValueError, SyntaxError):
        raise PhotoError("Filen kunde inte läsas som en bild", 422) from None

    encoded = buf.getvalue()
    filename = f"{secrets.token_hex(16)}.jpg"
    path = photo_path(filename)
    path.write_bytes(encoded)
    try:
        path.chmod(0o600)
    except OSError:
        pass
    return SavedPhoto(filename=filename, size=len(encoded), width=out.width, height=out.height)


def delete_file(filename: str) -> None:
    try:
        photo_path(filename).unlink(missing_ok=True)
    except (OSError, PhotoError):
        pass
