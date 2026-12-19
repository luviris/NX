"""Build and publish the AltStore / SideStore source.json manifest for NX releases."""
import argparse
import base64
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys

from ipa_build import MAIN_ID, PROJECT_SPEC, read_project
from publish_release import release_tag

SOURCE_BRANCH = "altstore"
SOURCE_FILE = "source.json"
BOT_NAME = "github-actions[bot]"
BOT_EMAIL = "41898282+github-actions[bot]@users.noreply.github.com"

APP_SUBTITLE = "开源、无广告的 iOS / iPadOS 原生 X 客户端"
APP_DESCRIPTION = (
    "纯开源、无广告、无第三方追踪 SDK 的 iOS / iPadOS 原生 X（Twitter）自签客户端。"
    "支持 SQLite WAL 离线秒开缓存与跨页 0 pt 保位、可折叠对话树、全功能原生互动与串推创作、"
    "画中画与 Metal GPU 实时超分播放、原图/MP4 下载与 Google Drive 上传、"
    "端侧语种检测翻译/AI 摘要与 Vision OCR、iPadOS 多栏快捷键、多账号容器与内置代理，"
    "并内置 Safari 网页跳转与系统分享扩展。"
)
SOURCE_DESCRIPTION = (
    "NX 官方开源发布源。所有未签名 IPA 均由 GitHub Actions 从公开源码自动编译校验，"
    "支持在 AltStore / SideStore 中订阅并接收正式版更新通知。"
)
APP_TINT_COLOR = "#1D9BF0"
ICON_REL_PATH = "Sources/App/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
INFO_PLIST_PATH = Path("Sources/App/Info.plist")

OFFICIAL_IPA_RE = re.compile(
    r"^NX-v([0-9]+\.[0-9]+\.[0-9]+)-b([0-9]+(?:\.[0-9]+){0,2})-unsigned\.ipa$"
)
MIN_OS_RE = re.compile(r"iOS\s*(?:/\s*iPadOS\s*)?([0-9]+\.[0-9]+)")
SHA256_RE = re.compile(r"^([0-9a-fA-F]{64})\s+\*?(.+?)\s*$")
REPO_RE = re.compile(r"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$")


def validate_repo(repo):
    if not repo or not REPO_RE.fullmatch(repo):
        raise ValueError(f"Invalid GitHub repository identifier: {repo!r}")
    return repo


def gh_api(path, *, method="GET", payload=None, allow_404=False):
    cmd = ["gh", "api", path]
    if method != "GET":
        cmd.extend(["-X", method])
    stdin_text = None
    if payload is not None:
        cmd.extend(["--input", "-"])
        stdin_text = json.dumps(payload, ensure_ascii=False)
    result = subprocess.run(cmd, input=stdin_text, text=True, capture_output=True)
    if result.returncode != 0:
        if allow_404 and ("404" in result.stderr or "Not Found" in result.stderr):
            return None
        raise RuntimeError(f"gh api {method} {path} failed: {result.stderr.strip()}")
    return json.loads(result.stdout) if result.stdout.strip() else None


def read_privacy_permissions(info_plist_path=INFO_PLIST_PATH):
    info = plistlib.loads(Path(info_plist_path).read_bytes())
    privacy = {}
    for key in sorted(info):
        if key.startswith("NS") and key.endswith("UsageDescription"):
            value = info[key]
            if isinstance(value, str) and value.strip():
                privacy[key] = value.strip()
    return privacy


def read_sha256sums(checksum_path):
    mapping = {}
    path = Path(checksum_path)
    if not path.is_file():
        return mapping
    for line in path.read_text(encoding="utf-8").splitlines():
        match = SHA256_RE.match(line.strip())
        if match:
            mapping[Path(match.group(2)).name] = match.group(1).lower()
    return mapping


def version_sort_key(entry):
    ver = tuple(int(part) for part in str(entry.get("version", "0")).split(".") if part.isdigit())
    build = tuple(int(part) for part in str(entry.get("buildVersion", "0")).split(".") if part.isdigit())
    return (ver, build, str(entry.get("date", "")))


def _normalize_iso_date(value):
    if not value:
        return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    text = str(value).strip()
    if re.fullmatch(r"\d{4}-\d{2}-\d{2}", text):
        return text + "T00:00:00Z"
    return text


def _extract_min_os(body, fallback):
    if body:
        match = MIN_OS_RE.search(body)
        if match:
            return match.group(1)
    return fallback


def _existing_versions_by_key(previous_source):
    lookup = {}
    if not isinstance(previous_source, dict):
        return lookup
    for app in previous_source.get("apps", []):
        if app.get("bundleIdentifier") != MAIN_ID:
            continue
        for item in app.get("versions", []):
            key = (str(item.get("version", "")), str(item.get("buildVersion", "")))
            if key[0]:
                lookup[key] = item
    return lookup


def collect_versions(repo, releases, project, *, current_ipa_path=None, current_checksums=None,
                     current_notes=None, current_date=None, previous_source=None):
    """Aggregate official releases into sorted AltStore/SideStore version entries."""
    repo = validate_repo(repo)
    previous_lookup = _existing_versions_by_key(previous_source)
    checksums = dict(current_checksums or {})
    entries = {}

    for rel in releases or []:
        if rel.get("draft") or rel.get("prerelease"):
            continue
        tag = str(rel.get("tag_name") or "").strip()
        if not tag.startswith("v"):
            continue
        expected_version = tag[1:]
        body = str(rel.get("body") or "").strip()
        published_at = _normalize_iso_date(rel.get("published_at") or rel.get("created_at"))

        for asset in rel.get("assets") or []:
            name = str(asset.get("name") or "")
            match = OFFICIAL_IPA_RE.fullmatch(name)
            if not match:
                continue
            version, build = match.group(1), match.group(2)
            if version != expected_version:
                continue
            size = int(asset.get("size") or 0)
            if size <= 0:
                continue
            download_url = (
                str(asset.get("browser_download_url") or "").strip()
                or f"https://github.com/{repo}/releases/download/{tag}/{name}"
            )
            prev = previous_lookup.get((version, build), {})
            entry = {
                "version": version,
                "buildVersion": build,
                "date": published_at,
                "localizedDescription": body or f"NX {tag}",
                "downloadURL": download_url,
                "size": size,
                "minOSVersion": prev.get("minOSVersion") or _extract_min_os(body, project.minimum_os),
            }
            sha256 = checksums.get(name) or prev.get("sha256")
            if sha256:
                entry["sha256"] = sha256
            entries[(version, build)] = entry
            break

    if current_ipa_path is not None:
        ipa_path = Path(current_ipa_path)
        ipa_name = ipa_path.name
        match = OFFICIAL_IPA_RE.fullmatch(ipa_name)
        if not match or match.group(1) != project.version or match.group(2) != project.build:
            raise ValueError(f"Current IPA {ipa_name!r} does not match official project release v{project.version} ({project.build}).")
        size = ipa_path.stat().st_size
        if size <= 0:
            raise ValueError(f"Current IPA {ipa_name!r} is empty.")
        key = (project.version, project.build)
        existing = entries.get(key)
        prev = previous_lookup.get(key, {})
        tag = f"v{project.version}"
        entry = {
            "version": project.version,
            "buildVersion": project.build,
            "date": existing["date"] if existing else _normalize_iso_date(current_date),
            "localizedDescription": (existing["localizedDescription"] if existing else None)
            or (current_notes.strip() if current_notes else f"NX {tag}"),
            "downloadURL": f"https://github.com/{repo}/releases/download/{tag}/{ipa_name}",
            "size": size,
            "minOSVersion": project.minimum_os,
        }
        sha256 = checksums.get(ipa_name) or (existing.get("sha256") if existing else None) or prev.get("sha256")
        if sha256:
            entry["sha256"] = sha256
        entries[key] = entry

    ordered = sorted(entries.values(), key=version_sort_key, reverse=True)
    if not ordered:
        raise ValueError("No official release versions found to publish into source.json.")
    return ordered


def build_source(repo, project, versions, privacy_permissions):
    """Build an AltStore 2.0 + SideStore + legacy-AltStore compatible source.json document."""
    repo = validate_repo(repo)
    if project.bundle_id != MAIN_ID:
        raise ValueError(f"AltStore public source only publishes {MAIN_ID}, got {project.bundle_id}")
    if not versions:
        raise ValueError("At least one version entry is required.")

    owner = repo.split("/", 1)[0]
    icon_url = f"https://raw.githubusercontent.com/{repo}/main/{ICON_REL_PATH}"
    source_url = f"https://raw.githubusercontent.com/{repo}/{SOURCE_BRANCH}/{SOURCE_FILE}"
    latest = versions[0]

    app_entry = {
        "name": project.display_name,
        "bundleIdentifier": project.bundle_id,
        "developerName": owner,
        "subtitle": APP_SUBTITLE,
        "localizedDescription": APP_DESCRIPTION,
        "iconURL": icon_url,
        "tintColor": APP_TINT_COLOR,
        "category": "social",
        "screenshotURLs": [],
        # Legacy top-level fields kept alongside versions[] for broad AltStore/SideStore compatibility.
        "version": latest["version"],
        "versionDate": latest["date"],
        "versionDescription": latest["localizedDescription"],
        "downloadURL": latest["downloadURL"],
        "size": latest["size"],
        "versions": versions,
        "appPermissions": {
            "entitlements": [],
            "privacy": dict(privacy_permissions),
        },
    }

    news = []
    for item in versions[:5]:
        tag = f"v{item['version']}"
        first_line = item["localizedDescription"].splitlines()[0].strip() if item["localizedDescription"] else f"NX {tag}"
        news.append({
            "title": f"NX {tag} 发布",
            "identifier": f"release-{tag}-b{item['buildVersion']}",
            "caption": first_line[:140],
            "date": item["date"],
            "tintColor": APP_TINT_COLOR,
            "appID": project.bundle_id,
            "notify": True,
            "url": f"https://github.com/{repo}/releases/tag/{tag}",
        })

    return {
        "name": "NX",
        "identifier": f"{project.bundle_id}.source",
        "sourceURL": source_url,
        "subtitle": APP_SUBTITLE,
        "description": SOURCE_DESCRIPTION,
        "iconURL": icon_url,
        "website": f"https://github.com/{repo}",
        "tintColor": APP_TINT_COLOR,
        "featuredApps": [project.bundle_id],
        "apps": [app_entry],
        "news": news,
    }


def fetch_existing_source(repo):
    """Read existing source.json and blob sha from the dedicated altstore branch if present."""
    repo = validate_repo(repo)
    response = gh_api(f"repos/{repo}/contents/{SOURCE_FILE}?ref={SOURCE_BRANCH}", allow_404=True)
    if not response or response.get("type") != "file":
        return None, None, None
    raw_bytes = base64.b64decode(response["content"])
    raw_text = raw_bytes.decode("utf-8")
    try:
        parsed = json.loads(raw_text)
    except json.JSONDecodeError:
        parsed = None
    return parsed, raw_text, response["sha"]


def publish_source_to_branch(repo, source_doc, tag):
    """Idempotently publish source.json to the dedicated orphan altstore branch via GitHub API."""
    repo = validate_repo(repo)
    rendered = json.dumps(source_doc, ensure_ascii=False, indent=2) + "\n"
    encoded = base64.b64encode(rendered.encode("utf-8")).decode("ascii")
    commit_message = f"Update AltStore/SideStore source for {tag}"

    branch_ref = gh_api(f"repos/{repo}/git/ref/heads/{SOURCE_BRANCH}", allow_404=True)
    if branch_ref is None:
        blob = gh_api(
            f"repos/{repo}/git/blobs",
            method="POST",
            payload={"content": rendered, "encoding": "utf-8"},
        )
        tree = gh_api(
            f"repos/{repo}/git/trees",
            method="POST",
            payload={
                "tree": [{
                    "path": SOURCE_FILE,
                    "mode": "100644",
                    "type": "blob",
                    "sha": blob["sha"],
                }]
            },
        )
        commit = gh_api(
            f"repos/{repo}/git/commits",
            method="POST",
            payload={
                "message": commit_message,
                "tree": tree["sha"],
                "parents": [],
                "author": {"name": BOT_NAME, "email": BOT_EMAIL},
                "committer": {"name": BOT_NAME, "email": BOT_EMAIL},
            },
        )
        gh_api(
            f"repos/{repo}/git/refs",
            method="POST",
            payload={"ref": f"refs/heads/{SOURCE_BRANCH}", "sha": commit["sha"]},
        )
        print(f"Created branch {SOURCE_BRANCH} with {SOURCE_FILE} for {tag}.")
        return True

    _, existing_text, existing_sha = fetch_existing_source(repo)
    if existing_text == rendered:
        print(f"{SOURCE_FILE} on branch {SOURCE_BRANCH} is already up to date for {tag}.")
        return False

    payload = {
        "message": commit_message,
        "content": encoded,
        "branch": SOURCE_BRANCH,
        "committer": {"name": BOT_NAME, "email": BOT_EMAIL},
        "author": {"name": BOT_NAME, "email": BOT_EMAIL},
    }
    if existing_sha:
        payload["sha"] = existing_sha
    gh_api(f"repos/{repo}/contents/{SOURCE_FILE}", method="PUT", payload=payload)
    print(f"Updated {SOURCE_FILE} on branch {SOURCE_BRANCH} for {tag}.")
    return True


def fetch_releases(repo):
    repo = validate_repo(repo)
    releases = gh_api(f"repos/{repo}/releases?per_page=100")
    return releases if isinstance(releases, list) else []


def update_live_source(repo, project, ref, sha, directory, info_plist_path=INFO_PLIST_PATH):
    tag = release_tag(project, ref, sha)
    ipa = Path(directory) / project.artifact_names()[0]
    checksums = read_sha256sums(Path(directory) / "SHA256SUMS")
    previous_source, _, _ = fetch_existing_source(repo)
    releases = fetch_releases(repo)
    message = subprocess.check_output(["git", "log", "-1", "--format=%B"], text=True).strip()
    versions = collect_versions(
        repo,
        releases,
        project,
        current_ipa_path=ipa,
        current_checksums=checksums,
        current_notes=message,
        previous_source=previous_source,
    )
    privacy = read_privacy_permissions(info_plist_path)
    source_doc = build_source(repo, project, versions, privacy)
    publish_source_to_branch(repo, source_doc, tag)
    return source_doc


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", type=Path, default=Path("build/ipa"))
    parser.add_argument("--output", type=Path, help="Write generated source.json locally instead of pushing.")
    args = parser.parse_args()

    project = read_project(PROJECT_SPEC.read_text(encoding="utf-8"))
    repo = validate_repo(os.environ["GH_REPO"])

    if args.output:
        ipa = args.directory / project.artifact_names()[0]
        checksums = read_sha256sums(args.directory / "SHA256SUMS")
        versions = collect_versions(
            repo,
            [],
            project,
            current_ipa_path=ipa,
            current_checksums=checksums,
        )
        doc = build_source(repo, project, versions, read_privacy_permissions())
        args.output.write_text(json.dumps(doc, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        return 0

    if os.environ.get("GITHUB_EVENT_NAME") != "push":
        raise SystemExit("Only tag push builds can update the AltStore/SideStore source.")
    commit = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    if commit != os.environ["GITHUB_SHA"]:
        raise SystemExit("The checkout does not match the triggering commit.")
    update_live_source(repo, project, os.environ["GITHUB_REF"], commit, args.directory)
    return 0


if __name__ == "__main__":
    sys.exit(main())
