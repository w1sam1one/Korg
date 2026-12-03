#!/usr/bin/env python3
"""Kontrollerar att appikonen är vår logo och inte Flutters standardikon.

android/ och ios/ skapas av `flutter create` och committas inte. Logon läggs in
först när `dart run flutter_launcher_icons` körs. Byggs appen från en android/-mapp
som skapades före version 1.4.0 (eller utan det steget) får den Flutters ikon,
utan något felmeddelande. Det här skriptet fäller bygget i stället.

  python3 tool/check_app_icon.py                 # kontrollera android/ och ios/
  python3 tool/check_app_icon.py --apk app.apk   # kontrollera ett byggt APK

Kontrollen: den adaptiva ikonen (mipmap-anydpi-v26/ic_launcher.xml, som Flutters
mall saknar) finns, och hörnet på ikonbilden har logons blå färg
(adaptive_icon_background i pubspec.yaml). Bara standardbiblioteket används.
"""

from __future__ import annotations

import argparse
import re
import struct
import sys
import zipfile
import zlib
from pathlib import Path

MOBILE = Path(__file__).resolve().parent.parent


def expected_color() -> tuple[int, int, int]:
    text = (MOBILE / "pubspec.yaml").read_text(encoding="utf-8")
    m = re.search(r'adaptive_icon_background:\s*"#([0-9A-Fa-f]{6})"', text)
    if not m:
        raise SystemExit("Hittar inte adaptive_icon_background i pubspec.yaml")
    h = m.group(1)
    return (int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16))


def corner_pixel(png: bytes) -> tuple[int, int, int] | None:
    """Färgen på pixeln längst upp till vänster, eller None om PNG-formatet inte stöds."""
    if png[:8] != b"\x89PNG\r\n\x1a\n":
        return None
    pos, idat, palette, ihdr = 8, b"", None, None
    while pos < len(png):
        (length,) = struct.unpack(">I", png[pos : pos + 4])
        kind = png[pos + 4 : pos + 8]
        data = png[pos + 8 : pos + 8 + length]
        pos += 12 + length
        if kind == b"IHDR":
            ihdr = struct.unpack(">IIBBBBB", data)
        elif kind == b"PLTE":
            palette = data
        elif kind == b"IDAT":
            idat += data
        elif kind == b"IEND":
            break
    if ihdr is None:
        return None
    width, _h, depth, color_type, _c, _f, interlace = ihdr
    channels = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}.get(color_type)
    if depth != 8 or channels is None or interlace != 0:
        return None
    raw = zlib.decompressobj().decompress(idat, 1 + width * channels)
    filt, row = raw[0], bytearray(raw[1 : 1 + width * channels])
    # Första raden: raden ovanför räknas som nollor, så Sub och Paeth blir samma sak.
    for i in range(channels, len(row)):
        left = row[i - channels]
        if filt in (1, 4):
            row[i] = (row[i] + left) & 0xFF
        elif filt == 3:
            row[i] = (row[i] + left // 2) & 0xFF
    if color_type == 3:
        if palette is None:
            return None
        idx = row[0] * 3
        return (palette[idx], palette[idx + 1], palette[idx + 2])
    if color_type in (0, 4):
        return (row[0], row[0], row[0])
    return (row[0], row[1], row[2])


def close(a: tuple[int, int, int], b: tuple[int, int, int]) -> bool:
    return all(abs(x - y) <= 8 for x, y in zip(a, b, strict=True))


def check_png(name: str, png: bytes, want: tuple[int, int, int], errors: list[str]) -> None:
    got = corner_pixel(png)
    if got is None or not close(got, want):
        errors.append(f"{name}: hörnet är {got}, väntade logons blå {want}. Det är troligen Flutters standardikon.")


def check_folders(want: tuple[int, int, int]) -> list[str]:
    errors: list[str] = []
    res = MOBILE / "android/app/src/main/res"
    if not (res / "mipmap-anydpi-v26/ic_launcher.xml").is_file():
        errors.append("android: mipmap-anydpi-v26/ic_launcher.xml saknas (den adaptiva ikonen).")
    for density in ("mdpi", "hdpi", "xhdpi", "xxhdpi", "xxxhdpi"):
        p = res / f"mipmap-{density}/ic_launcher.png"
        if p.is_file():
            check_png(f"android {p.parent.name}", p.read_bytes(), want, errors)
        else:
            errors.append(f"android: {p} saknas.")
    ios = MOBILE / "ios/Runner/Assets.xcassets/AppIcon.appiconset"
    if ios.parent.parent.parent.is_dir():  # ios/ finns
        p = ios / "Icon-App-1024x1024@1x.png"
        if p.is_file():
            check_png("ios 1024 px", p.read_bytes(), want, errors)
        else:
            errors.append(f"ios: {p} saknas.")
    return errors


def check_apk(apk: Path, want: tuple[int, int, int]) -> list[str]:
    errors: list[str] = []
    with zipfile.ZipFile(apk) as z:
        names = z.namelist()
        if not any(re.fullmatch(r"res/mipmap-anydpi[^/]*/ic_launcher\.xml", n) for n in names):
            errors.append("APK: den adaptiva ikonen (res/mipmap-anydpi*/ic_launcher.xml) saknas.")
        pngs = [n for n in names if re.fullmatch(r"res/mipmap-[a-z]*dpi[^/]*/ic_launcher\.png", n)]
        if not pngs:
            errors.append("APK: hittar ingen res/mipmap-*/ic_launcher.png.")
        for n in pngs:
            check_png(f"APK {n}", z.read(n), want, errors)
    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--apk", type=Path, help="kontrollera ett byggt APK i stället för android/ och ios/")
    args = parser.parse_args()
    want = expected_color()
    errors = check_apk(args.apk, want) if args.apk else check_folders(want)
    if errors:
        print("FEL: appen har inte Korgrundans ikon.")
        for e in errors:
            print("  - " + e)
        print("Rätta: kör `./setup.sh` (eller `dart run flutter_launcher_icons`) och bygg igen.")
        return 1
    print("OK: appikonen är Korgrundans logo." + (f" ({args.apk})" if args.apk else ""))
    return 0


if __name__ == "__main__":
    sys.exit(main())
