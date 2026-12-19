"""Offline regression tests for AltStore / SideStore source.json generation."""
import base64
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / ".github" / "scripts"))
import ipa_build
import update_altstore_source as altstore


class AltStoreSourceTests(unittest.TestCase):
    project = ipa_build.Project("1.1.0", "2", "org.nx.app", "17.0")
    repo = "luviris/NX"

    def test_privacy_permissions_match_info_plist(self):
        privacy = altstore.read_privacy_permissions(ROOT / "Sources/App/Info.plist")
        for key in (
            "NSCameraUsageDescription",
            "NSMicrophoneUsageDescription",
            "NSPhotoLibraryAddUsageDescription",
            "NSPhotoLibraryUsageDescription",
        ):
            self.assertIn(key, privacy)
            self.assertTrue(privacy[key])

    def test_collect_and_build_source_schema(self):
        old_sha = "1" * 64
        new_sha = "2" * 64
        previous_source = {
            "apps": [{
                "bundleIdentifier": "org.nx.app",
                "versions": [{
                    "version": "1.0.0",
                    "buildVersion": "1",
                    "minOSVersion": "17.0",
                    "sha256": old_sha,
                }],
            }],
        }
        releases = [
            {
                "tag_name": "v1.0.0",
                "draft": False,
                "prerelease": False,
                "published_at": "2026-12-19T08:00:00Z",
                "body": "Initial release\n\n适用于 iOS / iPadOS 17.0 及以上。",
                "assets": [
                    {"name": "SHA256SUMS", "size": 120},
                    {
                        "name": "NX-v1.0.0-b1-unsigned.ipa",
                        "size": 12345678,
                        "browser_download_url": "https://github.com/luviris/NX/releases/download/v1.0.0/NX-v1.0.0-b1-unsigned.ipa",
                    },
                ],
            },
            {
                "tag_name": "v1.2.0-beta.1",
                "draft": False,
                "prerelease": True,
                "published_at": "2026-12-20T08:00:00Z",
                "assets": [{"name": "NX-Beta-v1.2.0-b3-unsigned.ipa", "size": 123}],
            },
            {
                "tag_name": "v1.0.1",
                "draft": True,
                "prerelease": False,
                "assets": [{"name": "NX-v1.0.1-b2-unsigned.ipa", "size": 123}],
            },
            {
                "tag_name": "v1.0.2",
                "draft": False,
                "prerelease": False,
                "assets": [{"name": "NX-v1.0.2-b2-com.custom.nx-unsigned.ipa", "size": 123}],
            },
            {
                "tag_name": "v1.0.3",
                "draft": False,
                "prerelease": False,
                "assets": [{"name": "NX-v1.0.3-b3-app-only-unsigned.ipa", "size": 123}],
            },
        ]

        with tempfile.TemporaryDirectory() as tmp:
            ipa = Path(tmp) / "NX-v1.1.0-b2-unsigned.ipa"
            ipa.write_bytes(b"ipa-bytes")
            sums = Path(tmp) / "SHA256SUMS"
            sums.write_text(f"{new_sha}  {ipa.name}\n", encoding="utf-8")

            versions = altstore.collect_versions(
                self.repo,
                releases,
                self.project,
                current_ipa_path=ipa,
                current_checksums=altstore.read_sha256sums(sums),
                current_notes="Release v1.1.0\n\nBug fixes.",
                current_date="2026-12-21T09:00:00Z",
                previous_source=previous_source,
            )

        self.assertEqual([(v["version"], v["buildVersion"]) for v in versions], [("1.1.0", "2"), ("1.0.0", "1")])
        self.assertEqual(versions[0]["sha256"], new_sha)
        self.assertEqual(versions[1]["sha256"], old_sha)

        privacy = altstore.read_privacy_permissions(ROOT / "Sources/App/Info.plist")
        doc = altstore.build_source(self.repo, self.project, versions, privacy)

        self.assertEqual(doc["name"], "NX")
        self.assertEqual(doc["identifier"], "org.nx.app.source")
        self.assertEqual(doc["sourceURL"], "https://raw.githubusercontent.com/luviris/NX/altstore/source.json")
        self.assertEqual(doc["iconURL"], "https://raw.githubusercontent.com/luviris/NX/main/Sources/App/Assets.xcassets/AppIcon.appiconset/AppIcon.png")
        self.assertEqual(doc["featuredApps"], ["org.nx.app"])
        self.assertEqual(len(doc["apps"]), 1)

        app = doc["apps"][0]
        self.assertEqual(app["bundleIdentifier"], "org.nx.app")
        self.assertEqual(app["developerName"], "luviris")
        self.assertEqual(app["version"], "1.1.0")
        self.assertEqual(app["downloadURL"], versions[0]["downloadURL"])
        self.assertEqual(app["size"], 9)
        self.assertEqual(app["appPermissions"]["entitlements"], [])
        self.assertEqual(app["appPermissions"]["privacy"], privacy)

        self.assertEqual(len(doc["news"]), 2)
        self.assertEqual(doc["news"][0]["url"], "https://github.com/luviris/NX/releases/tag/v1.1.0")
        self.assertNotIn("URL", doc["news"][0])
        self.assertEqual(doc["news"][0]["appID"], "org.nx.app")

    def test_rejects_beta_channel_and_mismatched_ipa(self):
        beta = ipa_build.Project("1.0.0", "1", "org.nx.app.beta", "17.0")
        with self.assertRaisesRegex(ValueError, "org.nx.app"):
            altstore.build_source(self.repo, beta, [{"version": "1.0.0", "buildVersion": "1", "date": "2026-12-19T00:00:00Z", "localizedDescription": "x", "downloadURL": "https://example.com/a.ipa", "size": 1}], {})
        with tempfile.TemporaryDirectory() as tmp:
            bad_ipa = Path(tmp) / "NX-v1.0.0-b1-org.custom.nx-unsigned.ipa"
            bad_ipa.write_bytes(b"x")
            with self.assertRaises(ValueError):
                altstore.collect_versions(self.repo, [], self.project, current_ipa_path=bad_ipa)
            legacy_app_only = Path(tmp) / "NX-v1.1.0-b2-app-only-unsigned.ipa"
            legacy_app_only.write_bytes(b"x")
            with self.assertRaises(ValueError):
                altstore.collect_versions(self.repo, [], self.project, current_ipa_path=legacy_app_only)

    def test_publish_creates_orphan_altstore_branch(self):
        doc = {"name": "NX", "identifier": "org.nx.app.source", "apps": []}
        calls = []

        def fake_api(path, *, method="GET", payload=None, allow_404=False):
            calls.append((method, path, payload))
            if path == "repos/luviris/NX/git/ref/heads/altstore":
                return None
            if path == "repos/luviris/NX/git/blobs":
                return {"sha": "blobsha"}
            if path == "repos/luviris/NX/git/trees":
                return {"sha": "treesha"}
            if path == "repos/luviris/NX/git/commits":
                return {"sha": "commitsha"}
            if path == "repos/luviris/NX/git/refs":
                return {"ref": "refs/heads/altstore"}
            raise AssertionError(f"Unexpected call: {method} {path}")

        with patch.object(altstore, "gh_api", side_effect=fake_api):
            changed = altstore.publish_source_to_branch(self.repo, doc, "v1.0.0")

        self.assertTrue(changed)
        self.assertEqual([c[:2] for c in calls], [
            ("GET", "repos/luviris/NX/git/ref/heads/altstore"),
            ("POST", "repos/luviris/NX/git/blobs"),
            ("POST", "repos/luviris/NX/git/trees"),
            ("POST", "repos/luviris/NX/git/commits"),
            ("POST", "repos/luviris/NX/git/refs"),
        ])
        commit_payload = calls[3][2]
        self.assertEqual(commit_payload["parents"], [])
        self.assertEqual(commit_payload["author"]["name"], altstore.BOT_NAME)

    def test_publish_updates_existing_branch_and_skips_unchanged(self):
        doc = {"name": "NX", "identifier": "org.nx.app.source", "apps": []}
        rendered = json.dumps(doc, ensure_ascii=False, indent=2) + "\n"
        unchanged_b64 = base64.b64encode(rendered.encode("utf-8")).decode("ascii")
        stale_b64 = base64.b64encode(b"{}\n").decode("ascii")

        def fake_same(path, *, method="GET", payload=None, allow_404=False):
            if path == "repos/luviris/NX/git/ref/heads/altstore":
                return {"ref": "refs/heads/altstore"}
            if path == "repos/luviris/NX/contents/source.json?ref=altstore":
                return {"type": "file", "sha": "oldsha", "content": unchanged_b64}
            raise AssertionError(f"Should not write unchanged file: {method} {path}")

        with patch.object(altstore, "gh_api", side_effect=fake_same):
            self.assertFalse(altstore.publish_source_to_branch(self.repo, doc, "v1.0.0"))

        writes = []

        def fake_update(path, *, method="GET", payload=None, allow_404=False):
            if path == "repos/luviris/NX/git/ref/heads/altstore":
                return {"ref": "refs/heads/altstore"}
            if path == "repos/luviris/NX/contents/source.json?ref=altstore":
                return {"type": "file", "sha": "oldsha", "content": stale_b64}
            if method == "PUT" and path == "repos/luviris/NX/contents/source.json":
                writes.append(payload)
                return {"content": {"sha": "newsha"}}
            raise AssertionError(f"Unexpected call: {method} {path}")

        with patch.object(altstore, "gh_api", side_effect=fake_update):
            self.assertTrue(altstore.publish_source_to_branch(self.repo, doc, "v1.0.0"))

        self.assertEqual(len(writes), 1)
        self.assertEqual(writes[0]["branch"], "altstore")
        self.assertEqual(writes[0]["sha"], "oldsha")
        self.assertEqual(base64.b64decode(writes[0]["content"]).decode("utf-8"), rendered)

    def test_workflow_wiring_matches_repo_mode(self):
        public_template = ROOT / ".github/public/build-ipa.yml"
        active_workflow = (ROOT / ".github/workflows/build-ipa.yml").read_text(encoding="utf-8")
        if public_template.is_file():
            self.assertNotIn("update_altstore_source.py", active_workflow)
            self.assertIn("update_altstore_source.py", public_template.read_text(encoding="utf-8"))
        else:
            self.assertIn("update_altstore_source.py", active_workflow)


if __name__ == "__main__":
    unittest.main()
