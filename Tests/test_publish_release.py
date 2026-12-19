"""Release policy tests use only local files and simulated GitHub responses."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / ".github" / "scripts"))
import ipa_build
import publish_release as release


class ReleaseTests(unittest.TestCase):
    project = ipa_build.Project("1.0.0", "1", "org.nx.app", "17.0")
    main = "refs/heads/main"
    version = "v1.0.0"
    sha = "a" * 40
    other = "b" * 40

    def test_branch_pushes_never_publish_releases(self):
        for ref in (self.main, "refs/heads/master", "refs/heads/beta", "refs/pull/1/merge"):
            with self.subTest(ref=ref), patch.object(release, "api") as api, \
                 self.assertRaisesRegex(ValueError, "explicit matching"):
                release.release_tag(self.project, ref, self.sha)
                api.assert_not_called()

    def test_explicit_tags_must_match_version_and_commit(self):
        ref = "refs/tags/" + self.version
        matches = [{"ref": ref + "0", "object": {"type": "commit", "sha": self.other}},
                   {"ref": ref, "object": {"type": "tag", "sha": self.other}}]
        with patch.object(release, "api", side_effect=[matches, {"object": {"type": "commit", "sha": self.sha}}]):
            self.assertEqual(release.release_tag(self.project, ref, self.sha), self.version)
        for wrong in (ref, "refs/tags/v0.9.0", "refs/tags/v1.0.0-beta.1", "refs/pull/1/merge", "refs/heads/master"):
            with self.subTest(ref=wrong), patch.object(release, "tag_commit", return_value=self.other), \
                 self.assertRaises(ValueError):
                release.release_tag(self.project, wrong, self.sha)

    def test_extra_ipa_stops_publication_before_tagging(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(release, "release_tag") as tag:
            directory = Path(tmp)
            for name in (self.project.artifact_names()[0], "old.ipa", "SHA256SUMS"):
                (directory / name).write_bytes(b"test")
            with self.assertRaisesRegex(ValueError, "official IPA"):
                release.publish(self.project, "refs/tags/" + self.version, self.sha, directory)
            tag.assert_not_called()

    def test_assets_are_required_and_reruns_do_not_replace_releases(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(release, "release_tag", return_value=self.version) as tag:
            directory = Path(tmp)
            names = ["NX-v1.0.0-b1-unsigned.ipa", "SHA256SUMS"]
            for name in names:
                with self.assertRaises(ValueError):
                    release.publish(self.project, "refs/tags/" + self.version, self.sha, directory)
                (directory / name).write_bytes(b"test")
            tag.assert_not_called()

            # Same-commit rerun with matching assets is idempotent.
            same_commit_release = [{
                "id": 200,
                "tag_name": self.version,
                "draft": False,
                "body": f"Release notes\n\n对应提交 `{self.sha[:12]}`",
                "assets": [{"name": n} for n in names],
            }]
            with patch.object(release, "api", return_value=same_commit_release), \
                 patch.object(subprocess, "run") as run:
                release.publish(self.project, "refs/tags/" + self.version, self.sha, directory)
                run.assert_not_called()

            # Fresh release creation when no release exists yet.
            def fresh_api(path):
                if path == "releases?per_page=20":
                    return []
                if path == "git/ref/heads/main":
                    return {"object": {"sha": self.other}}
                raise AssertionError(f"Unexpected api path: {path}")

            with patch.object(subprocess, "run") as run, \
                 patch.object(subprocess, "check_output", return_value="更新说明"), \
                 patch.object(release, "api", side_effect=fresh_api):
                release.publish(self.project, "refs/tags/" + self.version, self.sha, directory)
                command = run.call_args.args[0]
                self.assertEqual(command[:4], ["gh", "release", "create", self.version])
                self.assertEqual(command[4:6], [directory / n for n in names])
                self.assertEqual([arg for arg in command if isinstance(arg, Path)], [directory / n for n in names])
                self.assertIn("Safari 扩展", run.call_args.kwargs["input"])
                self.assertIn("系统分享扩展", run.call_args.kwargs["input"])
                self.assertIn("--verify-tag", command)
                self.assertIn("--latest=false", command)
                self.assertIn("更新说明", run.call_args.kwargs["input"])

    def test_retagged_release_replaces_stale_release_and_cleans_untagged_drafts(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(release, "release_tag", return_value=self.version):
            directory = Path(tmp)
            names = ["NX-v1.0.0-b1-unsigned.ipa", "SHA256SUMS"]
            for name in names:
                (directory / name).write_bytes(b"test")

            stale_releases = [
                {
                    "id": 301,
                    "tag_name": self.version,
                    "draft": False,
                    "body": f"Old release\n\n对应提交 `{self.other[:12]}`",
                    "assets": [{"name": "NX-v1.0.0-b1-app-only-unsigned.ipa"}, {"name": "SHA256SUMS"}],
                },
                {
                    "id": 302,
                    "tag_name": "untagged-deadbeef",
                    "draft": True,
                    "name": "NX v1.0.0",
                    "assets": [],
                },
            ]

            def api_responses(path):
                if path == "releases?per_page=20":
                    return stale_releases
                if path == "git/ref/heads/main":
                    return {"object": {"sha": self.sha}}
                raise AssertionError(f"Unexpected api path: {path}")

            with patch.dict("os.environ", {"GH_REPO": "luviris/NX"}), \
                 patch.object(release, "api", side_effect=api_responses), \
                 patch.object(subprocess, "check_output", return_value="Release v1.0.0"), \
                 patch.object(subprocess, "run") as run:
                release.publish(self.project, "refs/tags/" + self.version, self.sha, directory)
                commands = [call.args[0] for call in run.call_args_list]
                self.assertEqual(commands[0], ["gh", "api", "repos/luviris/NX/releases/301", "-X", "DELETE"])
                self.assertEqual(commands[1][:4], ["gh", "release", "create", self.version])
                self.assertIn("--latest=true", commands[1])
                self.assertEqual(commands[2], ["gh", "api", "repos/luviris/NX/releases/302", "-X", "DELETE"])

    def test_cleans_up_orphaned_untagged_drafts_only(self):
        releases = [
            {"id": 101, "draft": True, "name": "NX v1.0.0", "tag_name": "untagged-abc123"},
            {"id": 102, "draft": True, "name": "NX v1.0.0", "tag_name": ""},
            {"id": 103, "draft": False, "name": "NX v1.0.0", "tag_name": "v1.0.0"},
            {"id": 104, "draft": True, "name": "NX v1.0.1", "tag_name": "untagged-def456"},
        ]
        with patch.dict("os.environ", {"GH_REPO": "luviris/NX"}), \
             patch.object(release, "api", return_value=releases), \
             patch.object(subprocess, "run") as run:
            release.cleanup_untagged_drafts("v1.0.0")
            self.assertEqual(run.call_count, 1)
            self.assertEqual(
                run.call_args.args[0],
                ["gh", "api", "repos/luviris/NX/releases/101", "-X", "DELETE"],
            )


if __name__ == "__main__":
    unittest.main()
