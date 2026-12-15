#!/usr/bin/env python3
"""Instala compilaciones Debug de Mochila en dispositivos físicos."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
APPS = ("libreta", "lienzo", "lecturas")


def adb_path():
    sdk = os.getenv("ANDROID_HOME") or os.getenv("ANDROID_SDK_ROOT")
    for root in (sdk, Path.home() / "Library/Android/sdk", Path.home() / "Android/Sdk"):
        if root and (Path(root) / "platform-tools/adb").is_file():
            return str(Path(root) / "platform-tools/adb")
    return shutil.which("adb")


def ipads(data):
    for item in data["result"]["devices"]:
        hw = item["hardwareProperties"]
        link = item["connectionProperties"]
        if hw.get("deviceType") == "iPad" and link.get("pairingState") == "paired" and hw.get("udid"):
            yield dict(platform="ipad", id=item["identifier"], udid=hw["udid"],
                       name=item["deviceProperties"]["name"])


def androids(output):
    for line in output.splitlines():
        fields = line.split()
        if len(fields) < 2 or fields[1] != "device" or fields[0].startswith("emulator-"):
            continue
        name = next((x[6:] for x in fields if x.startswith("model:")), fields[0])
        yield dict(platform="android", id=fields[0], name=name.replace("_", " "))


def discover(platform):
    devices, warnings = [], []
    if platform != "android":
        try:
            with tempfile.TemporaryDirectory() as tmp:
                dest = Path(tmp) / "devices.json"
                subprocess.run(["xcrun", "devicectl", "list", "devices", "--json-output", dest],
                               stdout=subprocess.DEVNULL, check=True)
                devices.extend(ipads(json.loads(dest.read_text())))
        except (OSError, subprocess.CalledProcessError, ValueError, KeyError) as err:
            warnings.append(f"Revisá Xcode y devicectl ({err})")
    if platform != "ipad":
        try:
            devices.extend(androids(subprocess.check_output([adb_path() or "adb", "devices", "-l"], text=True)))
        except (OSError, subprocess.CalledProcessError) as err:
            warnings.append(f"Revisá Android SDK Platform Tools ({err})")
    return devices, warnings


def choose(label, options):
    for i, option in enumerate(options, 1):
        print(f"{i}. {option}", file=sys.stderr)
    while True:
        print(label, end=" > ", file=sys.stderr, flush=True)
        answer = input().strip()
        if answer in map(str, range(1, len(options) + 1)):
            return int(answer) - 1


def select(devices, identifier, interactive):
    if identifier:
        devices = [d for d in devices if identifier in (d["id"], d.get("udid"))]
    if not devices:
        raise ValueError("Sin dispositivo compatible. Desbloqueá y vinculá el iPad o autorizá la depuración USB de Android.")
    if len(devices) == 1:
        return devices[0]
    if not interactive:
        raise ValueError("Hay varios dispositivos. Usá --device ID con un ID de --list.")
    return devices[choose("Dispositivo", [f"{d['name']} ({d['id']})" for d in devices])]


def signing_team(value, interactive):
    path = ROOT / ".ipad-team"
    team = value or os.getenv("DEVELOPMENT_TEAM") or (path.read_text().strip() if path.exists() else "")
    if not team and interactive:
        team = input("Team ID de Xcode (Signing & Capabilities) > ").strip()
    if not re.fullmatch("[A-Z0-9]{10}", team):
        raise ValueError("Indicá el Team ID de Xcode con --team o en .ipad-team (10 caracteres).")
    return team


def run(*args, cwd=ROOT):
    subprocess.run(args, cwd=cwd, stdout=sys.stderr, check=True)


def install(app, device, team, tmp):
    folder = ROOT / app
    if device["platform"] == "android":
        android = folder / "android"
        run("sh", "gradlew", ":app:assembleDebug", cwd=android)
        apk = android / "app/build/outputs/apk/debug/app-debug.apk"
        run(adb_path(), "-s", device["id"], "install", "-r", apk)
        return
    name = app.capitalize()
    scheme = name + "Pad"
    out = tmp / app
    extra = []
    if app == "lienzo":
        # Personal teams cannot sign App Groups.
        empty = tmp / "empty.entitlements"
        empty.write_bytes(plistlib.dumps({}))
        extra.append(f"CODE_SIGN_ENTITLEMENTS={empty}")
    run("make", "project", cwd=folder)
    run("xcodebuild", "-project", folder / f"App/{name}.xcodeproj", "-scheme", scheme,
        "-configuration", "Debug", "-derivedDataPath", out, "-destination", "platform=iOS,id=" + device["udid"],
        "-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration", "DEVELOPMENT_TEAM=" + team,
        "CODE_SIGN_STYLE=Automatic", "CODE_SIGN_IDENTITY=Apple Development", *extra, "build", "-quiet")
    run("xcrun", "devicectl", "device", "install", "app", "--device", device["id"],
        out / f"Build/Products/Debug-iphoneos/{scheme}.app")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", nargs="?", choices=(*APPS, "all"))
    parser.add_argument("--platform", choices=("ipad", "android"))
    parser.add_argument("--device", help="ID de --list o UDID de iPad")
    parser.add_argument("--team", help="Team ID de Apple")
    parser.add_argument("--list", action="store_true", help="Listar dispositivos y salir")
    parser.add_argument("--json", action="store_true", help="Sin preguntas, resultado JSON en stdout")
    parser.add_argument("--dry-run", action="store_true", help="Mostrar destino sin compilar ni instalar")
    args = parser.parse_args()
    interactive = sys.stdin.isatty() and not args.json
    devices, warnings = discover(args.platform)
    result = dict(devices=devices, warnings=warnings, installed=[])
    if not args.json:
        for warning in warnings:
            print(warning, file=sys.stderr)
    try:
        if args.list:
            if not args.json:
                for d in devices:
                    print(d["platform"], d["id"], d["name"])
                if not devices:
                    print("Sin dispositivos disponibles.")
        else:
            device = select(devices, args.device, interactive)
            app = args.app
            if not app:
                if not interactive:
                    raise ValueError("Indicá libreta, lienzo, lecturas o all.")
                app = (*APPS, "all")[choose("Aplicación", [*APPS, "Todas"])]
            apps = APPS if app == "all" else (app,)
            result.update(device=device, apps=apps, dry_run=args.dry_run)
            print(f"{', '.join(apps)} → {device['name']} ({device['id']})", file=sys.stderr)
            if not args.dry_run:
                team = signing_team(args.team, interactive) if device["platform"] == "ipad" else None
                with tempfile.TemporaryDirectory(prefix="mochila-") as tmp:
                    for app in apps:
                        install(app, device, team, Path(tmp))
                        result["installed"].append(app)
                        print(f"Instalada {app}", file=sys.stderr)
    except (ValueError, OSError, subprocess.CalledProcessError, EOFError) as err:
        result["error"] = str(err) or "Operación cancelada"
        if not args.json:
            print(result["error"], file=sys.stderr)
    result["ok"] = "error" not in result
    if args.json:
        print(json.dumps(result, ensure_ascii=False))
    return 0 if result["ok"] else 1


if __name__ == "__main__":
    sys.exit(main())
