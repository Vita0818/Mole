#!/usr/bin/env python3
"""Build the pinned Mole engine from source, entirely inside the project."""
import json
import os
import pathlib
import shutil
import subprocess
import sys
import runpy
import platform

root = pathlib.Path(__file__).resolve().parent.parent
source = root / "upstream/Mole"
lock = json.loads((root / "upstream.lock.json").read_text())
revision = lock["revision"]
digest = runpy.run_path(str(root / "scripts/source-integrity.py"))["source_digest"](source)
if digest != lock["source_sha256"]:
    raise SystemExit("Upstream source differs from the pinned snapshot; review and pin it before building.")
subprocess.run([sys.executable, str(root / "scripts/bootstrap-go.py")], check=True)
go = root / ".tools/go/bin/go"
stage = root / ".build/Engine"
stage.mkdir(parents=True, exist_ok=True)
for folder in ("bin", "lib"):
    shutil.copytree(source / folder, stage / folder, dirs_exist_ok=True)
for filename in ("mole", "mo", "LICENSE", "TRADEMARK.md"):
    shutil.copy2(source / filename, stage / filename)
for adapter in (root / "Engine").glob("*.sh"):
    shutil.copy2(adapter, stage / adapter.name)
shutil.copy2(root / "upstream.lock.json", stage / "upstream.lock.json")
env = dict(os.environ)
env.update(GOCACHE=str(root / ".build/go-cache"), GOPATH=str(root / ".build/gopath"),
           GOMODCACHE=str(root / ".build/go-mod"), CGO_ENABLED="0", GOTOOLCHAIN="local", GOOS="darwin")
env["GOPROXY"] = "https://proxy.golang.org,https://goproxy.cn,direct"
if (root / "dependencies/go-mod").is_dir():
    env["GOMODCACHE"] = str(root / "dependencies/go-mod")
build_source = root / ".build/go-adapter-source"
shutil.copytree(source, build_source, dirs_exist_ok=True, ignore=shutil.ignore_patterns(".git", ".DS_Store"))
for patch in sorted((root / "Engine/patches").glob("*.patch")):
    # The vendor snapshot remains immutable. Local fixes are reviewed patches
    # applied afresh to the build copy, with no fuzzy context matching.
    subprocess.run(["/usr/bin/patch", "-p1", "-F", "0", "--batch", "--forward", "-i", str(patch)],
                   cwd=build_source, check=True)
# Shell patches, like Go patches, apply only to generated build copies.
for folder in ("bin", "lib"):
    shutil.copytree(build_source / folder, stage / folder, dirs_exist_ok=True)
for adapter in (root / "Engine").glob("analyze_*.go"):
    shutil.copy2(adapter, build_source / "cmd/analyze" / ("gui_adapter_" + adapter.name))
# Remove the previous generated filename after migrating to multiple adapters.
(build_source / "cmd/analyze/gui_adapter.go").unlink(missing_ok=True)
for name in ("analyze", "status"):
    print(f"Building Mole {name} from {revision[:12]}…", flush=True)
    subprocess.run([str(go), "build", "-trimpath", "-ldflags=-s -w", "-o", str(stage / f"bin/{name}-go"), f"./cmd/{name}"],
                   cwd=build_source, env=env, check=True)
subprocess.run(["/usr/bin/clang", "-mmacosx-version-min=14.0", "-O2", str(root / "Engine/process-group.c"),
                "-lproc", "-o", str(stage / "process-group")], check=True)
# Export the owning protection function's exact regexes; the native read-only
# first list must not maintain a separate copy of uninstall policy.
policy = subprocess.check_output(["/bin/bash", "-c", 'source "$1"; _ensure_uninstall_regex; printf "%s\\0%s\\0" "$APPLE_UNINSTALLABLE_REGEX" "$SYSTEM_CRITICAL_REGEX"',
                                  "mole-list-policy", str(build_source / "lib/core/app_protection.sh")],
                                 env=dict(os.environ, MOLE_TEST_NO_AUTH="1"))
allowed, protected, _ = policy.decode().split("\0")
(stage / "app-list-policy.json").write_text(json.dumps(dict(allowed=allowed, protected=protected)))
subprocess.run(["/usr/bin/swiftc", "-O", "-module-cache-path", str(root / ".build/swift-module-cache"),
                "-target", f"{platform.machine()}-apple-macosx14.0", str(root / "Engine/app-inventory.swift"),
                "-o", str(stage / "bin/apps-native")], check=True)
print(stage)
