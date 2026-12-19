"""Prepare the NX app-only IPA and verify the compiled bundle metadata."""
import argparse
from dataclasses import dataclass
import os
from pathlib import Path
import plistlib
import re
import sys

PROJECT_SPEC = Path("project.yml")
MAIN_ID = "org.nx.app"
BETA_ID = "org.nx.app.beta"


@dataclass(frozen=True)
class Project:
    version: str
    build: str
    bundle_id: str
    minimum_os: str

    @property
    def display_name(self):
        return "NX Beta" if self.bundle_id == BETA_ID else "NX"

    def artifact_names(self, bundle_id=None):
        prefix = self.display_name.replace(" ", "-")
        base = f"{prefix}-v{self.version}-b{self.build}-app-only"
        if bundle_id and bundle_id != self.bundle_id:
            base += f"-{bundle_id}"
        return f"{base}-unsigned.ipa", f"{base}-ipa"


def validate_bundle_id(value):
    if not re.fullmatch(r"[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+", value):
        raise ValueError(f"Invalid Bundle ID: {value!r}")
    return value


def read_project(text):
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
    )


def verify_channel(project, ref):
    """Check the source configuration before applying a manual signing override."""
    tag = f"refs/tags/v{project.version}"
    if ref in ("refs/heads/main", tag):
        expected = MAIN_ID
    elif ref == "refs/heads/beta" or re.fullmatch(re.escape(tag) + r"-beta\.[1-9][0-9]*", ref):
        expected = BETA_ID
    elif ref.startswith("refs/tags/v"):
        raise ValueError(f"Expected {tag} or {tag}-beta.N with a positive sequence number.")
    else:
        return
    if project.bundle_id != expected:
        raise ValueError(f"{ref} requires {expected}, got {project.bundle_id}")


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
    if any(app.rglob("*.appex")):
        raise ValueError("The app-only build must not contain embedded extensions.")


def output_records(destination, entries):
    with Path(os.environ[destination]).open("a", encoding="utf-8", newline="\n") as file:
        file.writelines(f"{key}={value}\n" for key, value in entries.items())


def configure(project, bundle_input=""):
    bundle_id = validate_bundle_id(bundle_input.strip() or project.bundle_id)
    ipa_name, artifact_name = project.artifact_names(bundle_id)
    output_records("GITHUB_ENV", {
        "NX_BUNDLE_ID": bundle_id,
        "IPA_NAME": ipa_name,
    })
    output_records("GITHUB_OUTPUT", {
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
            print(f"Verified app-only {bundle_id} v{project.version} ({project.build}) for iOS {project.minimum_os}+")
    except (KeyError, OSError, TypeError, ValueError, plistlib.InvalidFileException) as error:
        print(f"IPA build configuration error: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
