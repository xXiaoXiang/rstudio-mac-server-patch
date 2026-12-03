import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
from types import SimpleNamespace
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("manager_release", ROOT / "tools/manager_release.py")
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)


def base_record(tag="server-v2026.11.1+204"):
    return {"id": 1, "tag_name": tag, "draft": False, "prerelease": False,
            "body": "<!-- macos-server-base: 1 -->",
            "assets": [{"id": index + 1, "name": name, "digest": "sha256:" + "1" * 64}
                       for index, name in enumerate((release.base_package(tag), "PROVENANCE.json", "SHA256SUMS"))]}


class PlanningTests(unittest.TestCase):
    def test_manager_versions_are_independent_and_strict(self):
        self.assertEqual(release.manager_version("manager-v1.12.3"), (1, 12, 3))
        for name in ("main", "manager-v01.0.0", "manager-v1.0.0-beta", "manager-v1.0.0\n", "v2026.11.1+204"):
            with self.subTest(name=name), self.assertRaises(ValueError):
                release.manager_version(name)

    def test_legacy_complete_release_cannot_be_used_as_a_base(self):
        legacy = dict(base_record(), tag_name="v2026.11.1+204", body="<!-- macos-patch-revision: 3 -->")
        with self.assertRaisesRegex(ValueError, "No published Server Base"):
            release.latest_base([legacy])

    def test_latest_base_is_sorted_numerically_and_excludes_drafts(self):
        records = [base_record("server-v2026.11.1+9"), base_record("server-v2026.11.1+10")]
        records.append(dict(base_record("server-v2027.01.0+1"), draft=True))
        selected, _ = release.latest_base(records)
        self.assertEqual(selected["tag_name"], "server-v2026.11.1+10")

    def test_incomplete_latest_base_fails_instead_of_using_old_binary(self):
        latest = base_record("server-v2027.01.0+1")
        latest["assets"].pop()
        with self.assertRaisesRegex(ValueError, "checksummed"):
            release.latest_base([base_record(), latest])

    def test_manager_publish_produces_two_distinct_variants(self):
        plan = release.make_plan([base_record()], "manager-v1.0.0", "abc")
        self.assertEqual(plan["manager_package"], "RStudioServerManager-1.0.0-arm64.pkg")
        self.assertEqual(plan["full_package"], "RStudioServer-2026.11.1-204-Manager-1.0.0-arm64.pkg")
        self.assertTrue(plan["make_latest"])

    def test_successful_base_check_without_new_base_does_not_rebuild_manager(self):
        tag = "manager-v1.0.0"
        current = {"tag_name": tag, "body": "<!-- rstudio-manager: 1 -->\n<!-- manager-base-sha256: sha256:" + "1" * 64 + " -->", "assets": [
            {"id": 10 + index, "name": name, "digest": "sha256:" + "1" * 64}
            for index, name in enumerate(release.package_names(tag, "server-v2026.11.1+204"))]}
        current["assets"].append(base_record()["assets"][0])
        self.assertIsNone(release.make_plan([base_record(), current], tag, "abc", refresh=True))
        changed = release.make_plan([base_record("server-v2027.01.0+1"), current], tag, "abc", refresh=True)
        self.assertEqual(changed["manager_tag"], tag)
        self.assertIn("2027.01.0-1", changed["full_package"])
        self.assertTrue(changed["reuse_manager"])
        self.assertEqual(changed["manager_asset"]["name"], current["assets"][0]["name"])
        # An explicit Base replacement must refresh even if its upstream tag is unchanged.
        replaced = base_record()
        replaced["assets"][0]["digest"] = "sha256:" + "2" * 64
        self.assertIsNotNone(release.make_plan([replaced, current], tag, "abc", refresh=True))

    def test_older_manual_manager_release_does_not_take_latest(self):
        newest = {"tag_name": "manager-v2.0.0", "body": "<!-- rstudio-manager: 1 -->"}
        plan = release.make_plan([base_record(), newest], "manager-v1.0.0", "abc")
        self.assertFalse(plan["make_latest"])

    def test_full_installer_orders_base_before_manager_and_targets_system_volume(self):
        xml = ET.fromstring(release.distribution(Path("base.pkg"), "2026.11.1", Path("manager.pkg"), "1.0.0"))
        self.assertEqual([line.get("choice") for line in xml.find("choices-outline")], ["server-base", "manager"])
        self.assertEqual(xml.find("options").get("hostArchitectures"), "arm64")
        self.assertEqual(xml.find("domains").get("enable_currentUserHome"), "false")
        self.assertEqual({node.text for node in xml.findall("pkg-ref")}, {"base.pkg", "manager.pkg"})
        manager_cmake = (ROOT / "manager/CMakeLists.txt").read_text()
        self.assertIn("/Library/Application Support/RStudioServer/Manager", manager_cmake)
        self.assertNotIn("MACOSX_BUNDLE", manager_cmake)

    def test_manager_preinstall_quotes_support_path_with_spaces(self):
        script = (ROOT / "manager/package/scripts/preinstall").read_text()
        self.assertIn('APP="/Library/Application Support/RStudioServer/Manager"', script)
        self.assertIn('LEGACY="/Applications/RStudioServerManager.app"', script)
        self.assertIn('pgrep -f -x "$executable"', script)
        self.assertIn('/bin/kill -TERM $pids', script)
        self.assertIn('/bin/kill -KILL $pids', script)
        self.assertIn('stopManager "$APP/RStudioServerManager"', script)

    def test_conda_environment_is_prechecked_by_manager_not_root_helper(self):
        source = (ROOT / "manager/src/ServerEnvironment.m").read_text()
        helper = (ROOT / "manager/helpers/rstudio-server-conda").read_text()
        self.assertIn("validateCondaR(prefix)", source)
        self.assertIn("candidatePrefixes", source)
        select_body = helper.split("selectEnvironment() {", 1)[1].split("useSystemR() {", 1)[0]
        self.assertNotIn("validateEnvironment", select_body)
        self.assertNotIn("resolveDirectory", select_body)
        self.assertNotIn("prepareLibrary", select_body)


class ArtifactTests(unittest.TestCase):
    def fixture(self, directory):
        plan = release.make_plan([base_record()], "manager-v1.0.0", "abc")
        package = release.base_package(plan["base_tag"])
        (directory / package).write_bytes(b"server component")
        record = {"component": "server-base", "service_api": 1, "architecture": "arm64",
                  "upstream_tag": "v2026.11.1+204", "package_file": package,
                  "package_sha256": release.digest(directory / package)}
        (directory / "PROVENANCE.json").write_text(json.dumps(record))
        (directory / "SHA256SUMS").write_text("".join(release.digest(directory / name) + "  " + name + "\n"
                                                   for name in (package, "PROVENANCE.json")))
        for item in plan["base_assets"]:
            item["digest"] = "sha256:" + release.digest(directory / item["name"])
        return plan

    def test_downloaded_base_matches_provenance_and_all_digests(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            plan = self.fixture(root)
            self.assertEqual(release.verify_base(plan, root)["component"], "server-base")
            (root / release.base_package(plan["base_tag"])).write_bytes(b"different server")
            with self.assertRaisesRegex(ValueError, "digest mismatch"):
                release.verify_base(plan, root)

    def test_valid_digest_does_not_hide_wrong_architecture_or_product(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            plan = self.fixture(root)
            path = root / "PROVENANCE.json"
            record = json.loads(path.read_text())
            record["architecture"] = "x86_64"
            path.write_text(json.dumps(record))
            plan["base_assets"][1]["digest"] = "sha256:" + release.digest(path)
            with self.assertRaisesRegex(ValueError, "provenance"):
                release.verify_base(plan, root)

    def test_checksums_reject_paths_and_duplicate_entries(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "SHA256SUMS"
            for content in ("0" * 64 + "  ../outside\n", ("0" * 64 + "  file\n") * 2):
                path.write_text(content)
                with self.assertRaises(ValueError):
                    release.read_sums(path)

    def test_record_includes_exact_verified_base_and_three_package_checksums(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            base, output = root / "base", root / "output"
            base.mkdir()
            output.mkdir()
            plan = self.fixture(base)
            manager_tag = "manager-v" + (ROOT / "manager/VERSION").read_text().strip()
            manager_commit = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
            plan["manager_tag"] = manager_tag
            plan["manager_version"] = manager_tag.removeprefix("manager-v")
            plan["manager_commit"] = manager_commit
            plan["manager_package"], plan["full_package"] = release.package_names(manager_tag, plan["base_tag"])
            plan_file = root / "plan.json"
            plan_file.write_text(json.dumps(plan))
            for name in (plan["manager_package"], plan["full_package"]):
                (output / name).write_bytes(b"completed installer")
            def archive(command):
                target = next(arg.removeprefix("--output=") for arg in command if arg.startswith("--output="))
                Path(target).write_bytes(b"matching manager source")
            with patch.object(release.subprocess, "check_output", side_effect=[manager_commit + "\n", ""]), \
                 patch.object(release, "run", side_effect=archive):
                release.record_command(SimpleNamespace(plan=plan_file, base=base, output=output,
                                                       repository="example/repo"))
            names = {release.base_package(plan["base_tag"]), plan["manager_package"], plan["full_package"]}
            sums = release.read_sums(output / "SHA256SUMS")
            self.assertEqual({name for name in sums if name.endswith(".pkg")}, names)
            for name in names:
                self.assertEqual(sums[name], release.digest(output / name))
            self.assertEqual((output / release.base_package(plan["base_tag"])).read_bytes(), b"server component")
            notes = (output / "RELEASE-NOTES.md").read_text()
            for name in names:
                self.assertIn(name, notes)

    def publishing_fixture(self, directory):
        plan = release.make_plan([base_record()], "manager-v1.0.0", "abc")
        names = [release.base_package(plan["base_tag"]), plan["manager_package"], plan["full_package"],
                 "RStudioServerManager-1.0.0-source.tar.gz", "RELEASE-NOTES.md"]
        for name in names:
            (directory / name).write_bytes(b"completed artifact")
        (directory / "PROVENANCE.json").write_text(json.dumps({"component": "manager", "manager_tag": plan["manager_tag"],
                  "manager_commit": "abc", "base_tag": plan["base_tag"],
                  "base_provenance": {"package_sha256": release.digest(directory / names[0])}}))
        plan["base_assets"][0]["digest"] = "sha256:" + release.digest(directory / names[0])
        names.append("PROVENANCE.json")
        (directory / "SHA256SUMS").write_text("".join(release.digest(directory / name) + "  " + name + "\n" for name in names))
        plan_file = directory / "plan.json"
        plan_file.write_text(json.dumps(plan))
        uploaded = {"assets": [{"id": index + 1, "name": name, "digest": "sha256:" + release.digest(directory / name)}
                               for index, name in enumerate(names + ["SHA256SUMS"])]}
        uploaded["assets"].append({"id": 99, "name": "RStudioServer-2026.11.0-203-Manager-1.0.0-arm64.pkg"})
        return plan, SimpleNamespace(plan=plan_file, output=directory, repository="example/repo"), uploaded

    def test_publication_verifies_every_asset_before_removing_obsolete_full_variant(self):
        with tempfile.TemporaryDirectory() as temp:
            plan, args, uploaded = self.publishing_fixture(Path(temp))
            with patch.object(release, "run") as run, patch.object(release, "api", side_effect=[{"sha": "abc"}, uploaded]), \
                 patch.object(release, "releases", return_value=[{"id": 5, "tag_name": plan["manager_tag"]}]), \
                 patch.object(release.subprocess, "run", return_value=subprocess.CompletedProcess([], 0)):
                release.publish_command(args)
                calls = [call.args[0] for call in run.call_args_list]
            self.assertEqual(len([call for call in calls if call[:3] == ["gh", "release", "upload"]]), 7)
            self.assertEqual(calls[-2], ["gh", "api", "--method", "DELETE", "repos/example/repo/releases/assets/99"])
            self.assertEqual(calls[-1][:3], ["gh", "release", "edit"])

    def test_remote_digest_mismatch_blocks_release_edit_and_old_asset_removal(self):
        with tempfile.TemporaryDirectory() as temp:
            plan, args, uploaded = self.publishing_fixture(Path(temp))
            uploaded["assets"][0]["digest"] = "sha256:" + "0" * 64
            with patch.object(release, "run") as run, patch.object(release, "api", side_effect=[{"sha": "abc"}, uploaded]), \
                 patch.object(release, "releases", return_value=[{"id": 5, "tag_name": plan["manager_tag"]}]), \
                 patch.object(release.subprocess, "run", return_value=subprocess.CompletedProcess([], 0)), \
                 self.assertRaisesRegex(ValueError, "digest mismatch"):
                release.publish_command(args)
            self.assertEqual(len(run.call_args_list), 7)

    def test_standalone_base_must_match_verified_composition_input(self):
        with tempfile.TemporaryDirectory() as temp:
            plan, args, _ = self.publishing_fixture(Path(temp))
            plan["base_assets"][0]["digest"] = "sha256:" + "0" * 64
            args.plan.write_text(json.dumps(plan))
            with patch.object(release, "run") as run, self.assertRaisesRegex(ValueError, "Standalone Base"):
                release.publish_command(args)
            run.assert_not_called()

    def test_refresh_adds_base_if_existing_release_only_has_manager_variants(self):
        tag = "manager-v1.0.0"
        current = {"tag_name": tag, "body": "<!-- rstudio-manager: 1 -->\n<!-- manager-base-sha256: sha256:" + "1" * 64 + " -->",
                   "assets": [{"id": 20 + i, "name": name, "digest": "sha256:" + "1" * 64}
                              for i, name in enumerate(release.package_names(tag, "server-v2026.11.1+204"))]}
        self.assertIsNotNone(release.make_plan([base_record(), current], tag, "abc", refresh=True))

    def test_existing_manager_source_tag_is_never_rewritten(self):
        with tempfile.TemporaryDirectory() as temp:
            _, args, _ = self.publishing_fixture(Path(temp))
            with patch.object(release, "run") as run, patch.object(release, "api", return_value={"sha": "different"}), \
                 patch.object(release.subprocess, "run", return_value=subprocess.CompletedProcess([], 0)), \
                 self.assertRaisesRegex(ValueError, "different source"):
                release.publish_command(args)
            run.assert_not_called()


if __name__ == "__main__":
    unittest.main()
