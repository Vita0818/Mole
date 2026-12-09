#!/usr/bin/env python3
"""Build a self-contained Mole.app, with optional Apple signing and installer."""
import argparse
import json
import os
import pathlib
import shutil
import subprocess
import sys
import hashlib
import plistlib
import platform
from datetime import datetime

root = pathlib.Path(__file__).resolve().parent.parent
os.environ.setdefault("CLANG_MODULE_CACHE_PATH", str(root / ".build/clang-module-cache"))
os.environ.setdefault("SWIFTPM_MODULECACHE_OVERRIDE", str(root / ".build/swift-module-cache"))
parser = argparse.ArgumentParser()
parser.add_argument("--skip-engine", action="store_true", help="Reuse the already compiled, pinned engine")
parser.add_argument("--debug", action="store_true")
parser.add_argument("--sign-identity", default=os.environ.get("MOLE_CODESIGN_IDENTITY", "-"),
                    help="Apple code-signing identity (default: ad-hoc local build)")
parser.add_argument("--installer", action="store_true", help="Also build a component installer for /Applications")
args = parser.parse_args()
if not args.skip_engine:
    subprocess.run([sys.executable, str(root / "scripts/build-engine.py")], check=True)
stage = root / ".build/Engine"
for adapter in (root / "Engine").glob("*.sh"):
    shutil.copy2(adapter, stage / adapter.name)
shutil.copy2(root / "upstream.lock.json", stage / "upstream.lock.json")
configuration = "debug" if args.debug else "release"
swift = ["/usr/bin/swift", "build", "--disable-sandbox", "--scratch-path", str(root / ".build/swift"),
         "--cache-path", str(root / ".build/swift-cache"), "--config-path", str(root / ".build/swift-config"),
         "--security-path", str(root / ".build/swift-security"), "-c", configuration]
if configuration == "release":
    swift += ["-debug-info-format", "none"]
subprocess.run(swift, cwd=root, check=True)
binary_dir = pathlib.Path(subprocess.check_output(swift + ["--show-bin-path"], cwd=root, text=True).strip())
app = root / "dist/Mole.app"
if app.exists():
    shutil.rmtree(app)  # Only this generated application bundle is replaced.
macos = app / "Contents/MacOS"
resources = app / "Contents/Resources"
macos.mkdir(parents=True)
resources.mkdir(parents=True)
shutil.copy2(root / "Resources/Info.plist", app / "Contents/Info.plist")
shutil.copy2(binary_dir / "Mole", macos / "Mole")
shutil.copy2(binary_dir / "MolePrivilegedHelper", macos / "MolePrivilegedHelper")
shutil.copy2(binary_dir / "MolePrivilegeClient", resources / "MolePrivilegeClient")
daemon_plists = app / "Contents/Library/LaunchDaemons"
daemon_plists.mkdir(parents=True)
shutil.copy2(root / "Resources/app.liubai.desktop.maintenance.plist", daemon_plists)
shutil.copytree(stage, resources / "Engine", ignore=shutil.ignore_patterns("*.test"))
shutil.copy2(root / "THIRD_PARTY_NOTICES.md", resources / "THIRD_PARTY_NOTICES.md")
module_cache = root / "dependencies/go-mod" if (root / "dependencies/go-mod").is_dir() else root / ".build/go-mod"
for notice in module_cache.rglob("*"):
    if notice.is_file() and notice.name.lower().startswith(("license", "licence", "copying", "notice")):
        target = resources / "Licenses" / notice.relative_to(module_cache)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(notice, target)
subprocess.run(["/usr/bin/swift", "-module-cache-path", str(root / ".build/icon-module-cache"),
                str(root / "scripts/make-icon.swift"), str(root / ".build/AppIcon.iconset")], check=True)
subprocess.run(["/usr/bin/iconutil", "-c", "icns", str(root / ".build/AppIcon.iconset"),
                "-o", str(resources / "AppIcon.icns")], check=True)
def sign(path, identifier, entitlements=None):
    command = ["/usr/bin/codesign", "--force", "--sign", args.sign_identity, "--identifier", identifier]
    if args.sign_identity != "-":
        command += ["--options", "runtime"]
    if entitlements:
        command += ["--entitlements", str(entitlements)]
    subprocess.run(command + [str(path)], check=True)

for helper, identifier in (("bin/analyze-go", "analyze"), ("bin/status-go", "status"), ("bin/apps-native", "apps-native"), ("process-group", "process-group")):
    sign(resources / "Engine" / helper, "app.liubai.desktop." + identifier)
sign(macos / "MolePrivilegedHelper", "app.liubai.desktop.maintenance")
sign(resources / "MolePrivilegeClient", "app.liubai.desktop.privilege-client")
signature = subprocess.run(["/usr/bin/codesign", "--display", "--verbose=4", str(macos / "MolePrivilegedHelper")],
                           capture_output=True, text=True, check=True).stderr
team = next((line.split("=", 1)[1] for line in signature.splitlines() if line.startswith("TeamIdentifier=")), None)
signed_helper_available = args.sign_identity != "-" and team not in (None, "not set")
if args.sign_identity != "-" and not signed_helper_available:
    raise SystemExit("Persistent helper requires an Apple-issued code-signing identity with a TeamIdentifier.")
if signed_helper_available:
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", "--test-requirement", "anchor apple generic",
                    str(macos / "MolePrivilegedHelper")], check=True)
info_path = app / "Contents/Info.plist"
info = plistlib.loads(info_path.read_bytes())
info["MolePersistentHelperAvailable"] = signed_helper_available
info_path.write_bytes(plistlib.dumps(info))
sign(app, "app.liubai.desktop", root / "Resources/Mole.entitlements.plist")
subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", str(app)], check=True)
subprocess.run(["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", str(app), str(root / "dist/Mole-macOS.zip")], check=True)
if args.installer:
    subprocess.run(["/usr/bin/pkgbuild", "--component", str(app), "--install-location", "/Applications",
                    "--identifier", "app.liubai.desktop.pkg", "--version", info["CFBundleShortVersionString"],
                    str(root / "dist/Mole-Installer.pkg")], check=True)
info = plistlib.loads((root / "Resources/Info.plist").read_bytes())
lock = json.loads((root / "upstream.lock.json").read_text())
archive = root / "dist/Mole-macOS.zip"
manifest = {
    "name": info["CFBundleDisplayName"], "version": info["CFBundleShortVersionString"], "architecture": platform.machine(),
    "minimum_macos": info["LSMinimumSystemVersion"], "upstream_revision": lock["revision"],
    "upstream_source_sha256": lock["source_sha256"],
    "signature": "ad-hoc, verified" if args.sign_identity == "-" else "Apple-issued, verified",
    "signing_team": team, "persistent_maintenance_helper": signed_helper_available,
    "local_patches": {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted((root / "Engine/patches").glob("*.patch"))},
    "built_at": datetime.now().astimezone().isoformat(),
    "artifacts": {archive.name: {"bytes": archive.stat().st_size, "sha256": hashlib.sha256(archive.read_bytes()).hexdigest()}}
}
if args.installer:
    installer = root / "dist/Mole-Installer.pkg"
    manifest["artifacts"][installer.name] = {"bytes": installer.stat().st_size, "sha256": hashlib.sha256(installer.read_bytes()).hexdigest()}
(root / "dist/build-info.json").write_text(json.dumps(manifest, indent=2) + "\n")
print(f"\nBuilt: {app}\nArchive: {root / 'dist/Mole-macOS.zip'}")
