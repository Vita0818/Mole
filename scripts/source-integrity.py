"""Digest a source snapshot, including symlink identities but excluding Git metadata."""
import hashlib
import pathlib

def source_digest(source: pathlib.Path) -> str:
    digest = hashlib.sha256()
    for path in sorted(source.rglob("*")):
        relative = path.relative_to(source)
        if ".git" in relative.parts or path.name == ".DS_Store":
            continue
        if path.is_symlink():
            payload = b"symlink:" + str(path.readlink()).encode()
        elif path.is_file():
            payload = path.read_bytes()
        else:
            continue
        digest.update(str(relative).encode() + b"\0" + hashlib.sha256(payload).digest())
    return digest.hexdigest()
