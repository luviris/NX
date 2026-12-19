"""Publish verified NX builds strictly from an explicit matching vX.Y.Z tag."""
import json
import os
from pathlib import Path
import subprocess

from ipa_build import PROJECT_SPEC, read_project


def api(path, *args):
    result = subprocess.check_output(["gh", "api", f"repos/{os.environ['GH_REPO']}/{path}", *args])
    return json.loads(result)


def tag_commit(tag):
    # A prefix can match several builds. Only the exact ref can own this release.
    for ref in api(f"git/matching-refs/tags/{tag}"):
        if ref["ref"] == f"refs/tags/{tag}":
            obj = ref["object"]
            while obj["type"] == "tag":
                obj = api("git/tags/" + obj["sha"])["object"]
            return obj["sha"]
    return None


def release_tag(project, ref, sha):
    version = "v" + project.version
    if ref != "refs/tags/" + version or tag_commit(version) != sha:
        raise ValueError("Releases may only be published from an explicit matching vX.Y.Z tag.")
    return version


def delete_release(release_id):
    subprocess.run(
        ["gh", "api", f"repos/{os.environ['GH_REPO']}/releases/{release_id}", "-X", "DELETE"],
        check=True,
    )


def cleanup_untagged_drafts(tag):
    """Remove orphaned untagged draft releases left behind when a release tag is recreated."""
    releases = api("releases?per_page=20")
    if not isinstance(releases, list):
        return
    title = f"NX {tag}"
    for rel in releases:
        rel_id = rel.get("id")
        rel_tag = str(rel.get("tag_name") or "")
        if rel.get("draft") is True and rel.get("name") == title and rel_tag.startswith("untagged-") and rel_id:
            delete_release(rel_id)


def publish(project, ref, sha, directory):
    ipa = directory / project.artifact_names()[0]
    files = [ipa, directory / "SHA256SUMS"]
    if not all(path.is_file() and path.stat().st_size for path in files):
        raise ValueError("Expected official IPA and checksum file.")
    if set(directory.glob("*.ipa")) != {ipa}:
        raise ValueError("Only the official IPA may be published.")

    tag = release_tag(project, ref, sha)
    commit_marker = f"对应提交 `{sha[:12]}`"
    releases = api("releases?per_page=20")
    if isinstance(releases, list):
        matching = [rel for rel in releases if rel.get("tag_name") == tag]
        for rel in matching:
            names = {asset.get("name") for asset in rel.get("assets") or []}
            body = str(rel.get("body") or "")
            if (
                not rel.get("draft")
                and all(path.name in names for path in files)
                and commit_marker in body
            ):
                print(f"Release {tag} already contains the official IPA and checksum for {sha[:12]}.")
                return
        for rel in matching:
            if rel.get("id"):
                delete_release(rel["id"])

    # A slower build of an older commit must not displace the current release.
    latest = api("git/ref/heads/main")["object"]["sha"] == sha
    message = subprocess.check_output(["git", "log", "-1", "--format=%B"], text=True).strip()
    notes = (f"{message}\n\n适用于 iOS / iPadOS {project.minimum_os} 及以上，安装前需要自签。\n\n"
             f"- `{ipa.name}` 包含主应用、Safari 扩展与系统分享扩展。\n"
             f"- `SHA256SUMS` 用于校验安装包。\n\n{commit_marker}")
    subprocess.run(["gh", "release", "create", tag, *files, "--verify-tag",
                    "--title", f"NX {tag}", "--notes-file", "-", "--latest=" + str(latest).lower()],
                   input=notes, text=True, check=True)
    cleanup_untagged_drafts(tag)


if __name__ == "__main__":
    if os.environ["GITHUB_EVENT_NAME"] != "push":
        raise SystemExit("Only tag push builds can publish releases.")
    commit = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    if commit != os.environ["GITHUB_SHA"]:
        raise SystemExit("The checkout does not match the triggering commit.")
    publish(read_project(PROJECT_SPEC.read_text(encoding="utf-8")),
            os.environ["GITHUB_REF"], commit, Path("build/ipa"))
