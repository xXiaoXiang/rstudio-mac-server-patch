#!/usr/bin/env python3
"""Shared Conda regressions using temporary files; no service or account changes."""
from pathlib import Path
import os
import shlex
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
ADMIN = ROOT / "manager/helpers"
HELPER = ADMIN / "rstudio-server-conda"


class CondaTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="rstudio-conda-")
        self.addCleanup(self.temp.cleanup)
        self.directory = Path(self.temp.name)
        self.config = self.directory / "config"
        self.config.mkdir()
        self.prefix = self.directory / "shared"
        self.prefix.mkdir()

    def shell(self, body):
        return subprocess.run(["/bin/bash"], input="source " + shlex.quote(str(HELPER)) + "\n" + body,
                              capture_output=True, text=True)

    def test_arguments_cannot_become_options_or_shell_code(self):
        for function, values in (
            ("validName", ("../base", "-n", "a/b", "a\nb", "")),
            ("validPath", ("relative", "/a/../b", "/a b", "/a;touch", "/a\nb", "/a/.", "/a%U")),
            ("validSpec", ("--prefix", "-y", "x;touch", "https://example", "a b", "$(id)")),
        ):
            for value in values:
                with self.subTest(function=function, value=value):
                    self.assertNotEqual(self.shell(function + " " + shlex.quote(value)).returncode, 0)
        for value in ("r-base=4.6", "python>=3.14", "r-essentials", "numpy=2.*"):
            self.assertEqual(self.shell("validSpec " + shlex.quote(value)).returncode, 0)

    def test_switch_and_restore_preserve_other_settings(self):
        config = self.config / "rserver.conf"
        original = "# R selection\nauth-none=0\nwww-port=8787\nrsession-which-r=/original/bin/R\n"
        config.write_text(original)
        body = f'''
CONFIG_DIR={shlex.quote(str(self.config))}
SELECTION="$CONFIG_DIR/shared-conda-prefix"
SNAPSHOT="$CONFIG_DIR/.shared-conda-original"
SCRIPT_DIR={shlex.quote(str(self.directory))}
PREFIX={shlex.quote(str(self.prefix))}
checkStopped() {{ :; }}
secureFile() {{ :; }}
secureDir() {{ :; }}
validateEnvironment() {{ PREFIX="$1"; }}
prepareLibrary() {{ :; }}
touch "$SCRIPT_DIR/rsession-conda"
chmod +x "$SCRIPT_DIR/rsession-conda"
selectEnvironment "$PREFIX"
'''
        result = self.shell(body)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("rsession-which-r=" + str(self.prefix) + "/bin/R", config.read_text())
        self.assertEqual((self.config / ".shared-conda-original/rserver.conf").read_text(), original)
        config.write_text(config.read_text().replace("www-port=8787", "www-port=9999"))
        # Selecting a second environment must preserve the first original snapshot.
        result = self.shell(body + '\nuseSystemR\n')
        self.assertEqual(result.returncode, 0, result.stderr)
        restored = config.read_text()
        self.assertIn("rsession-which-r=/original/bin/R", restored)
        self.assertIn("www-port=9999", restored)
        self.assertIn("auth-none=0", restored)
        self.assertNotIn("rsession-path=", restored)
        self.assertFalse((self.config / "shared-conda-prefix").exists())

    def test_active_environment_cannot_be_modified(self):
        selected = self.config / "shared-conda-prefix"
        selected.write_text(str(self.prefix) + "\n")
        result = self.shell("SELECTION=" + shlex.quote(str(selected)) + "\nPREFIX=" +
                            shlex.quote(str(self.prefix)) + "\ncheckNotSelected\n")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("different environment", result.stderr)

    def test_directory_resolution_handles_symlinks_and_missing_volumes(self):
        alias = self.directory / "linked"
        alias.symlink_to(self.prefix, target_is_directory=True)
        result = self.shell("resolveDirectory " + shlex.quote(str(alias)))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), str(self.prefix.resolve()))
        missing = self.directory / "unmounted"
        result = self.shell("resolveDirectory " + shlex.quote(str(missing)))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(str(missing), result.stderr)
        self.assertIn("volume is mounted", result.stderr)
        self.assertNotIn("Directory access denied:", result.stderr)

    def test_denied_directory_guides_access_without_changing_selection(self):
        # Simulate macOS denying getcwd on an external volume. Only replace
        # pwd in the copied fixture; do not change real privacy permissions.
        helper = self.directory / "rstudio-server-conda"
        pwd = self.directory / "pwd-denied"
        pwd.write_text("#!/bin/bash\necho 'pwd: .: Operation not permitted' >&2\nexit 1\n")
        pwd.chmod(0o755)
        source = HELPER.read_text()
        start = source.index("resolveDirectory()")
        helper.write_text(source[:start] + source[start:].replace("/bin/pwd -P", shlex.quote(str(pwd))))
        config = self.config / "rserver.conf"
        config.write_text("www-port=8787\n")
        selection = self.config / "shared-conda-prefix"
        selection.write_text("/previous/environment\n")
        result = subprocess.run(["/bin/bash"], text=True, capture_output=True, input=
            "source " + shlex.quote(str(helper)) + "\nCONFIG_DIR=" + shlex.quote(str(self.config)) +
            '\ncheckStopped() { :; }\nselectEnvironment ' + shlex.quote(str(self.prefix)))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Directory access denied: " + str(self.prefix), result.stderr)
        self.assertIn("Disk Access Help", result.stderr)
        self.assertNotIn("pwd: .:", result.stderr)
        self.assertEqual(config.read_text(), "www-port=8787\n")
        self.assertEqual(selection.read_text(), "/previous/environment\n")
        self.assertFalse((self.config / ".shared-conda-original").exists())

    def test_parent_envs_folder_is_rejected_with_specific_guidance(self):
        result = self.shell("validateEnvironment " + shlex.quote(str(self.directory)))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("not the parent envs folder", result.stderr)

    def test_user_owned_r_cannot_be_selected_for_privileged_discovery(self):
        result = self.shell("secureDir " + shlex.quote(str(self.prefix)))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("root-owned", result.stderr)

    def admin_fixture(self, member=True):
        # Stub only Directory Service membership, leaving file ownership and
        # mode checks real. No system accounts or permissions are changed.
        membership = self.directory / "admin-membership"
        membership.write_text('#!/bin/bash\n[ "$1" = -o ] && [ "$2" = checkmember ] && '
                              '[ "$3" = -m ] && [ "$5" = admin ] || exit 2\nexit ' +
                              ('0' if member else '1') + '\n')
        membership.chmod(0o755)
        helper = self.directory / "admin-helper"
        helper.write_text(HELPER.read_text().replace('/usr/sbin/dseditgroup', shlex.quote(str(membership))))
        return helper

    def admin_shell(self, body, member=True):
        helper = self.admin_fixture(member)
        return subprocess.run(['/bin/bash'], text=True, capture_output=True,
                              input='source ' + shlex.quote(str(helper)) + '\n' + body)

    def test_admin_owned_conda_paths_are_accepted(self):
        code = self.prefix / "R"
        code.write_text("fixture")
        self.prefix.chmod(0o755)
        code.chmod(0o755)
        result = self.admin_shell('adminControlledPath ' + shlex.quote(str(self.prefix)) +
                                 ' directory\nadminControlledPath ' + shlex.quote(str(code)) + ' file')
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_non_admin_owned_code_is_rejected(self):
        result = self.admin_shell('adminControlledPath ' + shlex.quote(str(self.prefix)) + ' directory',
                                  member=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("macOS administrator", result.stderr)

    def test_admin_ownership_does_not_allow_other_users_to_write(self):
        for mode in (0o775, 0o757):
            with self.subTest(mode=oct(mode)):
                self.prefix.chmod(mode)
                result = self.admin_shell('adminControlledPath ' + shlex.quote(str(self.prefix)) + ' directory')
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("group/world-writable", result.stderr)
                self.assertIn(str(self.prefix), result.stderr)
        self.prefix.chmod(0o755)

    def test_admin_paths_still_check_writable_parent_and_symlinks(self):
        parent = self.directory / "unsafe-parent"
        child = parent / "env"
        child.mkdir(parents=True)
        child.chmod(0o755)
        parent.chmod(0o775)
        result = self.admin_shell('secureAncestry ' + shlex.quote(str(child)))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(str(parent), result.stderr)
        alias = self.directory / "alias"
        alias.symlink_to(child)
        result = self.admin_shell('adminControlledPath ' + shlex.quote(str(alias)) + ' directory')
        self.assertNotEqual(result.returncode, 0)

    def test_root_owned_code_does_not_require_admin_group_lookup(self):
        helper = self.admin_fixture(member=False)
        stat = self.directory / "root-owner"
        stat.write_text('#!/bin/bash\necho 0\n')
        stat.chmod(0o755)
        helper.write_text(helper.read_text().replace("/usr/bin/stat -f '%u'", shlex.quote(str(stat))))
        result = subprocess.run(['/bin/bash'], text=True, capture_output=True,
                                input='source ' + shlex.quote(str(helper)) +
                                '\nadministratorOwnsPath ' + shlex.quote(str(self.prefix)))
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_remove_preserves_packages_outside_deleted_prefix(self):
        managed = self.directory / "managed"
        prefix = managed / "shared-r"
        library = prefix / "lib/R/rstudio-library"
        library.mkdir(parents=True)
        (library / "user-package").write_text("keep installed R package")
        config = self.config / "shared-conda-prefix"
        result = self.shell("MANAGED_ROOT=" + shlex.quote(str(managed)) + "\n" +
            "SELECTION=" + shlex.quote(str(config)) + "\n" + '''
lockSettings() { :; }
condaTool() { :; }
managedPrefix() { PREFIX="$MANAGED_ROOT/$1"; }
checkStopped() { :; }
runConda() { /bin/rm -rf "$PREFIX"; }
main remove /opt/conda/bin/conda shared-r --confirm-delete
''')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(prefix.exists())
        archives = list(managed.glob("shared-r-retained-library.*/rstudio-library/user-package"))
        self.assertEqual(len(archives), 1)
        self.assertEqual(archives[0].read_text(), "keep installed R package")

    def test_wrapper_passes_shared_defaults_and_preserves_arguments(self):
        prefix = self.prefix
        for name in ("bin", "conda-meta", "lib/R/rstudio-library", "lib/R/lib"):
            (prefix / name).mkdir(parents=True, exist_ok=True)
        (prefix / "conda-meta/history").touch()
        if sys.platform == "darwin":
            # A non-platform shell can honor DYLD_INSERT_LIBRARIES, unlike a
            # SIP-protected shell. Supply a real, harmless dylib in the fixture
            # so both interpreter configurations exercise the same wrapper.
            subprocess.run(["/usr/bin/clang", "-dynamiclib", "-x", "c", "-",
                            "-o", str(prefix / "lib/R/lib/libR.dylib")],
                           input="int rstudio_conda_fixture(void) { return 0; }\n",
                           text=True, capture_output=True, check=True)
        for name in ("R", "python"):
            path = prefix / "bin" / name
            path.write_text("#!/bin/sh\nexit 0\n")
            path.chmod(0o755)
        selection = self.config / "shared-conda-prefix"
        selection.write_text(str(prefix) + "\n")
        wrapper = self.directory / "rsession-conda"
        membership = self.directory / "dseditgroup"
        membership.write_text("#!/bin/sh\nexit 0\n")
        membership.chmod(0o755)
        wrapper.write_text((ADMIN / "rsession-conda").read_text().replace(
            "PREFIX_FILE=/etc/rstudio/shared-conda-prefix", "PREFIX_FILE=" + shlex.quote(str(selection)))
            .replace("/usr/sbin/dseditgroup", shlex.quote(str(membership)))
            .replace("SERVER_BIN=/Applications/RStudioServer.app/Contents/Resources/app/bin", "SERVER_BIN=" + shlex.quote(str(self.directory))))
        real = self.directory / "rsession"
        real.write_text('''#!/bin/bash
printf '%s\n' "$CONDA_PREFIX" "$R_LIBS_USER" "$R_LIBS" "$RETICULATE_PYTHON" "$PATH"
printf 'ARG:%s\n' "$@"
''')
        real.chmod(0o755)
        result = subprocess.run(["/bin/bash", str(wrapper), "--user-identity", "test user", "--project=has space"],
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = result.stdout.splitlines()
        self.assertEqual(lines[:4], [str(prefix), str(prefix / "lib/R/rstudio-library"),
                         str(prefix / "lib/R/rstudio-library"), str(prefix / "bin/python")])
        self.assertTrue(lines[4].startswith(str(prefix / "bin") + ":"))
        self.assertIn("ARG:test user", lines)
        self.assertIn("ARG:--project=has space", lines)
        self.assertIn("ARG:--r-libs-user=" + str(prefix / "lib/R/rstudio-library"), lines)
        # Membership alone must not redirect installs into a read-only library.
        library = prefix / "lib/R/rstudio-library"
        library.chmod(0o555)
        readonly_env = dict(os.environ, R_LIBS_USER="/personal/library", R_LIBS="/personal/extra")
        result = subprocess.run(["/bin/bash", str(wrapper)], text=True, capture_output=True,
                                env=readonly_env)
        library.chmod(0o755)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines()[1:3], ["/personal/library", "/personal/extra"])
        self.assertNotIn("ARG:--r-libs-user=", result.stdout)
        # Nonmembers keep their own library and receive no shared override.
        membership.write_text("#!/bin/sh\nexit 1\n")
        env = dict(os.environ, R_LIBS_USER="/personal/library", R_LIBS="/personal/extra")
        result = subprocess.run(["/bin/bash", str(wrapper), "--user-identity", "test user"],
                                text=True, capture_output=True, env=env)
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = result.stdout.splitlines()
        self.assertEqual(lines[1:3], ["/personal/library", "/personal/extra"])
        self.assertFalse(any(line.startswith("ARG:--r-libs-user=") for line in lines))
        selection.unlink()
        result = subprocess.run(["/bin/bash", str(wrapper)], capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("selection is missing", result.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)
