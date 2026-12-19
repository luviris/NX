"""Offline regression tests for the public-safe privacy and runtime-isolation audit."""
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / ".github" / "scripts"))

import public_privacy_audit as audit


def _make_minimal_public_tree(base: Path):
    (base / "Sources/App/Services").mkdir(parents=True)
    (base / "Sources/App/NativeReader").mkdir(parents=True)
    (base / "Extensions/SafariExtension/Resources").mkdir(parents=True)
    (base / "Extensions/ShareExtension").mkdir(parents=True)
    (base / ".github/workflows").mkdir(parents=True)

    (base / "project.yml").write_text(
        """name: NX
options:
  bundleIdPrefix: org.nx
settings:
  base:
    NX_BUNDLE_IDENTIFIER: "org.nx.app"
    NX_URL_SCHEME: "nx"
    MARKETING_VERSION: "1.0.0"
    CURRENT_PROJECT_VERSION: "1"
    IPHONEOS_DEPLOYMENT_TARGET: "17.0"
targets:
  NX:
    type: application
  NXSafari:
    type: app-extension
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: "$(NX_BUNDLE_IDENTIFIER).safari"
  NXShare:
    type: app-extension
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: "$(NX_BUNDLE_IDENTIFIER).share"
""",
        encoding="utf-8",
    )
    info = {
        "CFBundleDisplayName": "NX",
        "CFBundleIdentifier": "$(PRODUCT_BUNDLE_IDENTIFIER)",
        "CFBundleURLTypes": [{
            "CFBundleURLName": "org.nx.url",
            "CFBundleURLSchemes": ["nx"],
        }],
        "BGTaskSchedulerPermittedIdentifiers": ["$(PRODUCT_BUNDLE_IDENTIFIER).transfer.refresh"],
        "NSPhotoLibraryAddUsageDescription": "允许 NX 保存媒体。",
    }
    (base / "Sources/App/Info.plist").write_bytes(plistlib.dumps(info))
    (base / "Extensions/SafariExtension/Info.plist").write_bytes(plistlib.dumps({
        "CFBundleDisplayName": "NX Safari",
        "CFBundleIdentifier": "$(PRODUCT_BUNDLE_IDENTIFIER)",
        "NXURLScheme": "$(NX_URL_SCHEME)",
    }))
    (base / "Extensions/SafariExtension/Resources/manifest.json").write_text(
        '{"manifest_version": 3, "version": "1.0.0"}\n',
        encoding="utf-8",
    )
    (base / "Extensions/ShareExtension/Info.plist").write_bytes(plistlib.dumps({
        "CFBundleDisplayName": "NX",
        "CFBundleIdentifier": "$(PRODUCT_BUNDLE_IDENTIFIER)",
        "NXURLScheme": "$(NX_URL_SCHEME)",
    }))
    (base / "Sources/App/NXApp.swift").write_text(
        "let t = Bundle.main.object(forInfoDictionaryKey: \"CFBundleURLTypes\")\n",
        encoding="utf-8",
    )
    (base / "Sources/App/Services/KeychainStore.swift").write_text(
        "let id = Bundle.main.bundleIdentifier ?? \"org.nx.app\"\n",
        encoding="utf-8",
    )
    (base / "Sources/App/Services/ContentBlockerManager.swift").write_text(
        "let id = Bundle.main.bundleIdentifier ?? \"org.nx.app\"\n",
        encoding="utf-8",
    )
    (base / ".github/workflows/build-ipa.yml").write_text(
        "if: github.ref == format('refs/tags/v{0}', needs.build-ipa.outputs.app_version)\n"
        "run: python3 -B .github/scripts/update_altstore_source.py\n",
        encoding="utf-8",
    )


def _make_jpeg_with_exif_tag(tag_id: int) -> bytes:
    # Minimal TIFF header (big-endian) with 1 IFD entry
    tiff = b"MM" + struct.pack(">HI", 42, 8) + struct.pack(">H", 1)
    tiff += struct.pack(">HHII", tag_id, 4, 1, 0) + struct.pack(">I", 0)
    app1_payload = b"Exif\x00\x00" + tiff
    app1 = b"\xff\xe1" + struct.pack(">H", len(app1_payload) + 2) + app1_payload
    return b"\xff\xd8" + app1 + b"\xff\xd9"


class PublicPrivacyAuditTests(unittest.TestCase):
    def test_current_repo_passes_shared_audit(self):
        strict = not (ROOT / ".github/public/build-ipa.yml").is_file()
        violations = audit.audit_tree(ROOT, strict_public=strict)
        self.assertEqual(violations, [])

    def test_minimal_public_tree_passes_strict_public(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            _make_minimal_public_tree(base)
            self.assertEqual(audit.audit_tree(base, strict_public=True), [])

    def test_catches_non_nx_identity_and_forbidden_artifacts(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            _make_minimal_public_tree(base)
            (base / "project.yml").write_text(
                (base / "project.yml").read_text(encoding="utf-8").replace("org.nx.app", "org.other.app"),
                encoding="utf-8",
            )
            (base / "INTERNAL_HANDOFF.md").write_text("notes\n", encoding="utf-8")
            (base / "scripts").mkdir()
            (base / "scripts/helper.sh").write_text("#!/bin/bash\n", encoding="utf-8")
            violations = audit.audit_tree(base, strict_public=True)
            joined = "\n".join(violations)
            self.assertIn("org.other.app", joined)
            self.assertIn("INTERNAL_HANDOFF.md", joined)
            self.assertIn("scripts", joined)

    def test_catches_privacy_leaks_and_shared_container_apis(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            _make_minimal_public_tree(base)
            (base / "Sources/App/NativeReader/Leaky.swift").write_text(
                "import WebKit\n"
                "let p = \"/Users/someone/secret\"\n"
                "let ud = UserDefaults(suiteName: \"group.shared\")\n"
                "let mail = \"person@gmail.com\"\n",
                encoding="utf-8",
            )
            (base / "Extensions/ShareExtension/BadShare.swift").write_text(
                "let grp = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: \"group.bad\")\n",
                encoding="utf-8",
            )
            (base / "Extensions/SafariExtension/Resources/manifest.json").write_text(
                '{"manifest_version": 3, "version": "0.9.9"}\n',
                encoding="utf-8",
            )
            violations = audit.audit_tree(base, strict_public=True)
            joined = "\n".join(violations)
            self.assertIn("import WebKit", joined)
            self.assertIn("macOS absolute user path", joined)
            self.assertIn("shared UserDefaults suite", joined)
            self.assertIn("App Group container", joined)
            self.assertIn("manifest.json version", joined)
            self.assertIn("personal email address", joined)

    def test_media_exif_scanner_allows_dimensions_and_blocks_gps_and_camera(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            clean_jpg = base / "clean.jpg"
            clean_jpg.write_bytes(_make_jpeg_with_exif_tag(0xA002))
            self.assertEqual(audit.scan_media_metadata(clean_jpg), [])

            gps_jpg = base / "gps.jpg"
            gps_jpg.write_bytes(_make_jpeg_with_exif_tag(0x8825))
            self.assertTrue(any("GPSInfo" in item for item in audit.scan_media_metadata(gps_jpg)))

            camera_jpg = base / "cam.jpg"
            camera_jpg.write_bytes(_make_jpeg_with_exif_tag(0x0110))
            self.assertTrue(any("Model" in item for item in audit.scan_media_metadata(camera_jpg)))

    def test_git_hygiene_rejects_personal_email_and_multiple_remotes(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            subprocess.run(["git", "init", "-b", "main", str(repo)], check=True, capture_output=True)
            subprocess.run(["git", "-C", str(repo), "config", "user.name", "tester"], check=True)
            subprocess.run(["git", "-C", str(repo), "config", "user.email", "real@gmail.com"], check=True)
            subprocess.run(["git", "-C", str(repo), "remote", "add", "origin", "https://github.com/a/b.git"], check=True)
            subprocess.run(["git", "-C", str(repo), "remote", "add", "extra", "git@alias:a/c.git"], check=True)
            (repo / "a.txt").write_text("hi\n", encoding="utf-8")
            subprocess.run(["git", "-C", str(repo), "add", "a.txt"], check=True)
            subprocess.run(["git", "-C", str(repo), "commit", "-m", "init"], check=True, capture_output=True)

            violations = audit.audit_git_hygiene(repo)
            joined = "\n".join(violations)
            self.assertIn("noreply", joined)
            self.assertIn("Expected single remote", joined)

            # Fix config & re-check commit history still catches old personal email
            subprocess.run(["git", "-C", str(repo), "remote", "remove", "extra"], check=True)
            subprocess.run(["git", "-C", str(repo), "remote", "set-url", "origin", "git@github-pub:owner/NX.git"], check=True)
            subprocess.run(
                ["git", "-C", str(repo), "config", "user.email", "12345+tester@users.noreply.github.com"],
                check=True,
            )
            violations2 = audit.audit_git_hygiene(
                repo,
                expected_user="tester",
                expected_email="12345+tester@users.noreply.github.com",
                expected_remote="git@github-pub:owner/NX.git",
            )
            self.assertTrue(any("Commit" in v and "noreply" in v for v in violations2))


if __name__ == "__main__":
    unittest.main()
