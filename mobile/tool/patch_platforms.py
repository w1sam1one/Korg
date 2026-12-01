#!/usr/bin/env python3
"""Lägger in behörigheter och appens namn i android/ och ios/ efter `flutter create`.

  python3 tool/patch_platforms.py              # standard (kräver HTTPS mot servern)
  python3 tool/patch_platforms.py --allow-http # tillåt http:// (bara för test i lokalt nät)

Skriptet är idempotent – det går att köra flera gånger.
"""

from __future__ import annotations

import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

ANDROID_PERMS = [
    "android.permission.INTERNET",
    "android.permission.ACCESS_FINE_LOCATION",
    "android.permission.ACCESS_COARSE_LOCATION",
]
LOCATION_TEXT = (
    "Din position används för att räkna ut i vilken ordning korgarna ska tömmas och för att visa dig på kartan."
)


def patch_manifest(path: Path, allow_http: bool) -> list[str]:
    s = path.read_text(encoding="utf-8")
    changes = []
    for perm in ANDROID_PERMS:
        if perm not in s:
            s = re.sub(r"(\s*)<application", rf'\1<uses-permission android:name="{perm}" />\1<application', s, count=1)
            changes.append(perm)
    # flutter create sätter appens namn till projektnamnet med liten bokstav.
    if 'android:label="korgrundan"' in s:
        s = s.replace('android:label="korgrundan"', 'android:label="Korgrundan"')
        changes.append("appnamn Korgrundan")
    if allow_http and "usesCleartextTraffic" not in s:
        s = s.replace("<application", '<application\n        android:usesCleartextTraffic="true"', 1)
        changes.append("usesCleartextTraffic")
    path.write_text(s, encoding="utf-8")
    return changes


def patch_gradle(android_dir: Path) -> list[str]:
    """flutter_secure_storage kräver minSdk 23."""
    for name in ("build.gradle.kts", "build.gradle"):
        p = android_dir / "app" / name
        if not p.exists():
            continue
        s = p.read_text(encoding="utf-8")
        if "maxOf(flutter.minSdkVersion, 23)" in s or "Math.max(flutter.minSdkVersion, 23)" in s:
            return []
        if name.endswith(".kts"):
            new = re.sub(r"minSdk\s*=\s*flutter\.minSdkVersion", "minSdk = maxOf(flutter.minSdkVersion, 23)", s)
        else:
            new = re.sub(
                r"minSdk(Version)?\s*=?\s*flutter\.minSdkVersion",
                r"minSdkVersion Math.max(flutter.minSdkVersion, 23)",
                s,
            )
        if new != s:
            p.write_text(new, encoding="utf-8")
            return [f"{name}: minSdk >= 23"]
        print(f"  OBS: hittade inte minSdk i {p} – kontrollera att den är minst 23.")
    return []


def patch_plist(path: Path, allow_http: bool) -> list[str]:
    s = path.read_text(encoding="utf-8")
    changes = []
    add = ""
    if "NSLocationWhenInUseUsageDescription" not in s:
        add += f"\t<key>NSLocationWhenInUseUsageDescription</key>\n\t<string>{LOCATION_TEXT}</string>\n"
        changes.append("NSLocationWhenInUseUsageDescription")
    if allow_http and "NSAppTransportSecurity" not in s:
        add += (
            "\t<key>NSAppTransportSecurity</key>\n\t<dict>\n"
            "\t\t<key>NSAllowsLocalNetworking</key>\n\t\t<true/>\n\t</dict>\n"
        )
        changes.append("NSAllowsLocalNetworking")
    if add:
        idx = s.rfind("</dict>")
        if idx < 0:
            raise SystemExit(f"Hittar inte </dict> i {path}")
        s = s[:idx] + add + s[idx:]
        path.write_text(s, encoding="utf-8")
    return changes


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--allow-http", action="store_true", help="tillåt okrypterad http (endast test)")
    ap.add_argument("--root", type=Path, default=ROOT)
    args = ap.parse_args()
    root: Path = args.root

    manifest = root / "android" / "app" / "src" / "main" / "AndroidManifest.xml"
    plist = root / "ios" / "Runner" / "Info.plist"
    if not manifest.exists() and not plist.exists():
        sys.exit("Hittar varken android/ eller ios/. Kör först: flutter create --platforms=android,ios .")
    if manifest.exists():
        print("Android:", patch_manifest(manifest, args.allow_http) + patch_gradle(root / "android") or "redan klart")
    if plist.exists():
        print("iOS:", patch_plist(plist, args.allow_http) or "redan klart")


if __name__ == "__main__":
    main()
