#!/usr/bin/env python3
"""Record and verify release build inputs without copying their contents."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
DIRECTORIES = ("Presenca", "PrometheusMac", "PrometheusLiveActivity", "Presenca.xcodeproj")
ROOT_FILES = ("Info.plist", "PrometheusLiveActivity-Info.plist")
RELEASE_FILES = ("archive.sh", "source-manifest.py", "check-artifact.py", "ExportOptions.plist", "UploadInternal.plist")
FORBIDDEN_SUFFIXES = {".m4a", ".mov", ".mp4", ".wav", ".mp3", ".aac", ".aif", ".aiff", ".flac", ".caf", ".sqlite", ".key", ".p8", ".p12", ".mobileprovision", ".provisionprofile", ".ipa"}
MAX_FILE = 64 * 1024 * 1024
MAX_MANIFEST = 8 * 1024 * 1024


class ManifestError(Exception):
    pass


def digest(records):
    return hashlib.sha256(json.dumps(records, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def inventory(root):
    paths = []
    if (root / "Release").is_symlink() or not (root / "Release").is_dir():
        raise ManifestError("invalid_release_directory")
    for name in DIRECTORIES:
        directory = root / name
        if directory.is_symlink() or not directory.is_dir():
            raise ManifestError("invalid_source_directory")
        for parent, directories, files in os.walk(directory, followlinks=False):
            directories[:] = sorted(d for d in directories if d != "xcuserdata")
            for child in directories:
                if (Path(parent) / child).is_symlink():
                    raise ManifestError("source_symlink")
            paths.extend(Path(parent) / f for f in files if f != ".DS_Store")
    paths.extend(root / name for name in ROOT_FILES)
    paths.extend(root / "Release" / name for name in RELEASE_FILES)
    records = []
    for path in sorted(paths):
        if path.is_symlink() or not path.is_file() or path.suffix.lower() in FORBIDDEN_SUFFIXES or path.name.startswith(".env"):
            raise ManifestError("unsafe_build_input")
        before = path.stat()
        if before.st_size > MAX_FILE:
            raise ManifestError("oversized_build_input")
        sha = hashlib.sha256()
        with path.open("rb") as stream:
            for chunk in iter(lambda: stream.read(1024 * 1024), b""):
                sha.update(chunk)
        after = path.stat()
        if (before.st_size, before.st_mtime_ns, before.st_ino) != (after.st_size, after.st_mtime_ns, after.st_ino):
            raise ManifestError("input_changed_while_hashing")
        records.append({"path": path.relative_to(root).as_posix(), "byteCount": after.st_size, "sha256": sha.hexdigest()})
    if not records or len(records) > 50_000:
        raise ManifestError("invalid_inventory_count")
    return sorted(records, key=lambda item: item["path"])


def git_metadata(root):
    try:
        def git(*args):
            return subprocess.check_output(["git", "-C", str(root), *args], text=True, stderr=subprocess.DEVNULL).strip()
        if Path(git("rev-parse", "--show-toplevel")).resolve() != root:
            raise ManifestError("wrong_git_root")
        return {"commit": git("rev-parse", "HEAD"), "branch": git("branch", "--show-current") or None,
                "workingTreeDirty": bool(git("status", "--porcelain"))}
    except (OSError, subprocess.CalledProcessError):
        return {"commit": None, "branch": None, "workingTreeDirty": None}


def capture(root, platform, build, toolchain=None):
    if platform not in ("ios", "mac") or not re.fullmatch(r"[1-9][0-9]{0,3}", build):
        raise ManifestError("invalid_release_identity")
    records = inventory(root)
    return {"schemaVersion": 1, "platform": platform, "build": build, "configuration": "Release",
            "capturedAtUTC": datetime.now(timezone.utc).isoformat(), "toolchain": toolchain,
            "repository": git_metadata(root), "sourceDigest": digest(records), "files": records}


def validate(document):
    if not isinstance(document, dict) or type(document.get("schemaVersion")) is not int or document["schemaVersion"] != 1:
        raise ManifestError("unknown_manifest")
    if document.get("platform") not in ("ios", "mac") or not isinstance(document.get("build"), str) or not re.fullmatch(r"[1-9][0-9]{0,3}", document["build"]):
        raise ManifestError("invalid_release_identity")
    if document.get("configuration") != "Release":
        raise ManifestError("invalid_release_configuration")
    files = document.get("files")
    if not isinstance(files, list) or not 0 < len(files) <= 50_000:
        raise ManifestError("invalid_inventory_count")
    names = []
    for item in files:
        if not isinstance(item, dict) or set(item) != {"path", "byteCount", "sha256"}:
            raise ManifestError("invalid_inventory_entry")
        name = item["path"]
        if not isinstance(name, str) or not name or "\\" in name or PurePosixPath(name).is_absolute() or ".." in PurePosixPath(name).parts:
            raise ManifestError("unsafe_inventory_path")
        if str(PurePosixPath(name)) != name or type(item["byteCount"]) is not int or not 0 <= item["byteCount"] <= MAX_FILE:
            raise ManifestError("invalid_inventory_entry")
        if not isinstance(item["sha256"], str) or not re.fullmatch(r"[0-9a-f]{64}", item["sha256"]):
            raise ManifestError("invalid_inventory_hash")
        names.append(name)
    if len(names) != len(set(names)) or names != sorted(names) or document.get("sourceDigest") != digest(files):
        raise ManifestError("ambiguous_inventory")


def verify(root, document):
    validate(document)
    # Compare the complete inventory, detecting new files as well as edits or
    # removals. Comparing only entries from the old manifest would miss additions.
    if inventory(root) != document["files"]:
        raise ManifestError("source_changed_since_capture")


def write_new(document, destination, root):
    resolved = destination.resolve()
    for name in DIRECTORIES:
        if resolved.is_relative_to(root / name):
            raise ManifestError("manifest_inside_build_inputs")
    destination.parent.mkdir(parents=True, exist_ok=True)
    if len(json.dumps(document).encode()) > MAX_MANIFEST:
        raise ManifestError("oversized_manifest")
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=destination.parent, delete=False) as stream:
            temporary = Path(stream.name)
            json.dump(document, stream, ensure_ascii=False, indent=2)
            stream.write("\n"); stream.flush(); os.fsync(stream.fileno())
        os.link(temporary, destination)  # Atomic publication, refusing overwrite.
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=ROOT)
    commands = parser.add_subparsers(dest="command", required=True)
    create = commands.add_parser("capture")
    create.add_argument("--platform", required=True, choices=["ios", "mac"])
    create.add_argument("--build", required=True)
    create.add_argument("--toolchain")
    create.add_argument("--output", type=Path, required=True)
    check = commands.add_parser("verify")
    check.add_argument("manifest", type=Path)
    args = parser.parse_args()
    try:
        root = args.root.resolve(strict=True)
        if args.command == "capture":
            document = capture(root, args.platform, args.build, args.toolchain)
            write_new(document, args.output, root)
        else:
            if args.manifest.is_symlink() or not args.manifest.is_file() or args.manifest.stat().st_size > MAX_MANIFEST:
                raise ManifestError("unsafe_manifest_file")
            document = json.loads(args.manifest.read_text())
            verify(root, document)
        print(json.dumps({"sourceMatches": True, "platform": document["platform"], "build": document["build"],
                          "sourceDigest": document["sourceDigest"], "fileCount": len(document["files"])}))
        return 0
    except (OSError, ValueError, ManifestError):
        print("Não foi possível comprovar a fonte da entrega. Preserve o manifesto e confira alterações, arquivos e identidade do build.", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
