"""No-dependency regression tests for the app-only IPA used by GitHub Actions."""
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
        prefix = "NX-Beta" if cls.project.bundle_id == "org.nx.app.beta" else "NX"
        cls.base = f"{prefix}-v{cls.project.version}-b{cls.project.build}-app-only"

    def test_channels_have_distinct_names_and_matching_refs(self):
        main = replace(self.project, bundle_id="org.nx.app")
        beta = replace(self.project, bundle_id="org.nx.app.beta")
        tag = f"refs/tags/v{main.version}"
        for project, name, refs, wrong in (
            (main, "NX", ("refs/heads/main", tag), beta),
            (beta, "NX Beta", ("refs/heads/beta", tag + "-beta.1", tag + "-beta.12"), main),
        ):
            self.assertEqual(project.display_name, name)
            for ref in refs:
                with self.subTest(ref=ref):
                    ipa.verify_channel(project, ref)
                    with self.assertRaises(ValueError):
                        ipa.verify_channel(wrong, ref)
        self.assertTrue(main.artifact_names()[0].startswith("NX-v"))
        self.assertTrue(beta.artifact_names()[0].startswith("NX-Beta-v"))
        self.assertNotEqual(main.artifact_names()[1], beta.artifact_names()[1])

    def test_invalid_beta_tags_do_not_build(self):
        beta = replace(self.project, bundle_id="org.nx.app.beta")
        tag = f"refs/tags/v{beta.version}-beta."
        for ref in (tag, tag + "0", tag + "01", tag + "1.extra", tag + "x", tag + "1/2",
                    f"refs/tags/v{beta.version}.0-beta.1"):
            with self.subTest(ref=ref), self.assertRaises(ValueError):
                ipa.verify_channel(beta, ref)

    def test_source_display_name_matches_project(self):
        info = plistlib.loads((ROOT / "Sources/App/Info.plist").read_bytes())
        self.assertEqual(info["CFBundleDisplayName"], self.project.display_name)
        self.assertEqual(info["CFBundleIdentifier"], "$(PRODUCT_BUNDLE_IDENTIFIER)")

    def test_default_build_keeps_the_app_only_download_name(self):
        self.assertEqual(self.project.artifact_names(), (
            f"{self.base}-unsigned.ipa", f"{self.base}-ipa",
        ))
        with patch.object(ipa, "output_records") as write:
            ipa.configure(self.project, "  ")
            self.assertEqual(write.call_args_list[0], call("GITHUB_ENV", {
                "NX_BUNDLE_ID": self.project.bundle_id,
                "IPA_NAME": f"{self.base}-unsigned.ipa",
            }))

    def test_custom_id_is_still_app_only(self):
        custom = "org.example.custom"
        with patch.object(ipa, "output_records") as write:
            ipa.configure(self.project, custom)
            self.assertEqual(write.call_args_list[0], call("GITHUB_ENV", {
                "NX_BUNDLE_ID": custom,
                "IPA_NAME": f"{self.base}-{custom}-unsigned.ipa",
            }))
            self.assertEqual(write.call_args_list[1].args[1]["artifact_name"], f"{self.base}-{custom}-ipa")

    def test_invalid_inputs_fail_early(self):
        for bad_id in ("nx", "com..nx", "com.exam_ple.nx", "com.a\nIPA_NAME=surprise"):
            with self.subTest(bad_id=bad_id), self.assertRaises(ValueError):
                ipa.configure(self.project, bad_id)

    def test_compiled_info_must_match_the_project(self):
        self.assertEqual(self.project.minimum_os, "17.0")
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
            ipa.verify_app(self.project, bundle_id, app)
            for key in app_info:
                with self.subTest(key=key), self.assertRaisesRegex(ValueError, key):
                    info.write_bytes(plistlib.dumps(dict(app_info, **{key: "wrong"})))
                    ipa.verify_app(self.project, bundle_id, app)
            info.write_bytes(plistlib.dumps(app_info))
            (app / "PlugIns" / "Legacy.appex").mkdir(parents=True)
            with self.assertRaisesRegex(ValueError, "extensions"):
                ipa.verify_app(self.project, bundle_id, app)

    def test_no_extension_target_or_build_switch(self):
        spec = (ROOT / "project.yml").read_text(encoding="utf-8")
        self.assertNotIn("type: app-extension", spec)
        workflow = (ROOT / ".github/workflows/build-ipa.yml").read_text(encoding="utf-8")
        self.assertNotIn("include_extensions", workflow)
        self.assertEqual(workflow.count("bash .github/scripts/build-ipa.sh"), 1)
        self.assertNotIn("github.ref == 'refs/heads/main'", workflow)


if __name__ == "__main__":
    unittest.main()
