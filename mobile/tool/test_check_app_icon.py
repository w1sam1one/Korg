"""Tester för check_app_icon.py. Kör: python3 -m unittest discover -s tool -p 'test_*.py'"""

import io
import struct
import tempfile
import unittest
import zipfile
import zlib
from pathlib import Path

import check_app_icon as c

BLUE = c.expected_color()


def _chunk(kind: bytes, data: bytes) -> bytes:
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))


def png_rgb(color, size=4, filt=0):
    rows = b""
    for _ in range(size):
        if filt == 1:  # Sub: varje pixel lagras som skillnad mot pixeln till vänster
            row = bytes(color) + bytes(3 * (size - 1))
        else:
            row = bytes(color) * size
        rows += bytes([filt]) + row
    ihdr = struct.pack(">IIBBBBB", size, size, 8, 2, 0, 0, 0)
    return b"\x89PNG\r\n\x1a\n" + _chunk(b"IHDR", ihdr) + _chunk(b"IDAT", zlib.compress(rows)) + _chunk(b"IEND", b"")


def png_palette(color, size=4):
    ihdr = struct.pack(">IIBBBBB", size, size, 8, 3, 0, 0, 0)
    rows = (b"\x00" + bytes(size)) * size
    return (
        b"\x89PNG\r\n\x1a\n"
        + _chunk(b"IHDR", ihdr)
        + _chunk(b"PLTE", bytes(color))
        + _chunk(b"IDAT", zlib.compress(rows))
        + _chunk(b"IEND", b"")
    )


def apk(files: dict) -> Path:
    tmp = Path(tempfile.mkdtemp()) / "app.apk"
    with zipfile.ZipFile(tmp, "w") as z:
        for name, data in files.items():
            z.writestr(name, data)
    return tmp


class CornerPixel(unittest.TestCase):
    def test_rgb_and_filters(self):
        self.assertEqual(c.corner_pixel(png_rgb(BLUE)), BLUE)
        self.assertEqual(c.corner_pixel(png_rgb(BLUE, filt=1)), BLUE)

    def test_palette(self):
        self.assertEqual(c.corner_pixel(png_palette((1, 2, 3))), (1, 2, 3))

    def test_not_png(self):
        self.assertIsNone(c.corner_pixel(b"inte en bild"))


class CheckApk(unittest.TestCase):
    def test_our_icon_passes(self):
        files = {"res/mipmap-anydpi-v26/ic_launcher.xml": b"<x/>"}
        for d in ("mdpi", "xxxhdpi"):
            files[f"res/mipmap-{d}-v4/ic_launcher.png"] = png_rgb(BLUE)
        self.assertEqual(c.check_apk(apk(files), BLUE), [])

    def test_flutter_default_icon_fails(self):
        # Felet som Wisam såg: APK byggt från en gammal android/ med Flutters ikon.
        files = {"res/mipmap-xxxhdpi-v4/ic_launcher.png": png_palette((0, 0, 0))}
        errors = c.check_apk(apk(files), BLUE)
        self.assertTrue(any("adaptiva" in e for e in errors))
        self.assertTrue(any("standardikon" in e for e in errors))

    def test_missing_icons_fail(self):
        self.assertTrue(c.check_apk(apk({"classes.dex": b""}), BLUE))


if __name__ == "__main__":
    unittest.main()
