#!/usr/bin/env python3
"""Release Manager independently, composing a full installer from a verified Server Base."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
from urllib.parse import quote
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
MANAGER_TAG = re.compile(r"manager-v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\Z")
BASE_TAG = re.compile(r"server-v(20[0-9]{2})\.([0-9]{1,2})\.([0-9]+)\+([0-9]+)\Z")
HASH = re.compile(r"sha256:[0-9a-f]{64}\Z")


def digest(path):
    value = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            value.update(chunk)
    return value.hexdigest()


def run(args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def api(endpoint, *args):
    return json.loads(subprocess.check_output(["gh", "api", *args, endpoint], text=True))


def releases(repository):
    pages = json.loads(subprocess.check_output(
        ["gh", "api", "--paginate", "--slurp", "repos/" + repository + "/releases?per_page=100"], text=True))
    return [item for page in pages for item in page]


def manager_version(tag):
    match = MANAGER_TAG.fullmatch(tag)
    if not match:
        raise ValueError("Expected a stable manager-vX.Y.Z tag: " + tag)
    return tuple(map(int, match.groups()))


def base_version(tag):
    match = BASE_TAG.fullmatch(tag)
    if not match:
        raise ValueError("Expected a Server Base release tag: " + tag)
    parts = tuple(map(int, match.groups()))
    if not 1 <= parts[1] <= 12 or parts[2] >= 999 or parts[:2] < (2026, 11):
        raise ValueError("Invalid Server Base release: " + tag)
    return parts


def base_package(tag):
    base_version(tag)
    return "RStudioServerBase-" + tag[len("server-v"):].replace("+", "-") + "-arm64.pkg"


def package_names(tag, base_tag):
    manager_version(tag)
    base_version(base_tag)
    version = tag[len("manager-v"):]
    base = base_tag[len("server-v"):].replace("+", "-")
    return ("RStudioServerManager-" + version + "-arm64.pkg",
            "RStudioServer-" + base + "-Manager-" + version + "-arm64.pkg")


def asset(record, name):
    matches = [item for item in record.get("assets", []) if item["name"] == name]
    if len(matches) != 1 or not HASH.fullmatch(matches[0].get("digest") or ""):
        raise ValueError("Missing unique, checksummed release asset: " + name)
    return {key: matches[0][key] for key in ("id", "name", "digest")}


def latest_base(records):
    candidates = []
    for record in records:
        if record.get("draft") or record.get("prerelease") or "<!-- macos-server-base: 1 -->" not in record.get("body", ""):
            continue
        try:
            parts = base_version(record["tag_name"])
        except ValueError:
            continue
        candidates.append((parts, record))
    if not candidates:
        raise ValueError("No published Server Base exists. Run the Server Base workflow first.")
    selected = max(candidates, key=lambda item: item[0])[1]
    # An incomplete newest release is an error; never silently compose an older base.
    selected_assets = [asset(selected, name) for name in
                       (base_package(selected["tag_name"]), "PROVENANCE.json", "SHA256SUMS")]
    return selected, selected_assets


def latest_manager(records):
    candidates = []
    for record in records:
        if record.get("draft") or record.get("prerelease") or "<!-- rstudio-manager: 1 -->" not in record.get("body", ""):
            continue
        try:
            candidates.append((manager_version(record["tag_name"]), record))
        except ValueError:
            continue
    return max(candidates, key=lambda item: item[0])[1] if candidates else None


def make_plan(records, tag, commit, refresh=False):
    version = manager_version(tag)
    base, base_assets = latest_base(records)
    names = package_names(tag, base["tag_name"])
    current = next((record for record in records if record["tag_name"] == tag), None)
    base_marker = "<!-- manager-base-sha256: " + base_assets[0]["digest"] + " -->"
    if refresh and current and base_marker in current.get("body", "") and any(
            item["name"] == names[1] and HASH.fullmatch(item.get("digest") or "")
            for item in current.get("assets", [])) and any(
            item["name"] == base_assets[0]["name"] and item.get("digest") == base_assets[0]["digest"]
            for item in current.get("assets", [])):
        return None
    newest = latest_manager(records)
    return {"manager_tag": tag, "manager_version": tag[len("manager-v"):], "manager_commit": commit,
            "base_tag": base["tag_name"], "base_assets": base_assets,
            "manager_package": names[0], "full_package": names[1], "reuse_manager": refresh,
            "manager_asset": asset(current, names[0]) if refresh else None,
            "make_latest": newest is None or version >= manager_version(newest["tag_name"])}


def plan_command(args):
    records = releases(args.repository)
    tag = args.tag
    if args.refresh:
        current = latest_manager(records)
        if current is None:
            selected = None
        else:
            tag = current["tag_name"]
            commit = api("repos/" + args.repository + "/commits/" + quote(tag, safe=""))["sha"]
            selected = make_plan(records, tag, commit, refresh=True)
    else:
        if not tag:
            tag = "manager-v" + (ROOT / "manager/VERSION").read_text().strip()
        manager_version(tag)
        commit = subprocess.check_output(["git", "-C", str(ROOT), "rev-parse", "HEAD"], text=True).strip()
        selected = make_plan(records, tag, commit)
    output = {"count": int(selected is not None), "plan": selected or {}}
    print(json.dumps(output, indent=2))
    if os.environ.get("GITHUB_OUTPUT"):
        with open(os.environ["GITHUB_OUTPUT"], "a") as stream:
            stream.write("count=" + str(output["count"]) + "\nplan=" + json.dumps(output["plan"], separators=(",", ":")) + "\n")


def verify_base(plan, directory):
    for item in plan["base_assets"]:
        path = directory / item["name"]
        if path.is_symlink() or "sha256:" + digest(path) != item["digest"]:
            raise ValueError("Base download digest mismatch: " + item["name"])
    record = json.loads((directory / "PROVENANCE.json").read_text())
    package = base_package(plan["base_tag"])
    if (record.get("component") != "server-base" or record.get("service_api") != 1
            or record.get("architecture") != "arm64"
            or record.get("upstream_tag") != plan["base_tag"].removeprefix("server-")
            or record.get("package_file") != package
            or record.get("package_sha256") != digest(directory / package)):
        raise ValueError("Base provenance does not match the selected native Server Base")
    sums = read_sums(directory / "SHA256SUMS")
    for name in (package, "PROVENANCE.json"):
        if sums.get(name) != digest(directory / name):
            raise ValueError("Base checksum record mismatch: " + name)
    return record


def download_command(args):
    plan = json.loads(args.plan.read_text())
    args.output.mkdir(parents=True, exist_ok=True)
    for item in plan["base_assets"]:
        if Path(item["name"]).name != item["name"] or not HASH.fullmatch(item["digest"]):
            raise ValueError("Invalid base asset record")
        with (args.output / item["name"]).open("wb") as stream:
            run(["gh", "api", "-H", "Accept: application/octet-stream",
                 "repos/" + args.repository + "/releases/assets/" + str(int(item["id"]))], stdout=stream)
    verify_base(plan, args.output)


def download_manager_command(args):
    plan = json.loads(args.plan.read_text())
    item = plan["manager_asset"]
    if not plan["reuse_manager"] or item["name"] != plan["manager_package"]:
        raise ValueError("No published Manager component selected for reuse")
    args.output.mkdir(parents=True, exist_ok=True)
    path = args.output / item["name"]
    with path.open("wb") as stream:
        run(["gh", "api", "-H", "Accept: application/octet-stream",
             "repos/" + args.repository + "/releases/assets/" + str(int(item["id"]))], stdout=stream)
    if "sha256:" + digest(path) != item["digest"]:
        raise ValueError("Published Manager component digest mismatch")


def distribution(base_path, base_pkg_version, manager_path, manager_pkg_version):
    root = ET.Element("installer-gui-script", {"minSpecVersion": "2"})
    ET.SubElement(root, "title").text = "RStudio Server and Manager"
    ET.SubElement(root, "options", {"customize": "never", "require-scripts": "false", "hostArchitectures": "arm64"})
    ET.SubElement(root, "domains", {"enable_anywhere": "false", "enable_currentUserHome": "false", "enable_localSystem": "true"})
    os_versions = ET.SubElement(root, "allowed-os-versions")
    ET.SubElement(os_versions, "os-version", {"min": "13.0"})
    outline = ET.SubElement(root, "choices-outline")
    for name, identifier, path, version in (
        ("server-base", "org.rstudio.RStudioServer.pkg", base_path, base_pkg_version),
        ("manager", "org.rstudio.RStudioServerManager.pkg", manager_path, manager_pkg_version),
    ):
        ET.SubElement(outline, "line", {"choice": name})
        choice = ET.SubElement(root, "choice", {"id": name, "visible": "false"})
        ET.SubElement(choice, "pkg-ref", {"id": identifier})
        ET.SubElement(root, "pkg-ref", {"id": identifier, "version": version}).text = path.name
    return ET.tostring(root, encoding="unicode", xml_declaration=True)


def package_version(path, identifier):
    with tempfile.TemporaryDirectory(prefix="rstudio-pkg-inspect-") as directory:
        expanded = Path(directory) / "expanded"
        run(["/usr/sbin/pkgutil", "--expand", str(path), str(expanded)], stdout=subprocess.DEVNULL)
        info = ET.parse(expanded / "PackageInfo").getroot()
        if info.get("identifier") != identifier or not info.get("version"):
            raise ValueError("Unexpected component package: " + path.name)
        return info.get("version")


def compose_command(args):
    plan = json.loads(args.plan.read_text())
    verify_base(plan, args.base)
    base = (args.base / base_package(plan["base_tag"])).resolve()
    manager = (args.output / plan["manager_package"]).resolve()
    base_version_string = package_version(base, "org.rstudio.RStudioServer.pkg")
    version = package_version(manager, "org.rstudio.RStudioServerManager.pkg")
    if version != plan["manager_version"]:
        raise ValueError("Manager component version does not match the release")
    with tempfile.TemporaryDirectory(prefix="rstudio-full-installer-") as directory:
        xml = Path(directory) / "Distribution.xml"
        xml.write_text(distribution(base, base_version_string, manager, version))
        command = ["/usr/bin/productbuild", "--distribution", str(xml), "--package-path", str(base.parent),
                   "--package-path", str(manager.parent)]
        if os.environ.get("RSTUDIO_MACOS_INSTALLER_IDENTITY"):
            command += ["--sign", os.environ["RSTUDIO_MACOS_INSTALLER_IDENTITY"]]
        run(command + [str((args.output / plan["full_package"]).resolve())])


def read_sums(path):
    values = {}
    for line in path.read_text().splitlines():
        expected, name = line.split("  ", 1)
        if Path(name).name != name or name in values or not re.fullmatch(r"[0-9a-f]{64}", expected):
            raise ValueError("Invalid or duplicate checksum entry")
        values[name] = expected
    return values


def record_command(args):
    plan = json.loads(args.plan.read_text())
    base = verify_base(plan, args.base)
    actual = subprocess.check_output(["git", "-C", str(ROOT), "rev-parse", "HEAD"], text=True).strip()
    if actual != plan["manager_commit"] or (ROOT / "manager/VERSION").read_text().strip() != plan["manager_version"]:
        raise ValueError("Checked-out Manager source does not match the build plan")
    if subprocess.check_output(["git", "-C", str(ROOT), "status", "--porcelain", "--untracked-files=no"], text=True).strip():
        raise ValueError("Commit tracked Manager source changes before recording a release")
    names = [plan["manager_package"], plan["full_package"]]
    if not all((args.output / name).is_file() for name in names):
        raise ValueError("Both completed installer variants are required")
    # Publish the exact verified Base beside the two Manager variants. Never
    # unpack or rebuild it when assembling a Manager release.
    package = base_package(plan["base_tag"])
    shutil.copyfile(args.base / package, args.output / package)
    names.insert(0, package)
    source_name = "RStudioServerManager-" + plan["manager_version"] + "-source.tar.gz"
    run(["git", "-C", str(ROOT), "archive", "--format=tar.gz", "--prefix=rstudio-server-manager/",
         "--output=" + str((args.output / source_name).resolve()), "HEAD"])
    workflow = (os.environ.get("GITHUB_SERVER_URL", "https://github.com") + "/" + args.repository
                + "/actions/runs/" + os.environ.get("GITHUB_RUN_ID", "local"))
    record = {"component": "manager", "schema": 1, "manager_tag": plan["manager_tag"],
              "manager_commit": actual, "base_tag": plan["base_tag"], "base_provenance": base,
              "architecture": "arm64", "workflow_url": workflow,
              "app_signing": "ad hoc", "package_signing": "unsigned"}
    (args.output / "PROVENANCE.json").write_text(json.dumps(record, indent=2) + "\n")
    notes = ("RStudio Server Manager " + plan["manager_version"] + " for macOS arm64.\n\n"
             "All three installers are available together; choose the component you need:\n\n"
             "- **" + names[0] + "**: Server Base only, without the Manager. "
             "Quit Server R sessions before updating Base.\n"
             "- **" + names[1] + "**: only the Manager and its administration helpers. "
             "Quit the Manager before updating; existing Server sessions can keep running. "
             "Requires an installed Server Base (legacy RStudioServer.app is also supported) to run the Server.\n"
             "- **" + names[2] + "**: the same Manager plus the latest published Server Base, "
             + plan["base_tag"] + ". Quit all Server R sessions before installing the full package.\n\n"
             "The base installer prepares authentication/configuration and enables startup on first install. "
             "Approve background activity in System Settings > Login Items if macOS requests it. "
             "R is installed separately. Existing settings and user homes are preserved.\n\n"
             "For R environment switching, enable RStudioServer.app in System Settings > "
             "Privacy & Security > Full Disk Access, then restart Manager and Server. "
             "The app provides a shortcut to that settings page; macOS requires manual approval.\n\n"
             "Community port; apps are ad hoc signed and PKGs are unsigned. Developer ID signing and "
             "Apple notarization are not configured.\n\n"
             "[Matching Server Base and full Server source](https://github.com/" + args.repository
             + "/releases/tag/" + quote(plan["base_tag"], safe="") + "). "
             "Matching Manager source, provenance and checksums are attached.\n\n"
             "[Exact Manager source](https://github.com/" + args.repository + "/tree/" + actual + "). "
             "[Build records](" + workflow + ").\n\n<!-- rstudio-manager: 1 -->\n"
             "<!-- manager-base-sha256: " + plan["base_assets"][0]["digest"] + " -->\n")
    (args.output / "RELEASE-NOTES.md").write_text(notes)
    names += [source_name, "PROVENANCE.json", "RELEASE-NOTES.md"]
    (args.output / "SHA256SUMS").write_text("".join(digest(args.output / name) + "  " + name + "\n" for name in names))


def publish_command(args):
    plan = json.loads(args.plan.read_text())
    tag = plan["manager_tag"]
    manager_version(tag)
    expected = {base_package(plan["base_tag"]), *package_names(tag, plan["base_tag"]), "RStudioServerManager-" + plan["manager_version"]
                + "-source.tar.gz", "PROVENANCE.json", "RELEASE-NOTES.md"}
    sums = read_sums(args.output / "SHA256SUMS")
    if set(sums) != expected:
        raise ValueError("Incomplete Manager release assets")
    for name, value in sums.items():
        path = args.output / name
        if path.is_symlink() or digest(path) != value:
            raise ValueError("Manager release asset digest mismatch: " + name)
    record = json.loads((args.output / "PROVENANCE.json").read_text())
    if (record.get("component") != "manager" or record.get("manager_tag") != tag
            or record.get("manager_commit") != plan["manager_commit"] or record.get("base_tag") != plan["base_tag"]):
        raise ValueError("Manager release provenance mismatch")
    package = base_package(plan["base_tag"])
    base_digest = "sha256:" + digest(args.output / package)
    if (base_digest != plan["base_assets"][0]["digest"]
            or record.get("base_provenance", {}).get("package_sha256") != base_digest.removeprefix("sha256:")):
        raise ValueError("Standalone Base does not match the composed release provenance")
    # Create/verify the source tag before publishing; never move an existing Manager tag.
    endpoint = "repos/" + args.repository
    reference = endpoint + "/git/ref/tags/" + quote(tag, safe="")
    result = subprocess.run(["gh", "api", reference], capture_output=True, text=True)
    if result.returncode:
        if "HTTP 404" not in result.stderr:
            raise RuntimeError(result.stderr)
        run(["gh", "api", "--method", "POST", endpoint + "/git/refs",
             "-f", "ref=refs/tags/" + tag, "-f", "sha=" + plan["manager_commit"]])
    elif api(endpoint + "/commits/" + quote(tag, safe=""))["sha"] != plan["manager_commit"]:
        raise ValueError("Existing Manager tag points to different source")
    current = next((item for item in releases(args.repository) if item["tag_name"] == tag), None)
    if current is None:
        payload = {"tag_name": tag, "target_commitish": plan["manager_commit"], "draft": True,
                   "name": "RStudio Server Manager " + plan["manager_version"]}
        current = json.loads(subprocess.check_output(["gh", "api", "--method", "POST", endpoint + "/releases",
                                                      "--input", "-"], input=json.dumps(payload), text=True))
    if current.get("tag_name") != tag or not current.get("id"):
        raise ValueError("Unexpected Manager release response")
    all_names = sorted(expected) + ["SHA256SUMS"]
    for name in all_names:
        existing = next((item for item in current.get("assets", []) if item["name"] == name), {})
        if existing.get("digest") != "sha256:" + digest(args.output / name):
            run(["gh", "release", "upload", tag, "--repo", args.repository, "--clobber", str(args.output / name)])
    uploaded = api(endpoint + "/releases/" + str(current["id"]))
    for name in all_names:
        if asset(uploaded, name)["digest"] != "sha256:" + digest(args.output / name):
            raise ValueError("Uploaded Manager asset digest mismatch: " + name)
    # Remove obsolete Base/Full packages only after all current assets verify.
    full_pattern = re.compile(r"RStudioServer-[0-9.-]+-Manager-" + re.escape(plan["manager_version"]) + r"-arm64\.pkg\Z")
    base_pattern = re.compile(r"RStudioServerBase-[0-9.-]+-arm64\.pkg\Z")
    for item in uploaded["assets"]:
        if ((full_pattern.fullmatch(item["name"]) and item["name"] != plan["full_package"])
                or (base_pattern.fullmatch(item["name"]) and item["name"] != package)):
            run(["gh", "api", "--method", "DELETE", endpoint + "/releases/assets/" + str(item["id"])])
    run(["gh", "release", "edit", tag, "--repo", args.repository,
         "--title", "RStudio Server " + plan["base_tag"].removeprefix("server-v") + " · Manager " + plan["manager_version"],
         "--notes-file", str(args.output / "RELEASE-NOTES.md"), "--draft=false",
         "--latest=" + str(plan["make_latest"]).lower()])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("plan", "download", "download_manager", "compose", "record", "publish"):
        command = commands.add_parser(name.replace("_", "-"))
        command.set_defaults(run=globals()[name + "_command"])
        if name in ("plan", "download", "download_manager", "record", "publish"):
            command.add_argument("--repository", required=True)
        if name == "plan":
            command.add_argument("--tag", default="")
            command.add_argument("--refresh", action="store_true")
        else:
            command.add_argument("--plan", type=Path, required=True)
            command.add_argument("--output", type=Path, required=True)
        if name in ("compose", "record"):
            command.add_argument("--base", type=Path, required=True)
    args = parser.parse_args()
    if hasattr(args, "repository") and not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", args.repository):
        parser.error("Expected owner/repository")
    try:
        args.run(args)
    except (ValueError, RuntimeError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, str(error) + "\n")


if __name__ == "__main__":
    main()
