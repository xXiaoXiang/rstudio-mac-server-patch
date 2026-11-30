#!/usr/bin/env python3
"""Optional native help-command checks; never execute privileged commands."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
CONTROL = Path(os.environ.get("RSTUDIO_SERVER_CONTROL", str(
    ROOT / ".cache/manager-build/RStudioServerManager.app/Contents/MacOS/RStudioServerManager")))


@unittest.skipUnless(CONTROL.exists(), "build the standalone control app first")
class SharedLibraryCommandsTests(unittest.TestCase):
    def commands(self, source, operation, user="r_user1", value="4.6"):
        return subprocess.run([str(CONTROL), "--shared-library-help", source, operation, user, value],
                              text=True, capture_output=True)

    def test_shell_operations_parse_for_both_library_sources(self):
        for source, value in (("homebrew", "4.6"), ("conda", "/Library/RStudioServer/conda-envs/shared-r")):
            for operation in ("create-group", "add-user", "remove-user", "grant", "revoke"):
                with self.subTest(source=source, operation=operation):
                    result = self.commands(source, operation, value=value)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    parsed = subprocess.run(["/bin/bash", "-n"], input=result.stdout,
                                            capture_output=True, text=True)
                    self.assertEqual(parsed.returncode, 0, parsed.stderr)

    def test_only_addon_libraries_receive_acl_commands(self):
        result = self.commands("homebrew", "grant")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("/opt/homebrew/lib/R/4.6/site-library", result.stdout)
        self.assertNotIn("/Cellar/", result.stdout)
        self.assertNotIn("group:everyone", result.stdout)
        self.assertNotIn("chown", result.stdout)
        self.assertIn("group:rstudio allow", result.stdout)
        self.assertIn("find -P", result.stdout)
        conda = self.commands("conda", "grant", value="/Library/Conda R/shared-r")
        self.assertIn("/Library/Conda R/shared-r/lib/R/rstudio-library", conda.stdout)
        self.assertNotIn("/shared-r/lib/R/library", conda.stdout)

    def test_group_membership_does_not_change_account_identity_or_visibility(self):
        add = self.commands("homebrew", "add-user")
        remove = self.commands("homebrew", "remove-user")
        self.assertEqual(add.returncode, 0)
        self.assertEqual(remove.returncode, 0)
        self.assertIn("-a 'r_user1' -t user rstudio", add.stdout)
        self.assertIn("-d 'r_user1' -t user rstudio", remove.stdout)
        for command in (add.stdout, remove.stdout):
            self.assertNotIn("PrimaryGroupID", command)
            self.assertNotIn("IsHidden", command)
            self.assertNotIn("chmod", command)
        # Group operations do not depend on the disabled library-path field.
        self.assertEqual(self.commands("homebrew", "add-user", value="").returncode, 0)

    def test_path_cannot_execute_shell_substitution(self):
        with tempfile.TemporaryDirectory() as temp:
            sentinel = Path(temp) / "injected"
            prefix = str(Path(temp) / ("env's $(touch " + str(sentinel) + ")"))
            result = self.commands("conda", "grant", value=prefix)
            self.assertEqual(result.returncode, 0, result.stderr)
            assignment = next(line for line in result.stdout.splitlines() if line.startswith("LIB="))
            evaluated = subprocess.run(["/bin/bash"], text=True, capture_output=True,
                                       input=assignment + '\nprintf "%s" "$LIB"\n')
            self.assertEqual(evaluated.returncode, 0, evaluated.stderr)
            self.assertEqual(evaluated.stdout, prefix + "/lib/R/rstudio-library")
            self.assertFalse(sentinel.exists())

    def test_invalid_user_version_path_and_operation_are_rejected(self):
        cases = [("homebrew", "add-user", user, "4.6")
                 for user in ("-root", "../root", "a\n", "AUser", "")]
        cases += [("homebrew", "grant", "r_user1", version)
                  for version in ("4.6\n", "4/6", "../4.6", "4.6;id", "")]
        cases += [("conda", "grant", "r_user1", path)
                  for path in ("/", "relative/env", "/env/../root", "/env\nroot")]
        cases += [("unknown", "grant", "r_user1", "4.6"), ("homebrew", "unknown", "r_user1", "4.6")]
        for source, operation, user, value in cases:
            with self.subTest(source=source, operation=operation, user=user, value=value):
                result = self.commands(source, operation, user, value)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, "")

    def test_revoke_preserves_ownership_and_other_acls(self):
        result = self.commands("homebrew", "revoke")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("/bin/chmod -a ", result.stdout)
        self.assertNotIn("chmod -N", result.stdout)
        self.assertNotIn("chown", result.stdout)
        self.assertIn("Package owners may still", result.stdout)

    @unittest.skipUnless(shutil.which("R"), "R is needed to parse the generated R example")
    def test_generated_r_examples_parse_with_quoted_paths(self):
        with tempfile.TemporaryDirectory() as temp:
            for source, value in (("homebrew", "4.6"), ("conda", '/Library/Conda R/env"s\\r')):
                result = self.commands(source, "r-example", value=value)
                self.assertEqual(result.returncode, 0, result.stderr)
                file = Path(temp) / "example.R"
                file.write_text(result.stdout)
                parsed = subprocess.run(["R", "--vanilla", "--slave", "-e",
                                         "invisible(parse(file=commandArgs(TRUE)[1]))", "--args", str(file)],
                                        capture_output=True, text=True)
                self.assertEqual(parsed.returncode, 0, parsed.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)
