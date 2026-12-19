"""Prepare the NX IPA (with Safari and Share extensions) and verify compiled bundle metadata."""
import argparse
from dataclasses import dataclass
import json
import os
from pathlib import Path
import plistlib
import re
import sys

PROJECT_SPEC = Path("project.yml")
MAIN_ID = "org.nx.app"
BETA_ID = "org.nx.app.beta"
EXTENSION_SUFFIXES = (".safari", ".share")


@dataclass(frozen=True)
class Project:
    version: str
    build: str
    bundle_id: str
    minimum_os: str
    name: str = "NX"

    @property
    def main_bundle_id(self):
        return f"org.{self.name.lower()}.app"

    @property
    def beta_bundle_id(self):
        return f"{self.main_bundle_id}.beta"

    @property
    def display_name(self):
        return f"{self.name} Beta" if self.bundle_id == self.beta_bundle_id else self.name

    def artifact_names(self, bundle_id=None):
        prefix = self.display_name.replace(" ", "-")
        base = f"{prefix}-v{self.version}-b{self.build}"
        if bundle_id and bundle_id != self.bundle_id:
            base += f"-{bundle_id}"
        return f"{base}-unsigned.ipa", f"{base}-ipa"


def validate_bundle_id(value):
    if not re.fullmatch(r"[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+", value):
        raise ValueError(f"Invalid Bundle ID: {value!r}")
    return value


def read_project(text):
    name_matches = re.findall(r'^name:[ \t]*([A-Za-z][A-Za-z0-9_-]*)[ \t]*$', text, re.MULTILINE)
    if len(name_matches) != 1:
        raise ValueError(f"Expected one valid project name in {PROJECT_SPEC}")

    # Only read common settings (four-space indentation), not target overrides.
    def setting(key, pattern):
        matches = re.findall(rf'^    {key}: "([^"\r\n]+)"[ \t]*$', text, re.MULTILINE)
        if len(matches) != 1 or not re.fullmatch(pattern, matches[0]):
            raise ValueError(f"Expected one valid project-level {key} in {PROJECT_SPEC}")
        return matches[0]

    return Project(
        setting("MARKETING_VERSION", r"[0-9]+(?:\.[0-9]+){2}"),
        setting("CURRENT_PROJECT_VERSION", r"[0-9]+(?:\.[0-9]+){0,2}"),
        validate_bundle_id(setting("NX_BUNDLE_IDENTIFIER", r".+")),
        setting("IPHONEOS_DEPLOYMENT_TARGET", r"[0-9]+\.[0-9]+"),
        name_matches[0],
    )


def verify_channel(project, ref):
    """Check the source configuration before applying a manual signing override."""
    tag = f"refs/tags/v{project.version}"
    if ref in ("refs/heads/main", tag):
        expected = project.main_bundle_id
    elif ref == "refs/heads/beta" or re.fullmatch(re.escape(tag) + r"-beta\.[1-9][0-9]*", ref):
        expected = project.beta_bundle_id
    elif ref.startswith("refs/tags/v"):
        raise ValueError(f"Expected {tag} or {tag}-beta.N with a positive sequence number.")
    else:
        return
    if project.bundle_id != expected:
        raise ValueError(f"{ref} requires {expected}, got {project.bundle_id}")


def expected_extension_bundle_ids(bundle_id):
    return tuple(bundle_id + suffix for suffix in EXTENSION_SUFFIXES)


def verify_app(project, bundle_id, app):
    expected = {
        "CFBundleDisplayName": project.display_name,
        "CFBundleIdentifier": bundle_id,
        "CFBundleShortVersionString": project.version,
        "CFBundleVersion": project.build,
        "MinimumOSVersion": project.minimum_os,
    }
    info = plistlib.loads((app / "Info.plist").read_bytes())
    for key, value in expected.items():
        if info.get(key) != value:
            raise ValueError(f"{bundle_id}: expected {key}={value!r}, got {info.get(key)!r}")

    plugins_dir = app / "PlugIns"
    all_appex = sorted(app.rglob("*.appex"))
    direct_appex = sorted(plugins_dir.glob("*.appex")) if plugins_dir.is_dir() else []
    if all_appex != direct_appex:
        raise ValueError("Embedded app extensions must reside directly under PlugIns/.")

    expected_ids = set(expected_extension_bundle_ids(bundle_id))
    actual_ids = []
    for ext_bundle in direct_appex:
        ext_info = plistlib.loads((ext_bundle / "Info.plist").read_bytes())
        ext_id = ext_info.get("CFBundleIdentifier")
        actual_ids.append(ext_id)
        if ext_id not in expected_ids:
            continue
        expected_ext = {
            "CFBundleShortVersionString": project.version,
            "CFBundleVersion": project.build,
            "MinimumOSVersion": project.minimum_os,
        }
        for key, value in expected_ext.items():
            if ext_info.get(key) != value:
                raise ValueError(f"{ext_id}: expected {key}={value!r}, got {ext_info.get(key)!r}")
        if ext_id == bundle_id + ".safari":
            manifest_path = ext_bundle / "manifest.json"
            if not manifest_path.is_file():
                raise ValueError(f"{ext_id}: missing Safari Web Extension manifest.json")
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            if manifest.get("version") != project.version:
                raise ValueError(
                    f"{ext_id}: expected manifest.json version={project.version!r}, got {manifest.get('version')!r}"
                )

    if len(actual_ids) != len(expected_ids) or set(actual_ids) != expected_ids:
        raise ValueError(f"Expected embedded extensions {sorted(expected_ids)!r}, got {actual_ids!r}")


def output_records(destination, entries):
    with Path(os.environ[destination]).open("a", encoding="utf-8", newline="\n") as file:
        file.writelines(f"{key}={value}\n" for key, value in entries.items())


def configure(project, bundle_input=""):
    bundle_id = validate_bundle_id(bundle_input.strip() or project.bundle_id)
    ipa_name, artifact_name = project.artifact_names(bundle_id)
    output_records("GITHUB_ENV", {
        "APP_NAME": project.name,
        "NX_BUNDLE_ID": bundle_id,
        "IPA_NAME": ipa_name,
    })
    output_records("GITHUB_OUTPUT", {
        "app_name": project.name,
        "app_version": project.version,
        "ipa_name": ipa_name,
        "artifact_name": artifact_name,
    })


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    commands.add_parser("configure")
    verify = commands.add_parser("verify")
    verify.add_argument("app", type=Path)
    args = parser.parse_args()
    try:
        project = read_project(PROJECT_SPEC.read_text(encoding="utf-8"))
        if args.command == "configure":
            base = os.getenv("GITHUB_BASE_REF")
            verify_channel(project, f"refs/heads/{base}" if base else os.getenv("GITHUB_REF", ""))
            configure(project, os.getenv("BUNDLE_ID", ""))
        else:
            bundle_id = validate_bundle_id(os.environ["NX_BUNDLE_ID"])
            verify_app(project, bundle_id, args.app)
            print(
                f"Verified {bundle_id} v{project.version} ({project.build}) "
                f"with {len(EXTENSION_SUFFIXES)} extension(s) for iOS {project.minimum_os}+"
            )
    except (KeyError, OSError, TypeError, ValueError, json.JSONDecodeError, plistlib.InvalidFileException) as error:
        print(f"IPA build configuration error: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
