"""No-dependency regression tests for the IPA build (with extensions) used by GitHub Actions."""
import json
from pathlib import Path
from dataclasses import replace
import plistlib
import sys
import tempfile
import unittest
from unittest.mock import call, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / ".github" / "scripts"))

import ipa_build as ipa


class IPABuildTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.project = ipa.read_project((ROOT / "project.yml").read_text(encoding="utf-8"))
        prefix = cls.project.display_name.replace(" ", "-")
        cls.base = f"{prefix}-v{cls.project.version}-b{cls.project.build}"

    def test_channels_have_distinct_names_and_matching_refs(self):
        main = replace(self.project, bundle_id=self.project.main_bundle_id)
        beta = replace(self.project, bundle_id=self.project.beta_bundle_id)
        tag = f"refs/tags/v{main.version}"
        for project, name, refs, wrong in (
            (main, self.project.name, ("refs/heads/main", tag), beta),
            (beta, f"{self.project.name} Beta", ("refs/heads/beta", tag + "-beta.1", tag + "-beta.12"), main),
        ):
            self.assertEqual(project.display_name, name)
            for ref in refs:
                with self.subTest(ref=ref):
                    ipa.verify_channel(project, ref)
                    with self.assertRaises(ValueError):
                        ipa.verify_channel(wrong, ref)
        self.assertTrue(main.artifact_names()[0].startswith(f"{self.project.name}-v"))
        self.assertTrue(beta.artifact_names()[0].startswith(f"{self.project.name}-Beta-v"))
        self.assertNotEqual(main.artifact_names()[1], beta.artifact_names()[1])

    def test_invalid_beta_tags_do_not_build(self):
        beta = replace(self.project, bundle_id=self.project.beta_bundle_id)
        tag = f"refs/tags/v{beta.version}-beta."
        for ref in (tag, tag + "0", tag + "01", tag + "1.extra", tag + "x", tag + "1/2",
                    f"refs/tags/v{beta.version}.0-beta.1"):
            with self.subTest(ref=ref), self.assertRaises(ValueError):
                ipa.verify_channel(beta, ref)

    def test_source_display_name_matches_project(self):
        info = plistlib.loads((ROOT / "Sources/App/Info.plist").read_bytes())
        self.assertEqual(info["CFBundleDisplayName"], self.project.display_name)
        self.assertEqual(info["CFBundleIdentifier"], "$(PRODUCT_BUNDLE_IDENTIFIER)")

    def test_default_build_uses_full_ipa_download_name(self):
        self.assertEqual(self.project.artifact_names(), (
            f"{self.base}-unsigned.ipa", f"{self.base}-ipa",
        ))
        self.assertNotIn("app-only", self.project.artifact_names()[0])
        with patch.object(ipa, "output_records") as write:
            ipa.configure(self.project, "  ")
            self.assertEqual(write.call_args_list[0], call("GITHUB_ENV", {
                "APP_NAME": self.project.name,
                "NX_BUNDLE_ID": self.project.bundle_id,
                "IPA_NAME": f"{self.base}-unsigned.ipa",
            }))

    def test_custom_id_embeds_matching_extension_ids(self):
        custom = "org.example.custom"
        self.assertEqual(
            ipa.expected_extension_bundle_ids(custom),
            ("org.example.custom.safari", "org.example.custom.share"),
        )
        with patch.object(ipa, "output_records") as write:
            ipa.configure(self.project, custom)
            self.assertEqual(write.call_args_list[0], call("GITHUB_ENV", {
                "APP_NAME": self.project.name,
                "NX_BUNDLE_ID": custom,
                "IPA_NAME": f"{self.base}-{custom}-unsigned.ipa",
            }))
            self.assertEqual(write.call_args_list[1].args[1]["artifact_name"], f"{self.base}-{custom}-ipa")

    def test_invalid_inputs_fail_early(self):
        for bad_id in ("nx", "com..nx", "com.exam_ple.nx", "com.a\nIPA_NAME=surprise"):
            with self.subTest(bad_id=bad_id), self.assertRaises(ValueError):
                ipa.configure(self.project, bad_id)

    def _write_extension(self, app: Path, bundle_name: str, ext_id: str, *, manifest_version=None):
        ext_dir = app / "PlugIns" / f"{bundle_name}.appex"
        ext_dir.mkdir(parents=True, exist_ok=True)
        ext_info = {
            "CFBundleIdentifier": ext_id,
            "CFBundleShortVersionString": self.project.version,
            "CFBundleVersion": self.project.build,
            "MinimumOSVersion": self.project.minimum_os,
        }
        (ext_dir / "Info.plist").write_bytes(plistlib.dumps(ext_info))
        if manifest_version is not None:
            (ext_dir / "manifest.json").write_text(
                json.dumps({"manifest_version": 3, "version": manifest_version}),
                encoding="utf-8",
            )
        return ext_dir

    def test_compiled_info_and_extensions_must_match_the_project(self):
        self.assertEqual(self.project.minimum_os, "16.0")
        bundle_id = "org.example.nx"
        app_info = {
            "CFBundleDisplayName": self.project.display_name,
            "CFBundleIdentifier": bundle_id,
            "CFBundleShortVersionString": self.project.version,
            "CFBundleVersion": self.project.build,
            "MinimumOSVersion": self.project.minimum_os,
        }
        with tempfile.TemporaryDirectory() as tmp:
            app = Path(tmp)
            info = app / "Info.plist"
            info.write_bytes(plistlib.dumps(app_info))

            # Missing extensions must fail
            with self.assertRaisesRegex(ValueError, "Expected embedded extensions"):
                ipa.verify_app(self.project, bundle_id, app)

            safari_dir = self._write_extension(
                app, f"{self.project.name}Safari", f"{bundle_id}.safari", manifest_version=self.project.version
            )
            share_dir = self._write_extension(app, f"{self.project.name}Share", f"{bundle_id}.share")
            ipa.verify_app(self.project, bundle_id, app)

            # Main app plist mismatch must fail
            for key in app_info:
                with self.subTest(key=key), self.assertRaisesRegex(ValueError, key):
                    info.write_bytes(plistlib.dumps(dict(app_info, **{key: "wrong"})))
                    ipa.verify_app(self.project, bundle_id, app)
            info.write_bytes(plistlib.dumps(app_info))

            # Extension version mismatch must fail
            bad_share = plistlib.loads((share_dir / "Info.plist").read_bytes())
            bad_share["CFBundleVersion"] = "999"
            (share_dir / "Info.plist").write_bytes(plistlib.dumps(bad_share))
            with self.assertRaisesRegex(ValueError, "CFBundleVersion"):
                ipa.verify_app(self.project, bundle_id, app)
            bad_share["CFBundleVersion"] = self.project.build
            (share_dir / "Info.plist").write_bytes(plistlib.dumps(bad_share))

            # Safari manifest version mismatch must fail
            (safari_dir / "manifest.json").write_text('{"version": "0.0.1"}', encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "manifest.json"):
                ipa.verify_app(self.project, bundle_id, app)
            (safari_dir / "manifest.json").write_text(
                json.dumps({"version": self.project.version}), encoding="utf-8"
            )

            # Unexpected extra extension must fail
            self._write_extension(app, "Legacy", f"{bundle_id}.legacy")
            with self.assertRaisesRegex(ValueError, "Expected embedded extensions"):
                ipa.verify_app(self.project, bundle_id, app)

    def test_project_and_workflow_include_both_extensions(self):
        spec = (ROOT / "project.yml").read_text(encoding="utf-8")
        self.assertEqual(spec.count("type: app-extension"), 2)
        self.assertIn('"$(NX_BUNDLE_IDENTIFIER).safari"', spec)
        self.assertIn('"$(NX_BUNDLE_IDENTIFIER).share"', spec)
        workflow = (ROOT / ".github/workflows/build-ipa.yml").read_text(encoding="utf-8")
        self.assertIn("Extensions/SafariExtension/Resources/*.js", workflow)
        self.assertEqual(workflow.count("bash .github/scripts/build-ipa.sh"), 1)
        self.assertNotIn("github.ref == 'refs/heads/main'", workflow)
        self.assertIn("paths-ignore:", workflow)
        self.assertIn("'**.md'", workflow)
        self.assertIn("'docs/**'", workflow)


if __name__ == "__main__":
    unittest.main()
