#!/usr/bin/env python3
"""Fetch a verified, project-local Go toolchain. Does not install Homebrew packages."""
import hashlib
import json
import pathlib
import platform
import subprocess
import tarfile

root = pathlib.Path(__file__).resolve().parent.parent
lock = json.loads((root / "upstream.lock.json").read_text())
tools = root / ".tools"
tools.mkdir(exist_ok=True)
arch = "arm64" if platform.machine() == "arm64" else "amd64"
version = lock["go"]["version"]
filename = f"go{version}.darwin-{arch}.tar.gz"
checksum = lock["go"].get(f"darwin-{arch}")
if not checksum:
    manifest = subprocess.check_output([
        "/usr/bin/curl", "-fLsS", "--retry", "2", "--max-time", "60",
        "https://go.dev/dl/?mode=json&include=all"
    ])
    releases = json.loads(manifest)
    checksum = next(f["sha256"] for r in releases if r["version"] == f"go{version}"
                    for f in r["files"] if f["filename"] == filename)
binary = tools / "go/bin/go"
if binary.exists() and f"go{version}" in subprocess.check_output([str(binary), "version"], text=True):
    print(binary)
    raise SystemExit(0)
archive = tools / filename
if not archive.exists() or hashlib.sha256(archive.read_bytes()).hexdigest() != checksum:
    for base in ("https://dl.google.com/go", "https://mirrors.aliyun.com/golang"):
        result = subprocess.run(["/usr/bin/curl", "--http1.1", "-fLsS", "--connect-timeout", "10",
                                 "--max-time", "180", f"{base}/{filename}", "-o", str(archive)])
        if result.returncode == 0:
            break
    else:
        raise SystemExit("Unable to download Go. Install the pinned Go version and try again.")
if hashlib.sha256(archive.read_bytes()).hexdigest() != checksum:
    raise SystemExit("Go archive checksum mismatch; refusing to extract.")
with tarfile.open(archive) as bundle:
    for member in bundle.getmembers():
        resolved = (tools / member.name).resolve()
        if not resolved.is_relative_to(tools.resolve()):
            raise SystemExit("Unsafe archive path")
    bundle.extractall(tools, filter="data")
print(binary)
