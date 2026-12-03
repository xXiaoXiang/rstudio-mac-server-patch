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
            ("validPath", ("relative", "/a/../b", "/a;touch", "/a\nb", "/a/.", "/a%U")),
            ("validSpec", ("--prefix", "-y", "x;touch", "https://example", "a b", "$(id)")),
        ):
            for value in values:
                with self.subTest(function=function, value=value):
                    self.assertNotEqual(self.shell(function + " " + shlex.quote(value)).returncode, 0)
        for value in ("r-base=4.6", "python>=3.14", "r-essentials", "numpy=2.*"):
            self.assertEqual(self.shell("validSpec " + shlex.quote(value)).returncode, 0)
        self.assertEqual(self.shell("validPath '/Volumes/My Disk/R Env'").returncode, 0)

    def test_switch_and_restore_preserve_other_settings(self):
        config = self.config / "rserver.conf"
        original = "# R selection\nauth-none=0\nwww-port=8787\nrsession-which-r=/original/bin/R\n"
        config.write_text(original)
        body = f'''
CONFIG_DIR={shlex.quote(str(self.config))}
SERVER_CONTROL={shlex.quote(str(self.directory / 'rstudio-server'))}
SELECTION="$CONFIG_DIR/shared-conda-prefix"
SNAPSHOT="$CONFIG_DIR/.shared-conda-original"
SCRIPT_DIR={shlex.quote(str(self.directory))}
PREFIX={shlex.quote(str(self.prefix))}
SERVER_CONTROL={shlex.quote(str(self.directory / "rstudio-server"))}
SERVER_WAS_RUNNING=0
checkStopped() {{ :; }}
prepareServerForRChange() {{ SERVER_WAS_RUNNING=0; }}
secureFile() {{ :; }}
secureDir() {{ :; }}
validateEnvironment() {{ PREFIX="$1"; }}
touch "$SCRIPT_DIR/rsession-conda"
chmod +x "$SCRIPT_DIR/rsession-conda"
selectEnvironment "$PREFIX"
'''
        server = self.directory / "rstudio-server"
        server.write_text("#!/bin/sh\nexit 0\n")
        server.chmod(0o755)
        (self.directory / "rsession-conda").touch()
        (self.directory / "rsession-conda").chmod(0o755)
        helper = self.directory / "test-helper"
        helper.write_text(HELPER.read_text().replace("/usr/bin/pgrep", "/bin/false"))
        body = body.replace("source " + shlex.quote(str(HELPER)), "source " + shlex.quote(str(helper)))
        body = body.replace("SERVER_CONTROL=" + shlex.quote(str(self.directory / "rstudio-server")),
                            "SERVER_CONTROL=" + shlex.quote(str(server)))
        body = body.replace("SERVER_WAS_RUNNING=0\n", "")
        result = self.shell("requireRoot() { :; }\n/usr/sbin/chown() { :; }\n/bin/launchctl() { return 1; }\n" + body.replace('selectEnvironment "$PREFIX"', 'selectEnvironment "$PREFIX" --confirmed-restart'))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("rsession-which-r=" + str(self.prefix) + "/bin/R", config.read_text())
        self.assertEqual((self.config / ".shared-conda-original/rserver.conf").read_text(), original)
        config.write_text(config.read_text().replace("www-port=8787", "www-port=9999"))
        # Selecting a second environment must preserve the first original snapshot.
        result = self.shell("requireRoot() { :; }\n/usr/sbin/chown() { :; }\n/bin/launchctl() { return 1; }\n" + body.replace('selectEnvironment "$PREFIX"', 'selectEnvironment "$PREFIX" --confirmed-restart') + '\nuseSystemR --confirmed-restart\n')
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

    def test_select_requires_manager_confirmation_token(self):
        result = self.shell('CONFIG_DIR=' + shlex.quote(str(self.config)) + '\n' + '''
main select /tmp/other-environment
''')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Confirmation required", result.stderr)

    def test_stop_failure_keeps_existing_configuration_and_selection(self):
        config = self.config / "rserver.conf"
        original = "www-port=8787\nrsession-which-r=/old/bin/R\n"
        config.write_text(original)
        selected = self.config / "shared-conda-prefix"
        selected.write_text("/old/environment\n")
        result = self.shell("CONFIG_DIR=" + shlex.quote(str(self.config)) + '''
SELECTION="$CONFIG_DIR/shared-conda-prefix"
SNAPSHOT="$CONFIG_DIR/.shared-conda-original"
PREFIX=/new/environment
validateEnvironment() { :; }
secureFile() { :; }
prepareServerForRChange() { echo STOP_FAILED >&2; return 1; }
selectEnvironment "$PREFIX"
''')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(config.read_text(), original)
        self.assertEqual(selected.read_text(), "/old/environment\n")
        self.assertFalse((self.config / ".shared-conda-original").exists())

    def test_restart_polls_and_forcibly_ends_remaining_sessions(self):
        helper = self.shell_source()
        counter = self.directory / "pgrep-count"
        pgrep = self.directory / "pgrep-mock"
        pgrep.write_text('#!/bin/bash\nCOUNT=$(cat ' + shlex.quote(str(counter)) + ' 2>/dev/null || echo 0)\n'
                         'COUNT=$((COUNT + 1)); echo "$COUNT" > ' + shlex.quote(str(counter)) + '\n'
                         'if [ "$COUNT" -lt 3 ]; then echo 4242; exit 0; fi\nexit 1\n')
        pgrep.chmod(0o755)
        # prepareServerForRChange uses absolute system paths; use a temporary
        # source copy with only those OS commands redirected to deterministic mocks.
        launchctl = self.directory / 'launchctl'
        launch_count = self.directory / 'launch-count'
        launchctl.write_text('#!/bin/bash\nCOUNT=$(cat ' + shlex.quote(str(launch_count)) + ' 2>/dev/null || echo 0)\nCOUNT=$((COUNT + 1)); echo $COUNT > ' + shlex.quote(str(launch_count)) + '\n[ $COUNT -eq 1 ]\n')
        launchctl.chmod(0o755)
        helper.write_text(HELPER.read_text().replace('/usr/bin/pgrep', shlex.quote(str(pgrep)))
                          .replace('/bin/launchctl', shlex.quote(str(launchctl)))
                          .replace('/bin/kill', '/bin/echo').replace('/bin/sleep', '/usr/bin/true'))
        result = subprocess.run(['/bin/bash'], text=True, capture_output=True,
            input='source ' + shlex.quote(str(helper)) + '\nSERVICE=system/test\n'
                  'SERVER_CONTROL=/bin/echo\nRSESSION_BIN=/mock/rsession\n'
                  'SERVER_WAS_RUNNING=0\nrequireRoot() { :; }\n'
                  'prepareServerForRChange\n')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('-TERM 4242', result.stdout)

    def shell_source(self):
        # A private copy allows tests to neutralize only host-specific paths.
        helper = self.directory / 'rstudio-server-conda'
        helper.write_text(HELPER.read_text())
        return helper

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

    def test_selection_does_not_probe_conda_path_from_admin_helper(self):
        helper = self.shell_source()
        source = HELPER.read_text()
        selection_start = source.index("selectEnvironment() {")
        selection_end = source.index("useSystemR() {", selection_start)
        body = source[selection_start:selection_end]
        self.assertIn("validPath \"$1\"", body)
        self.assertNotIn("validateEnvironment", body)
        self.assertNotIn("resolveDirectory", body)

    def test_parent_envs_folder_is_rejected_with_specific_guidance(self):
        result = self.shell("validateEnvironment " + shlex.quote(str(self.directory)))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("not the parent envs folder", result.stderr)

    def test_external_selection_reports_configuration_without_claiming_server_access(self):
        (self.config / "rserver.conf").write_text("www-port=8787\n")
        launcher = self.directory / "rsession-conda"
        launcher.touch()
        launcher.chmod(0o755)
        result = self.shell('CONFIG_DIR=' + shlex.quote(str(self.config)) +
                            '\nSERVER_CONTROL=/bin/true\nSERVER_WAS_RUNNING=0\nSCRIPT_DIR=' + shlex.quote(str(self.directory)) + '''
/usr/sbin/chown() { :; }
SELECTION="$CONFIG_DIR/shared-conda-prefix"
SNAPSHOT="$CONFIG_DIR/.shared-conda-original"
/usr/sbin/chown() { :; }
checkStopped() { :; }
validateEnvironment() { PREFIX="$1"; }
secureFile() { :; }
prepareServerForRChange() { SERVER_WAS_RUNNING=0; }
selectEnvironment /Volumes/External/conda/envs/shared-r
''')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.config / "shared-conda-prefix").read_text(),
                         "/Volumes/External/conda/envs/shared-r\n")

    @unittest.skipUnless(sys.platform == "darwin", "requires macOS arm64 R library validation")
    def test_select_accepts_user_owned_environment_under_writable_parent(self):
        prefix = self.prefix.resolve()
        for name in ("bin", "conda-meta", "lib/R/lib", "lib/R/library"):
            (prefix / name).mkdir(parents=True, exist_ok=True)
        (prefix / "conda-meta/history").touch()
        r = prefix / "bin/R"
        r.write_text('#!/bin/bash\nprintf "%s\\n" ' + shlex.quote(str(prefix / "lib/R")) + '\n')
        r.chmod(0o775)
        subprocess.run(["/usr/bin/clang", "-dynamiclib", "-x", "c", "-", "-o",
                        str(prefix / "lib/R/lib/libR.dylib")],
                       input="int rstudio_conda_fixture(void) { return 0; }\n",
                       text=True, capture_output=True, check=True)
        self.directory.chmod(0o777)
        prefix.chmod(0o775)
        (prefix / "lib/R/library").chmod(0o775)
        config = self.config / "rserver.conf"
        config.write_text("www-port=8787\n")
        helper = self.directory / "rstudio-server-conda"
        helper.write_text(HELPER.read_text())
        launcher = self.directory / "rsession-conda"
        launcher.touch()
        launcher.chmod(0o755)
        result = subprocess.run(["/bin/bash"], text=True, capture_output=True, input=
            "source " + shlex.quote(str(helper)) + '\nCONFIG_DIR=' + shlex.quote(str(self.config)) + '''
SELECTION="$CONFIG_DIR/shared-conda-prefix"
SNAPSHOT="$CONFIG_DIR/.shared-conda-original"
/usr/sbin/chown() { :; }
checkStopped() { :; }
# Only system configuration checks are substituted; environment validation,
# RHOME discovery and existing shared-library preparation run unchanged.
secureFile() { [[ "$1" = "$CONFIG_DIR/"* ]]; }
secureDir() { [[ "$1" = "$CONFIG_DIR/"* ]]; }
prepareServerForRChange() { SERVER_WAS_RUNNING=0; }
selectEnvironment ''' + shlex.quote(str(prefix)))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.config / "shared-conda-prefix").read_text(), str(prefix) + "\n")
        self.assertIn("rsession-which-r=" + str(r), config.read_text())
        self.assertEqual(prefix.stat().st_mode & 0o777, 0o775)
        self.assertEqual(self.directory.stat().st_mode & 0o777, 0o777)

    def test_remove_deletes_managed_conda_environment(self):
        managed = self.directory / "managed"
        prefix = managed / "shared-r"
        library = prefix / "lib/R/library"
        library.mkdir(parents=True)
        (library / "user-package").write_text("environment package")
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

    def test_wrapper_passes_shared_defaults_and_preserves_arguments(self):
        prefix = self.prefix
        for name in ("bin", "conda-meta", "lib/R/library", "lib/R/lib"):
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
        self.assertEqual(lines[:4], [str(prefix), "", "", str(prefix / "bin/python")])
        self.assertTrue(lines[4].startswith(str(prefix / "bin") + ":"))
        self.assertIn("ARG:test user", lines)
        self.assertIn("ARG:--project=has space", lines)
        self.assertFalse(any(line.startswith("ARG:--r-libs-user=") for line in lines))
        # Existing library settings are preserved; no RStudio library argument
        # is injected by the Conda launcher.
        library = prefix / "lib/R/library"
        library.chmod(0o555)
        readonly_env = dict(os.environ, R_LIBS_USER="/personal/library", R_LIBS="/personal/extra")
        result = subprocess.run(["/bin/bash", str(wrapper), "--user-identity", "test user", "--project=has space"], text=True, capture_output=True,
                                env=readonly_env)
        library.chmod(0o755)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines()[1:3], ["/personal/library", "/personal/extra"])
        self.assertIn("ARG:--project=has space", result.stdout)
        # Group membership is irrelevant; existing library settings pass through.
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
