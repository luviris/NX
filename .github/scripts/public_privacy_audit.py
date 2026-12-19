"""Zero-dependency privacy, runtime-isolation, and release-policy audit for NX."""
import argparse
import json
from pathlib import Path
import plistlib
import re
import struct
import subprocess
import sys

SCRIPT_DIR = Path(__file__).resolve().parent
if str(SCRIPT_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPT_DIR))

import ipa_build

BINARY_EXTS = {
    ".png", ".jpg", ".jpeg", ".gif", ".webp", ".icns", ".ico",
    ".mp4", ".mov", ".m4v", ".mp3", ".wav", ".pdf", ".zip", ".ipa",
}

SKIP_DIRS = {".git", "build", "DerivedData", ".build", ".swiftpm"}

PUBLIC_FORBIDDEN_DIRS_OR_FILES = (
    ".github/public",
    "scripts",
    ".githooks",
    "AGENTS.md",
)

PUBLIC_FORBIDDEN_GLOBS = (
    "*.xcodeproj",
    "*.xcworkspace",
    ".*-simulator-udid",
    "*_HANDOFF.md",
    "*_ROADMAP.md",
    "*_DESIGN_BASELINE.md",
    "*_NATIVE_CLIENT_REVIEW.md",
    "*_NATIVE_MODE_ANALYSIS.md",
    "*_OPTIMIZATION_PLAN.md",
    "*_INTERFACE_TEST*.md",
    "Tests/test_private_*.py",
)

TEXT_PRIVACY_PATTERNS = (
    ("macOS absolute user path", re.compile(r"/Users/[A-Za-z0-9._-]+")),
    ("Linux absolute user path", re.compile(r"/home/[A-Za-z0-9._-]+")),
    ("Windows absolute user path", re.compile(r"[A-Za-z]:\\Users\\")),
    ("private key material", re.compile(r"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----")),
    ("GitHub personal access token", re.compile(r"\b(?:ghp|gho|ghu|ghs)_[A-Za-z0-9]{20,}\b|\bgithub_pat_[A-Za-z0-9_]{20,}\b")),
    ("OpenAI-style API key", re.compile(r"\bsk-(?:proj-)?[A-Za-z0-9_-]{24,}\b")),
    ("Google API key", re.compile(r"\bAIza[0-9A-Za-z_-]{35}\b")),
    ("X session cookie credential", re.compile(r"\b(?:auth_token|ct0)\s*=\s*[0-9a-f]{24,}\b", re.IGNORECASE)),
    (
        "personal email address",
        re.compile(
            r"(?<!://)(?<![A-Za-z0-9._%+-])[A-Za-z0-9._%+-]+@"
            r"(?:gmail|googlemail|icloud|me|qq|163|126|outlook|hotmail|live|proton|protonmail|yahoo|foxmail|sina)\.[A-Za-z]{2,}\b",
            re.IGNORECASE,
        ),
    ),
)

RUNTIME_ISOLATION_FORBIDDEN_APIS = (
    ("shared UserDefaults suite", re.compile(r"\bUserDefaults\s*\(\s*suiteName\s*:")),
    ("App Group container", re.compile(r"\bcontainerURL\s*\(\s*forSecurityApplicationGroupIdentifier\s*:")),
    ("shared Keychain access group", re.compile(r"\bkSecAttrAccessGroup\b")),
    ("shared URLSession container", re.compile(r"\bsharedContainerIdentifier\b")),
)

SENSITIVE_TIFF_TAGS = {
    0x8825: "GPSInfo",
    0x010F: "Make",
    0x0110: "Model",
    0x0131: "Software",
    0x0132: "DateTime",
    0x013B: "Artist",
    0x013C: "HostComputer",
    0x8298: "Copyright",
    0x9003: "DateTimeOriginal",
    0x9004: "DateTimeDigitized",
    0x9286: "UserComment",
    0xA430: "CameraOwnerName",
    0xA431: "BodySerialNumber",
    0xA433: "LensMake",
    0xA434: "LensModel",
}

SENSITIVE_XMP_RE = re.compile(
    r"exif:GPS|tiff:Make|tiff:Model|dc:creator|photoshop:AuthorsPosition|/Users/[A-Za-z0-9._-]+|[A-Za-z]:\\Users\\",
    re.IGNORECASE,
)

SENSITIVE_MP4_ATOMS = (b"\xa9xyz", b"\xa9mak", b"\xa9mod", b"\xa9aut", b"\xa9swr")


def _parse_tiff_sensitive_tags(buf):
    if len(buf) < 8:
        return []
    endian = ">" if buf[:2] == b"MM" else "<" if buf[:2] == b"II" else None
    if not endian:
        return []
    magic, ifd_off = struct.unpack(endian + "HI", buf[2:8])
    if magic != 42:
        return []
    found = []
    visited = set()

    def walk(off):
        if off in visited or off + 2 > len(buf):
            return
        visited.add(off)
        count = struct.unpack(endian + "H", buf[off:off + 2])[0]
        pos = off + 2
        for _ in range(count):
            if pos + 12 > len(buf):
                break
            tag, _typ, _cnt, val = struct.unpack(endian + "HHII", buf[pos:pos + 12])
            if tag in SENSITIVE_TIFF_TAGS:
                found.append(SENSITIVE_TIFF_TAGS[tag])
            if tag in (0x8769, 0x8825):
                walk(val)
            pos += 12

    walk(ifd_off)
    return sorted(set(found))


def scan_media_metadata(path):
    """Return privacy metadata violations found in JPEG, PNG, or MP4/MOV assets."""
    issues = []
    suffix = path.suffix.lower()
    data = path.read_bytes()

    if suffix in (".jpg", ".jpeg"):
        i = 2
        while i + 4 <= len(data) and data[i] == 0xFF:
            marker = data[i + 1]
            if marker in (0xD9, 0xDA):
                break
            length = struct.unpack(">H", data[i + 2:i + 4])[0]
            if length < 2:
                break
            seg = data[i + 4:i + 2 + length]
            if marker == 0xE1:
                if seg.startswith(b"Exif\x00\x00"):
                    tags = _parse_tiff_sensitive_tags(seg[6:])
                    if tags:
                        issues.append(f"JPEG EXIF contains sensitive tags: {', '.join(tags)}")
                elif b"http://ns.adobe.com/xap/" in seg[:64]:
                    xmp_text = seg.decode("utf-8", errors="ignore")
                    if SENSITIVE_XMP_RE.search(xmp_text):
                        issues.append("JPEG XMP metadata contains sensitive device/location/author fields")
            elif marker == 0xFE:
                comment = seg.decode("utf-8", errors="ignore").strip()
                if comment:
                    issues.append(f"JPEG comment present ({comment[:40]})")
            i += 2 + length

    elif suffix == ".png":
        if data[:8] == b"\x89PNG\r\n\x1a\n":
            i = 8
            while i + 8 <= len(data):
                length, ctype = struct.unpack(">I4s", data[i:i + 8])
                chunk = data[i + 8:i + 8 + length]
                if ctype == b"eXIf":
                    tags = _parse_tiff_sensitive_tags(chunk)
                    if tags:
                        issues.append(f"PNG eXIf contains sensitive tags: {', '.join(tags)}")
                elif ctype in (b"tEXt", b"iTXt", b"zTXt"):
                    text = chunk.decode("utf-8", errors="ignore")
                    if SENSITIVE_XMP_RE.search(text) or any(
                        token in text.lower() for token in ("author", "gps", "camera", "serial", "macbook", "iphone")
                    ):
                        issues.append(f"PNG {ctype.decode('ascii')} chunk contains sensitive metadata")
                i += 12 + length

    elif suffix in (".mp4", ".mov", ".m4v"):
        for atom in SENSITIVE_MP4_ATOMS:
            if atom in data:
                issues.append(f"MP4/MOV contains sensitive metadata atom {atom!r}")

    return issues


def _iter_files(root):
    for path in sorted(root.rglob("*")):
        rel = path.relative_to(root)
        if any(part in SKIP_DIRS for part in rel.parts):
            continue
        if path.is_file():
            yield path, rel


def _is_private_doc(rel):
    return len(rel.parts) == 1 and rel.name.endswith(".md") and any(
        rel.name.endswith(suffix)
        for suffix in (
            "_HANDOFF.md",
            "_ROADMAP.md",
            "_DESIGN_BASELINE.md",
            "_NATIVE_CLIENT_REVIEW.md",
            "_NATIVE_MODE_ANALYSIS.md",
            "_OPTIMIZATION_PLAN.md",
        )
    ) or (len(rel.parts) == 1 and "_INTERFACE_TEST" in rel.name and rel.name.endswith(".md"))


def audit_tree(root, *, strict_public=False, check_runtime_scoping=True):
    """Audit a repository tree and return a list of violation descriptions."""
    root = Path(root).resolve()
    violations = []

    project_path = root / "project.yml"
    info_path = root / "Sources/App/Info.plist"
    if not project_path.is_file():
        return [f"Missing {project_path}"]
    if not info_path.is_file():
        return [f"Missing {info_path}"]

    project_text = project_path.read_text(encoding="utf-8")
    project = ipa_build.read_project(project_text)
    info = plistlib.loads(info_path.read_bytes())

    if check_runtime_scoping:
        if project_text.count("type: app-extension") != 2:
            violations.append("project.yml must declare both Safari and Share app-extension targets")
        for suffix in (".safari", ".share"):
            expected_ext_id = f'"$(NX_BUNDLE_IDENTIFIER){suffix}"'
            if expected_ext_id not in project_text:
                violations.append(f"project.yml missing bundle-scoped extension identifier {expected_ext_id}")
        if not re.search(r'^    NX_URL_SCHEME:\s*"[a-z][a-z0-9+.-]*"[ \t]*$', project_text, re.MULTILINE):
            violations.append("project.yml missing project-level NX_URL_SCHEME setting")

    safari_info_path = root / "Extensions/SafariExtension/Info.plist"
    share_info_path = root / "Extensions/ShareExtension/Info.plist"
    manifest_path = root / "Extensions/SafariExtension/Resources/manifest.json"
    safari_info = None
    share_info = None
    if check_runtime_scoping:
        for label, ext_plist_path in (("SafariExtension", safari_info_path), ("ShareExtension", share_info_path)):
            if not ext_plist_path.is_file():
                violations.append(f"Missing {ext_plist_path.relative_to(root)}")
            else:
                parsed = plistlib.loads(ext_plist_path.read_bytes())
                if parsed.get("CFBundleIdentifier") != "$(PRODUCT_BUNDLE_IDENTIFIER)":
                    violations.append(f"{label} Info.plist CFBundleIdentifier must use $(PRODUCT_BUNDLE_IDENTIFIER)")
                if parsed.get("NXURLScheme") != "$(NX_URL_SCHEME)":
                    violations.append(f"{label} Info.plist NXURLScheme must use $(NX_URL_SCHEME)")
                if label == "SafariExtension":
                    safari_info = parsed
                else:
                    share_info = parsed

        if not manifest_path.is_file():
            violations.append("Missing Extensions/SafariExtension/Resources/manifest.json")
        else:
            try:
                manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            except json.JSONDecodeError as exc:
                violations.append(f"Invalid Extensions/SafariExtension/Resources/manifest.json: {exc}")
            else:
                if manifest.get("version") != project.version:
                    violations.append(
                        f"Safari manifest.json version must match MARKETING_VERSION ({project.version!r}), "
                        f"got {manifest.get('version')!r}"
                    )

    if info.get("CFBundleIdentifier") != "$(PRODUCT_BUNDLE_IDENTIFIER)":
        violations.append("Info.plist CFBundleIdentifier must use $(PRODUCT_BUNDLE_IDENTIFIER)")

    bg_ids = info.get("BGTaskSchedulerPermittedIdentifiers") or []
    if bg_ids != ["$(PRODUCT_BUNDLE_IDENTIFIER).transfer.refresh"]:
        violations.append(
            f"Info.plist BGTaskSchedulerPermittedIdentifiers must be bundle-scoped, got {bg_ids!r}"
        )

    # Runtime isolation checks on shared Swift source
    if check_runtime_scoping:
        keychain_path = root / "Sources/App/Services/KeychainStore.swift"
        if keychain_path.is_file():
            kc = keychain_path.read_text(encoding="utf-8")
            if 'private static let service = "org.nx.app.secrets"' in kc:
                violations.append("KeychainStore.swift must derive service from Bundle.main.bundleIdentifier")
            if "Bundle.main.bundleIdentifier" not in kc:
                violations.append("KeychainStore.swift missing Bundle.main.bundleIdentifier scoping")

        blocker_path = root / "Sources/App/Services/ContentBlockerManager.swift"
        if blocker_path.is_file():
            cb = blocker_path.read_text(encoding="utf-8")
            if 'private let identifier = "org.nx.adshield.v3"' in cb:
                violations.append("ContentBlockerManager.swift must derive identifier from Bundle.main.bundleIdentifier")
            if "Bundle.main.bundleIdentifier" not in cb:
                violations.append("ContentBlockerManager.swift missing Bundle.main.bundleIdentifier scoping")

        app_path = root / "Sources/App/NXApp.swift"
        if app_path.is_file():
            app_text = app_path.read_text(encoding="utf-8")
            if 'var schemes: Set<String> = ["nx"]' in app_text:
                violations.append("NXApp.swift must not pre-seed 'nx' scheme when CFBundleURLTypes declares another scheme")
            if "CFBundleURLTypes" not in app_text:
                violations.append("NXApp.swift must derive deep-link schemes from CFBundleURLTypes")

    if strict_public:
        for rel in PUBLIC_FORBIDDEN_DIRS_OR_FILES:
            if (root / rel).exists():
                violations.append(f"Forbidden path present in public tree: {rel}")

        for pattern in PUBLIC_FORBIDDEN_GLOBS:
            for matched in sorted(root.glob(pattern)):
                violations.append(f"Forbidden artifact present in public tree: {matched.relative_to(root)}")

        for ds_store in sorted(root.rglob(".DS_Store")):
            if ".git" not in ds_store.parts:
                violations.append(f"Forbidden .DS_Store present: {ds_store.relative_to(root)}")

        if project.name != "NX" or project.bundle_id != "org.nx.app" or project.display_name != "NX":
            violations.append(f"Public project.yml must target NX / org.nx.app, got {project}")
        if not re.search(r"^  bundleIdPrefix:\s*org\.nx$", project_text, re.MULTILINE):
            violations.append("Public project.yml must declare bundleIdPrefix: org.nx")
        if check_runtime_scoping:
            if not re.search(r'^    NX_URL_SCHEME:\s*"nx"[ \t]*$', project_text, re.MULTILINE):
                violations.append('Public project.yml must declare NX_URL_SCHEME: "nx"')
            for target_name in ("NXSafari", "NXShare"):
                if not re.search(rf"^  {target_name}:$", project_text, re.MULTILINE):
                    violations.append(f"Public project.yml must declare extension target {target_name}")

        if safari_info is not None and safari_info.get("CFBundleDisplayName") != "NX Safari":
            violations.append(
                f"Public SafariExtension Info.plist CFBundleDisplayName must be 'NX Safari', "
                f"got {safari_info.get('CFBundleDisplayName')!r}"
            )
        if share_info is not None and share_info.get("CFBundleDisplayName") != "NX":
            violations.append(
                f"Public ShareExtension Info.plist CFBundleDisplayName must be 'NX', "
                f"got {share_info.get('CFBundleDisplayName')!r}"
            )

        if info.get("CFBundleDisplayName") != "NX":
            violations.append(f"Public Info.plist CFBundleDisplayName must be 'NX', got {info.get('CFBundleDisplayName')!r}")
        url_types = info.get("CFBundleURLTypes") or []
        if (
            not url_types
            or url_types[0].get("CFBundleURLName") != "org.nx.url"
            or url_types[0].get("CFBundleURLSchemes") != ["nx"]
        ):
            violations.append(f"Public Info.plist CFBundleURLTypes must be org.nx.url / ['nx'], got {url_types!r}")
        for key, val in sorted(info.items()):
            if key.startswith("NS") and key.endswith("UsageDescription"):
                text_val = str(val)
                if "NX" not in text_val:
                    violations.append(f"Public Info.plist {key} must reference NX: {text_val!r}")

        wf_path = root / ".github/workflows/build-ipa.yml"
        if not wf_path.is_file():
            violations.append("Missing public .github/workflows/build-ipa.yml")
        else:
            wf = wf_path.read_text(encoding="utf-8")
            if "refs/tags/v{0}" not in wf:
                violations.append("Public workflow missing explicit vX.Y.Z tag-only release guard")
            if "github.ref == 'refs/heads/main'" in wf:
                violations.append("Public workflow must not publish releases on main pushes")
            if "update_altstore_source.py" not in wf:
                violations.append("Public workflow missing AltStore/SideStore source.json update step")

    for path, rel in _iter_files(root):
        if not strict_public and (_is_private_doc(rel) or rel.parts[0] == "scripts"):
            continue

        suffix = path.suffix.lower()
        if suffix in (".jpg", ".jpeg", ".png", ".mp4", ".mov", ".m4v"):
            for issue in scan_media_metadata(path):
                violations.append(f"{rel}: [media metadata] {issue}")
            continue
        if suffix in BINARY_EXTS:
            continue

        try:
            text = path.read_text(encoding="utf-8")
        except UnicodeDecodeError:
            continue

        if rel.parts[:3] == ("Sources", "App", "NativeReader") and "import WebKit" in text:
            violations.append(f"{rel}: NativeReader must not import WebKit")

        if (rel.parts[:2] == ("Sources", "App") or rel.parts[:1] == ("Extensions",)) and suffix == ".swift":
            for lineno, line in enumerate(text.splitlines(), 1):
                for label, rx in RUNTIME_ISOLATION_FORBIDDEN_APIS:
                    if rx.search(line):
                        violations.append(f"{rel}:{lineno}: [{label}] {line.strip()[:120]}")

        # Skip self-test regex fixture definitions in this script & its unit test
        if rel.as_posix() in (
            ".github/scripts/public_privacy_audit.py",
            "Tests/test_public_privacy_audit.py",
        ):
            continue

        for lineno, line in enumerate(text.splitlines(), 1):
            for label, rx in TEXT_PRIVACY_PATTERNS:
                if rx.search(line):
                    violations.append(f"{rel}:{lineno}: [{label}] {line.strip()[:120]}")

    return violations


def audit_git_hygiene(root, *, expected_user=None, expected_email=None, expected_remote=None):
    """Verify local Git repository isolation and author-email privacy."""
    root = Path(root).resolve()
    violations = []
    dot_git = root / ".git"
    if not dot_git.exists():
        return [f"Not a git repository: {root}"]
    if dot_git.is_file():
        violations.append(f"{root} uses a shared worktree .git pointer file; must be an independent repo")
        return violations

    def git_out(*args):
        res = subprocess.run(["git", "-C", str(root), *args], capture_output=True, text=True)
        return res.returncode, res.stdout.strip()

    _, name = git_out("config", "--local", "--get", "user.name")
    _, email = git_out("config", "--local", "--get", "user.email")
    if not name:
        violations.append("Local git user.name is not configured")
    if not email:
        violations.append("Local git user.email is not configured")
    elif not email.lower().endswith("@users.noreply.github.com"):
        violations.append(f"Local git user.email must use GitHub noreply privacy address, got {email!r}")

    if expected_user and name != expected_user:
        violations.append(f"Local git user.name expected {expected_user!r}, got {name!r}")
    if expected_email and email != expected_email:
        violations.append(f"Local git user.email expected {expected_email!r}, got {email!r}")

    _, remotes_raw = git_out("remote")
    remotes = [r for r in remotes_raw.splitlines() if r.strip()]
    if remotes != ["origin"]:
        violations.append(f"Expected single remote ['origin'], got {remotes!r}")
    else:
        _, origin_url = git_out("remote", "get-url", "origin")
        if expected_remote and origin_url != expected_remote:
            violations.append(f"origin URL expected {expected_remote!r}, got {origin_url!r}")
        if origin_url.startswith("https://github.com/"):
            violations.append(f"origin URL should use dedicated SSH host alias instead of shared HTTPS ({origin_url})")

    # Inspect commit history on branches and tags for non-noreply emails or privacy leaks
    rc, log_out = git_out(
        "log", "--branches", "--tags", "--format=%H\t%an\t%ae\t%cn\t%ce\t%s"
    )
    if rc == 0 and log_out:
        allowed_bot_emails = {"41898282+github-actions[bot]@users.noreply.github.com"}
        for line in log_out.splitlines():
            parts = line.split("\t", 5)
            if len(parts) < 6:
                continue
            sha, an, ae, cn, ce, subject = parts
            for role, addr in (("author", ae), ("committer", ce)):
                if not addr.lower().endswith("@users.noreply.github.com"):
                    violations.append(f"Commit {sha[:10]} {role} email is not noreply: {addr}")
                if expected_email and addr != expected_email and addr not in allowed_bot_emails:
                    violations.append(f"Commit {sha[:10]} {role} email {addr!r} does not match {expected_email!r}")
            if expected_user:
                for role, person in (("author", an), ("committer", cn)):
                    if person != expected_user and person != "github-actions[bot]":
                        violations.append(f"Commit {sha[:10]} {role} name {person!r} does not match {expected_user!r}")
            for label, rx in TEXT_PRIVACY_PATTERNS:
                if rx.search(subject):
                    violations.append(f"Commit {sha[:10]} subject matches [{label}]: {subject[:100]}")

    return violations


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path("."))
    parser.add_argument("--strict-public", action="store_true", help="Enforce strict public NX release rules")
    parser.add_argument("--check-git", action="store_true", help="Also verify local Git identity, remotes, and history")
    parser.add_argument("--expected-user", default=None)
    parser.add_argument("--expected-email", default=None)
    parser.add_argument("--expected-remote", default=None)
    args = parser.parse_args(argv)

    root = args.root.resolve()
    strict_public = args.strict_public or not (root / ".github/public/build-ipa.yml").is_file()
    violations = audit_tree(root, strict_public=strict_public)
    if args.check_git:
        violations.extend(
            audit_git_hygiene(
                root,
                expected_user=args.expected_user,
                expected_email=args.expected_email,
                expected_remote=args.expected_remote,
            )
        )

    if violations:
        print("Public privacy & integrity audit failed:", file=sys.stderr)
        for item in violations[:40]:
            print(f"  - {item}", file=sys.stderr)
        if len(violations) > 40:
            print(f"  ... and {len(violations) - 40} more", file=sys.stderr)
        return 1

    mode = "strict-public" if strict_public else "shared-source"
    print(f"Public privacy & integrity audit passed ({mode}): {root}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
