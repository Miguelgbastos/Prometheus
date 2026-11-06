import copy
import importlib.util
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).with_name("source-manifest.py")
spec = importlib.util.spec_from_file_location("source_manifest", SCRIPT)
manifest = importlib.util.module_from_spec(spec)
spec.loader.exec_module(manifest)


class SourceManifestTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="prometheus-source-fixture-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name).resolve()
        for name in manifest.DIRECTORIES:
            folder = self.root / name
            folder.mkdir()
            (folder / "sample.swift").write_text("original source")
        (self.root / "Release").mkdir()
        for name in manifest.ROOT_FILES:
            (self.root / name).write_text("source metadata")
        for name in manifest.RELEASE_FILES:
            (self.root / "Release" / name).write_text("release tool")

    def capture(self):
        return manifest.capture(self.root, "mac", "10", "Xcode fixture")

    def test_round_trip_has_relative_paths_and_no_source_content(self):
        document = self.capture()
        manifest.verify(self.root, document)
        encoded = json.dumps(document)
        self.assertNotIn(str(self.root), encoded)
        self.assertNotIn("original source", encoded)
        self.assertTrue(document["files"])

    def test_edits_additions_and_removals_are_detected(self):
        document = self.capture()
        path = self.root / "Presenca/sample.swift"
        path.write_text("modified source")  # Same length, different bytes.
        with self.assertRaises(manifest.ManifestError):
            manifest.verify(self.root, document)
        path.write_text("original source")
        added = self.root / "Presenca/added.swift"
        added.write_text("new untracked source")
        with self.assertRaises(manifest.ManifestError):
            manifest.verify(self.root, document)
        added.unlink()
        path.unlink()
        with self.assertRaises(manifest.ManifestError):
            manifest.verify(self.root, document)

    def test_local_user_state_and_docs_are_not_build_inputs(self):
        document = self.capture()
        state = self.root / "Presenca.xcodeproj/xcuserdata/user"
        state.mkdir(parents=True)
        (state / "private-state").write_text("user state")
        (self.root / "Presenca/.DS_Store").write_bytes(b"finder")
        (self.root / "README.md").write_text("updated documentation")
        manifest.verify(self.root, document)

    def test_assets_and_package_resolution_are_included(self):
        assets = self.root / "Presenca/Assets.xcassets/icon.imageset"
        assets.mkdir(parents=True)
        (assets / "icon.png").write_bytes(b"synthetic image bytes")
        resolved = self.root / "Presenca.xcodeproj/project.xcworkspace/xcshareddata/swiftpm"
        resolved.mkdir(parents=True)
        (resolved / "Package.resolved").write_text('{"pins": []}')
        document = self.capture()
        paths = {x["path"] for x in document["files"]}
        self.assertIn("Presenca/Assets.xcassets/icon.imageset/icon.png", paths)
        self.assertIn("Presenca.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved", paths)

    def test_symlink_file_or_directory_is_refused(self):
        target = self.root / "outside"
        target.write_text("do not read as source")
        link = self.root / "Presenca/link.swift"
        link.symlink_to(target)
        with self.assertRaises(manifest.ManifestError):
            self.capture()
        link.unlink()
        link.symlink_to(self.root / "Release", target_is_directory=True)
        with self.assertRaises(manifest.ManifestError):
            self.capture()

    def test_audio_and_credentials_are_refused(self):
        for name in ["audio.m4a", "capture.mov", "private.p8", "certificate.p12", ".env.local"]:
            with self.subTest(name=name):
                path = self.root / "Presenca" / name
                path.write_bytes(b"synthetic only")
                with self.assertRaises(manifest.ManifestError):
                    self.capture()
                path.unlink()

    def test_unknown_versions_duplicates_and_unsafe_paths_are_refused(self):
        baseline = self.capture()
        for key, value in [("schemaVersion", 2), ("schemaVersion", True), ("configuration", "Debug"), ("build", "0"), ("build", "../10"), ("platform", "watch")]:
            document = copy.deepcopy(baseline)
            document[key] = value
            with self.subTest(key=key, value=value), self.assertRaises(manifest.ManifestError):
                manifest.validate(document)
        for name in ["../secret", "/absolute", "Presenca//source", "Presenca/../source", "Presenca\\source"]:
            document = copy.deepcopy(baseline)
            document["files"][0]["path"] = name
            document["sourceDigest"] = manifest.digest(document["files"])
            with self.subTest(name=name), self.assertRaises(manifest.ManifestError):
                manifest.validate(document)
        duplicate = copy.deepcopy(baseline)
        duplicate["files"].insert(0, duplicate["files"][0])
        duplicate["sourceDigest"] = manifest.digest(duplicate["files"])
        with self.assertRaises(manifest.ManifestError):
            manifest.validate(duplicate)

    def test_bad_hash_size_and_inventory_order_are_refused(self):
        for field, value in [("sha256", "f"), ("sha256", "F" * 64), ("byteCount", True), ("byteCount", -1)]:
            document = self.capture()
            document["files"][0][field] = value
            document["sourceDigest"] = manifest.digest(document["files"])
            with self.subTest(field=field, value=value), self.assertRaises(manifest.ManifestError):
                manifest.validate(document)
        document = self.capture()
        document["files"].reverse()
        document["sourceDigest"] = manifest.digest(document["files"])
        with self.assertRaises(manifest.ManifestError):
            manifest.validate(document)

    def test_atomic_publication_refuses_existing_manifest(self):
        path = self.root / "build/release/manifest.json"
        document = self.capture()
        manifest.write_new(document, path, self.root)
        before = path.read_bytes()
        with self.assertRaises(FileExistsError):
            manifest.write_new(document, path, self.root)
        self.assertEqual(path.read_bytes(), before)
        self.assertEqual(list(path.parent.iterdir()), [path])

    def test_output_cannot_be_hidden_in_source_inputs(self):
        for path in [self.root / "Presenca/manifest.json", self.root / "build/../Presenca/manifest.json"]:
            with self.subTest(path=path.name), self.assertRaises(manifest.ManifestError):
                manifest.write_new(self.capture(), path, self.root)
        self.assertFalse((self.root / "Presenca/manifest.json").exists())

    def test_large_source_file_is_rejected_before_hashing(self):
        with (self.root / "Presenca/large.bin").open("wb") as stream:
            stream.truncate(manifest.MAX_FILE + 1)
        with self.assertRaises(manifest.ManifestError):
            self.capture()

    def test_cli_capture_and_verify_and_sanitized_failure(self):
        destination = self.root / "build/manifest.json"
        prefix = ["python3", str(SCRIPT), "--root", str(self.root)]
        created = subprocess.run([*prefix, "capture", "--platform", "ios", "--build", "7", "--output", str(destination)], text=True, capture_output=True)
        self.assertEqual(created.returncode, 0, created.stderr)
        checked = subprocess.run([*prefix, "verify", str(destination)], text=True, capture_output=True)
        self.assertEqual(checked.returncode, 0, checked.stderr)
        destination.write_text('{"private-field": "private test content"')
        rejected = subprocess.run([*prefix, "verify", str(destination)], text=True, capture_output=True)
        self.assertNotEqual(rejected.returncode, 0)
        self.assertNotIn("private test content", rejected.stderr)
        self.assertNotIn(str(self.root), rejected.stderr)

    def archive_wrapper(self, mutate):
        import os
        shutil.copy(SCRIPT, self.root / "Release/source-manifest.py")
        shutil.copy(SCRIPT.with_name("archive.sh"), self.root / "Release/archive.sh")
        (self.root / "Release/check-artifact.py").write_text('print("synthetic artifact check")\n')
        binary = self.root / "fake-bin"
        binary.mkdir()
        tool = binary / "xcodebuild"
        action = 'printf "changed source" > "'+str(self.root / "Presenca/sample.swift")+'"\n' if mutate else 'echo "synthetic build completed"\n'
        tool.write_text('#!/bin/bash\nif [[ "$1" == "-version" ]]; then echo "Xcode fixture"; exit 0; fi\n'+action)
        tool.chmod(0o700)
        environment = {**os.environ, "PATH": str(binary) + os.pathsep + os.environ["PATH"]}
        return subprocess.run(["bash", str(self.root / "Release/archive.sh"), "mac", "11"], env=environment, capture_output=True, text=True)

    def test_archive_wrapper_stops_if_source_changes_during_build(self):
        result = self.archive_wrapper(mutate=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue((self.root / "build/releases/mac-11/source-manifest.json").is_file())
        self.assertNotIn("synthetic artifact check", result.stdout)

    def test_archive_wrapper_accepts_stable_inputs(self):
        result = self.archive_wrapper(mutate=False)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("synthetic artifact check", result.stdout)
        proof = json.loads((self.root / "build/releases/mac-11/source-verification.log").read_text())
        self.assertTrue(proof["sourceMatches"])


if __name__ == "__main__":
    unittest.main()
