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
    # Notiser om nya ärenden (Android 13+ frågar personen första gången).
    "android.permission.POST_NOTIFICATIONS",
]
LOCATION_TEXT = (
    "Din position används för att räkna ut i vilken ordning korgarna ska tömmas, för att visa dig på kartan "
    "och för att placera ärenden du rapporterar."
)
CAMERA_TEXT = "Kameran används för att ta bilder till ärenden. Fotografera inte personer eller registreringsskyltar."
PHOTOS_TEXT = "Bilder används bara till ärenden som du själv väljer att rapportera."
# flutter_local_notifications kräver "desugaring" i Android-bygget.
DESUGAR_LIB = "com.android.tools:desugar_jdk_libs:2.1.4"
# Lägsta compileSdk: flutter_local_notifications och androidx.core 1.19 kräver 37.
MIN_COMPILE_SDK = 37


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


def patch_compile_sdk(android_dir: Path) -> list[str]:
    """flutter_local_notifications och androidx.core 1.19 kräver compileSdk 37 eller senare.

    Bara compileSdk höjs (vilka API:er som går att bygga mot). targetSdk och minSdk är oförändrade.
    """
    for name in ("build.gradle.kts", "build.gradle"):
        p = android_dir / "app" / name
        if not p.exists():
            continue
        s = p.read_text(encoding="utf-8")
        if f"flutter.compileSdkVersion, {MIN_COMPILE_SDK})" in s:
            return []
        if name.endswith(".kts"):
            new = re.sub(
                r"compileSdk\s*=\s*flutter\.compileSdkVersion",
                f"compileSdk = maxOf(flutter.compileSdkVersion, {MIN_COMPILE_SDK})",
                s,
            )
        else:
            new = re.sub(
                r"compileSdk(Version)?\s*=?\s*flutter\.compileSdkVersion",
                f"compileSdkVersion Math.max(flutter.compileSdkVersion, {MIN_COMPILE_SDK})",
                s,
            )
        if new != s:
            p.write_text(new, encoding="utf-8")
            return [f"{name}: compileSdk >= {MIN_COMPILE_SDK}"]
        print(f"  OBS: hittade inte compileSdk i {p} – kontrollera att den är minst {MIN_COMPILE_SDK}.")
    return []


def patch_desugaring(android_dir: Path) -> list[str]:
    """flutter_local_notifications (notiser om ärenden) kräver core library desugaring."""
    for name in ("build.gradle.kts", "build.gradle"):
        p = android_dir / "app" / name
        if not p.exists():
            continue
        s = p.read_text(encoding="utf-8")
        if "desugar_jdk_libs" in s:
            return []
        kts = name.endswith(".kts")
        flag = "isCoreLibraryDesugaringEnabled = true" if kts else "coreLibraryDesugaringEnabled true"
        new, n = re.subn(r"compileOptions\s*\{", "compileOptions {\n        " + flag, s, count=1)
        if n == 0:
            print(f"  OBS: hittade inte compileOptions i {p} – lägg in desugaring för hand (se README).")
            return []
        dep = f'coreLibraryDesugaring("{DESUGAR_LIB}")' if kts else f"coreLibraryDesugaring '{DESUGAR_LIB}'"
        new += f"\ndependencies {{\n    {dep}\n}}\n"
        p.write_text(new, encoding="utf-8")
        return [f"{name}: desugaring"]
    return []


def patch_app_delegate(path: Path) -> list[str]:
    """iOS: notiser ska visas även när appen är öppen (flutter_local_notifications)."""
    if not path.exists():
        return []
    s = path.read_text(encoding="utf-8")
    if "UNUserNotificationCenter" in s:
        return []
    line = "    UNUserNotificationCenter.current().delegate = self as? UNUserNotificationCenterDelegate\n"
    new, n = re.subn(r"(didFinishLaunchingWithOptions[^{]*\{\n)", lambda m: m.group(1) + line, s, count=1)
    if n == 0:
        print(f"  OBS: hittade inte didFinishLaunchingWithOptions i {path} – lägg in notisraden för hand.")
        return []
    if "import UserNotifications" not in new:
        new = new.replace("import UIKit", "import UIKit\nimport UserNotifications", 1)
    path.write_text(new, encoding="utf-8")
    return ["AppDelegate: notiser"]


def patch_plist(path: Path, allow_http: bool) -> list[str]:
    s = path.read_text(encoding="utf-8")
    changes = []
    add = ""
    if "NSLocationWhenInUseUsageDescription" not in s:
        add += f"\t<key>NSLocationWhenInUseUsageDescription</key>\n\t<string>{LOCATION_TEXT}</string>\n"
        changes.append("NSLocationWhenInUseUsageDescription")
    if "NSCameraUsageDescription" not in s:
        add += f"\t<key>NSCameraUsageDescription</key>\n\t<string>{CAMERA_TEXT}</string>\n"
        changes.append("NSCameraUsageDescription")
    if "NSPhotoLibraryUsageDescription" not in s:
        add += f"\t<key>NSPhotoLibraryUsageDescription</key>\n\t<string>{PHOTOS_TEXT}</string>\n"
        changes.append("NSPhotoLibraryUsageDescription")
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
        android = (
            patch_manifest(manifest, args.allow_http)
            + patch_gradle(root / "android")
            + patch_compile_sdk(root / "android")
            + patch_desugaring(root / "android")
        )
        print("Android:", android or "redan klart")
    if plist.exists():
        ios = patch_plist(plist, args.allow_http) + patch_app_delegate(root / "ios" / "Runner" / "AppDelegate.swift")
        print("iOS:", ios or "redan klart")


if __name__ == "__main__":
    main()
