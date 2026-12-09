#!/usr/bin/env python3
"""Package only project source and public engine dependencies, never runtime data."""
import pathlib
import stat
import zipfile
import json
import hashlib

root = pathlib.Path(__file__).resolve().parent.parent
destination = root / "dist/Mole-Source.zip"
def write(archive, path, name):
    if path.is_symlink():
        info = zipfile.ZipInfo(str(name))
        info.create_system = 3
        info.external_attr = (stat.S_IFLNK | 0o777) << 16
        archive.writestr(info, str(path.readlink()))
    elif path.is_file():
        archive.write(path, str(name))

with zipfile.ZipFile(destination, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=6) as archive:
    for name in ("Package.swift", "README.md", "LICENSE", "THIRD_PARTY_NOTICES.md", "upstream.lock.json", ".gitignore"):
        write(archive, root / name, pathlib.Path("Mole-Source") / name)
    for folder in ("Sources", "Tests", "Resources", "Engine", "scripts", "docs", "upstream/Mole"):
        for path in sorted((root / folder).rglob("*")):
            if ".git" in path.relative_to(root).parts or path.name == ".DS_Store" or "__pycache__" in path.parts:
                continue
            write(archive, path, pathlib.Path("Mole-Source") / path.relative_to(root))
    # Public downloaded module source and license texts accompany the Go binaries.
    dependency_root = root / ".build/go-mod"
    if dependency_root.is_dir():
        for path in sorted(dependency_root.rglob("*")):
            write(archive, path, pathlib.Path("Mole-Source/dependencies/go-mod") / path.relative_to(dependency_root))
print(destination)
manifest_path = root / "dist/build-info.json"
if manifest_path.exists():
    manifest = json.loads(manifest_path.read_text())
    manifest.setdefault("artifacts", {})[destination.name] = {"bytes": destination.stat().st_size, "sha256": hashlib.sha256(destination.read_bytes()).hexdigest()}
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")
