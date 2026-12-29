#!/usr/bin/env python3
"""Unit tests for scripts/mac/mozc_install.py."""

from __future__ import annotations

from contextlib import redirect_stderr
import io
from pathlib import Path
import shlex
import ssl
import tempfile
import unittest

import mozc_install as mi


def make_runtime(
    tmp_dir: Path,
    *,
    platform_system: str = "Darwin",
    mac_ver: str = "15.2",
    machine: str = "arm64",
    uid: int = 501,
    python_version: tuple[int, int, int] = (3, 14, 0),
    environ: dict[str, str] | None = None,
    which_map: dict[str, str | None] | None = None,
    run_cmd=None,
    confirm=None,
) -> tuple[mi.Runtime, io.StringIO, io.StringIO]:
    out = io.StringIO()
    err = io.StringIO()
    repo_root = tmp_dir / "repo"
    (repo_root / "src").mkdir(parents=True, exist_ok=True)
    home_dir = tmp_dir / "home"
    home_dir.mkdir(parents=True, exist_ok=True)

    which_lookup = which_map if which_map is not None else {}

    def _which(name: str) -> str | None:
        return which_lookup.get(name, f"/usr/local/bin/{name}")

    def _default_cmd(cmd, *, cwd=None, capture=False, env=None):
        if list(cmd[:3]) == ["git", "rev-parse", "--abbrev-ref"]:
            return mi.CommandResult(returncode=0, stdout="feat/test\n")
        return mi.CommandResult(returncode=0)

    rt = mi.Runtime(
        repo_root=repo_root,
        home_dir=home_dir,
        environ={} if environ is None else environ,
        platform_system=lambda: platform_system,
        mac_ver=lambda: mac_ver,
        machine=lambda: machine,
        geteuid=lambda: uid,
        python_version=python_version,
        python_executable="/usr/local/bin/python3",
        which=_which,
        run_cmd=run_cmd or _default_cmd,
        kill_pid=lambda pid, sig: None,
        sleep=lambda sec: None,
        monotonic=lambda: 0.0,
        confirm=confirm or (lambda prompt: True),
        out=out,
        err=err,
    )
    return rt, out, err


class ArgParseTests(unittest.TestCase):
    def test_install_defaults_to_local_build(self) -> None:
        args = mi.parse_and_validate_args(["install"])
        self.assertEqual(args.subcommand, "install")
        self.assertFalse(args.from_ci)
        self.assertIsNone(args.pkg)
        self.assertIsNone(args.arch)
        self.assertFalse(args.rebuild_qt)
        self.assertFalse(args.clean)
        self.assertFalse(args.dry_run)

    def test_mutually_exclusive_sources(self) -> None:
        with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            mi.parse_and_validate_args(["install", "--from-ci", "--pkg", "Mozc.pkg"])

    def test_local_build_options_rejected_with_from_ci(self) -> None:
        with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            mi.parse_and_validate_args(["install", "--from-ci", "--arch", "arm64"])
        with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            mi.parse_and_validate_args(["install", "--from-ci", "--rebuild-qt"])

    def test_local_build_options_rejected_with_pkg(self) -> None:
        with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            mi.parse_and_validate_args(["install", "--pkg", "Mozc.pkg", "--arch", "x86_64"])
        with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            mi.parse_and_validate_args(["install", "--pkg", "Mozc.pkg", "--rebuild-qt"])

    def test_ci_options_rejected_without_from_ci(self) -> None:
        for flag in (["--branch", "master"], ["--run-id", "123"], ["--artifact", "Mozc_arm64.pkg"]):
            with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                mi.parse_and_validate_args(["install", *flag])

    def test_branch_and_run_id_rejected_together(self) -> None:
        with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            mi.parse_and_validate_args(
                ["install", "--from-ci", "--branch", "master", "--run-id", "12345"]
            )

    def test_non_numeric_run_id_rejected(self) -> None:
        with redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
            mi.parse_and_validate_args(["install", "--from-ci", "--run-id", "abc"])


class ArchResolutionTests(unittest.TestCase):
    def test_host_resolution(self) -> None:
        self.assertEqual(mi.resolve_arch("host", "arm64"), ("arm64", ("arm64",)))
        self.assertEqual(mi.resolve_arch("host", "x86_64"), ("x86_64", ("x86_64",)))

    def test_explicit_archs(self) -> None:
        self.assertEqual(mi.resolve_arch("arm64", "arm64"), ("arm64", ("arm64",)))
        self.assertEqual(mi.resolve_arch("x86_64", "arm64"), ("x86_64", ("x86_64",)))
        self.assertEqual(mi.resolve_arch("x86_64", "x86_64"), ("x86_64", ("x86_64",)))
        self.assertEqual(
            mi.resolve_arch("universal", "arm64"),
            ("x86_64,arm64", ("x86_64", "arm64")),
        )

    def test_arm64_on_intel_raises(self) -> None:
        with self.assertRaises(mi.MozcInstallError) as ctx:
            mi.resolve_arch("arm64", "x86_64")
        self.assertEqual(ctx.exception.step, "arch")


class CiArtifactSelectionTests(unittest.TestCase):
    def test_arm64_prefers_arm64_artifact(self) -> None:
        artifacts = [
            {"name": "Mozc_universal_binary.pkg", "expired": False},
            {"name": "Mozc_arm64.pkg", "expired": False},
            {"name": "Mozc_intel64.pkg", "expired": False},
        ]
        self.assertEqual(mi.select_ci_artifact(artifacts, "arm64"), "Mozc_arm64.pkg")

    def test_x86_64_prefers_intel64_artifact(self) -> None:
        artifacts = [
            {"name": "Mozc_universal_binary.pkg", "expired": False},
            {"name": "Mozc_intel64.pkg", "expired": False},
        ]
        self.assertEqual(mi.select_ci_artifact(artifacts, "x86_64"), "Mozc_intel64.pkg")

    def test_universal_fallback_for_both_archs(self) -> None:
        artifacts = [
            {"name": "Mozc_universal_binary.pkg", "expired": False},
            {"name": "test-logs-macOS", "expired": False},
        ]
        self.assertEqual(
            mi.select_ci_artifact(artifacts, "arm64"), "Mozc_universal_binary.pkg"
        )
        self.assertEqual(
            mi.select_ci_artifact(artifacts, "x86_64"), "Mozc_universal_binary.pkg"
        )

    def test_expired_artifacts_ignored(self) -> None:
        artifacts = [
            {"name": "Mozc_arm64.pkg", "expired": True},
            {"name": "Mozc_universal_binary.pkg", "expired": False},
        ]
        self.assertEqual(
            mi.select_ci_artifact(artifacts, "arm64"), "Mozc_universal_binary.pkg"
        )

    def test_no_matching_artifact_raises(self) -> None:
        artifacts = [{"name": "test-logs-macOS", "expired": False}]
        with self.assertRaises(mi.MozcInstallError) as ctx:
            mi.select_ci_artifact(artifacts, "arm64")
        self.assertEqual(ctx.exception.step, "ci-artifact")

    def test_explicit_artifact_selection_and_missing_error(self) -> None:
        artifacts = [{"name": "Custom_Mozc.pkg", "expired": False}]
        self.assertEqual(
            mi.select_ci_artifact(artifacts, "arm64", requested_artifact="Custom_Mozc.pkg"),
            "Custom_Mozc.pkg",
        )
        with self.assertRaises(mi.MozcInstallError):
            mi.select_ci_artifact(artifacts, "arm64", requested_artifact="Missing.pkg")


class QtReuseTests(unittest.TestCase):
    def test_mozc_qt_path_env_skips_build(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            ext_qt = tmp_path / "external_qt"
            ext_qt.mkdir()
            rt, _, _ = make_runtime(tmp_path, environ={"MOZC_QT_PATH": str(ext_qt)})
            skip, reason = mi.should_skip_qt_build(
                rt, rt.repo_root / "src", ("arm64",), rebuild_qt=False
            )
            self.assertTrue(skip)
            self.assertIn("MOZC_QT_PATH", reason)

    def test_mozc_qt_path_with_rebuild_qt_raises(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            ext_qt = tmp_path / "external_qt"
            ext_qt.mkdir()
            rt, _, _ = make_runtime(tmp_path, environ={"MOZC_QT_PATH": str(ext_qt)})
            with self.assertRaises(mi.MozcInstallError):
                mi.should_skip_qt_build(
                    rt, rt.repo_root / "src", ("arm64",), rebuild_qt=True
                )

    def test_existing_qt_matching_arch_skips(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)

            def fake_cmd(cmd, *, cwd=None, capture=False, env=None):
                if list(cmd[:2]) == ["lipo", "-archs"]:
                    return mi.CommandResult(returncode=0, stdout="x86_64 arm64\n")
                return mi.CommandResult(returncode=0)

            rt, _, _ = make_runtime(tmp_path, run_cmd=fake_cmd)
            qt_core = rt.repo_root / "src/third_party/qt/lib/QtCore.framework/QtCore"
            qt_core.parent.mkdir(parents=True)
            qt_core.write_bytes(b"stub")

            skip, _ = mi.should_skip_qt_build(
                rt, rt.repo_root / "src", ("arm64",), rebuild_qt=False
            )
            self.assertTrue(skip)

    def test_existing_qt_missing_arch_triggers_build(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)

            def fake_cmd(cmd, *, cwd=None, capture=False, env=None):
                if list(cmd[:2]) == ["lipo", "-archs"]:
                    return mi.CommandResult(returncode=0, stdout="arm64\n")
                return mi.CommandResult(returncode=0)

            rt, _, _ = make_runtime(tmp_path, run_cmd=fake_cmd)
            qt_core = rt.repo_root / "src/third_party/qt/lib/QtCore.framework/QtCore"
            qt_core.parent.mkdir(parents=True)
            qt_core.write_bytes(b"stub")

            skip, reason = mi.should_skip_qt_build(
                rt, rt.repo_root / "src", ("x86_64", "arm64"), rebuild_qt=False
            )
            self.assertFalse(skip)
            self.assertIn("x86_64", reason)

    def test_rebuild_qt_forces_build_even_when_present(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            rt, _, _ = make_runtime(tmp_path)
            qt_core = rt.repo_root / "src/third_party/qt/lib/QtCore.framework/QtCore"
            qt_core.parent.mkdir(parents=True)
            qt_core.write_bytes(b"stub")

            skip, _ = mi.should_skip_qt_build(
                rt, rt.repo_root / "src", ("arm64",), rebuild_qt=True
            )
            self.assertFalse(skip)


class GuardAndFailFastTests(unittest.TestCase):
    def test_non_macos_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            rt, _, err = make_runtime(Path(tmp), platform_system="Linux")
            rc = mi.main(["doctor"], runtime=rt)
            self.assertNotEqual(rc, 0)
            self.assertIn("Unsupported platform", err.getvalue())

    def test_old_macos_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            rt, _, err = make_runtime(Path(tmp), mac_ver="11.7.10")
            rc = mi.main(["doctor"], runtime=rt)
            self.assertNotEqual(rc, 0)
            self.assertIn("11.7.10", err.getvalue())

    def test_root_execution_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            rt, _, err = make_runtime(Path(tmp), uid=0)
            rc = mi.main(["uninstall", "--dry-run"], runtime=rt)
            self.assertNotEqual(rc, 0)
            self.assertIn("root", err.getvalue())

    def test_command_failure_exits_early_with_returncode(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            calls: list[list[str]] = []

            def failing_cmd(cmd, *, cwd=None, capture=False, env=None):
                calls.append(list(cmd))
                if cmd[:2] == ["xcode-select", "-p"]:
                    return mi.CommandResult(0, "/Applications/Xcode.app/Contents/Developer\n")
                if cmd[:2] == ["xcodebuild", "-version"]:
                    return mi.CommandResult(0, "Xcode 16.2\n")
                if len(cmd) >= 2 and cmd[1] == "build_tools/update_deps.py":
                    return mi.CommandResult(42, "", "network unreachable")
                return mi.CommandResult(0)

            rt, _, err = make_runtime(Path(tmp), run_cmd=failing_cmd)
            rc = mi.main(["install"], runtime=rt)
            self.assertEqual(rc, 42)
            self.assertIn("update-deps", err.getvalue())
            self.assertIn("network unreachable", err.getvalue())
            # Must not proceed to build_qt or bazelisk after update_deps fails.
            self.assertFalse(any("bazelisk" in c[0] for c in calls))


class DryRunTests(unittest.TestCase):
    def test_install_local_build_dry_run_commands(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            rt, out, err = make_runtime(Path(tmp), machine="arm64")
            rc = mi.main(["install", "--clean", "--dry-run"], runtime=rt)
            self.assertEqual(rc, 0, err.getvalue())
            output = out.getvalue()

            expected_snippets = [
                "build_tools/update_deps.py --nondk",
                "build_tools/build_qt.py --release --confirm_license --macos_cpus=arm64",
                "bazelisk build package --config release_build --macos_cpus=arm64",
                "launchctl bootout gui/501 /Library/LaunchAgents/org.mozc.inputmethod.Japanese.Converter.plist",
                "launchctl bootout gui/501 /Library/LaunchAgents/org.mozc.inputmethod.Japanese.Renderer.plist",
                "sudo rm -rf '/Library/Input Methods/Mozc.app'",
                "sudo pkgutil --forget org.mozc.pkg.JapaneseInput",
                "xattr -d com.apple.quarantine",
                "sudo installer -pkg",
                "launchctl bootstrap gui/501 /Library/LaunchAgents/org.mozc.inputmethod.Japanese.Converter.plist",
                "launchctl bootstrap gui/501 /Library/LaunchAgents/org.mozc.inputmethod.Japanese.Renderer.plist",
                "'/Library/Input Methods/Mozc.app/Contents/MacOS/Mozc' --register_input_source",
                "codesign --verify --deep --strict '/Library/Input Methods/Mozc.app'",
            ]
            for snippet in expected_snippets:
                self.assertIn(snippet, output)

    def test_install_from_ci_dry_run_commands(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            rt, out, err = make_runtime(Path(tmp), machine="arm64")
            rc = mi.main(["install", "--from-ci", "--dry-run"], runtime=rt)
            self.assertEqual(rc, 0, err.getvalue())
            output = out.getvalue()

            expected_snippets = [
                "gh auth status",
                "gh run list --workflow macos.yaml --branch feat/test --status success --limit 1",
                "gh run download '<run_id>'",
                "tmp/mac-install-<run_id>",
                "sudo installer -pkg",
                "rm -rf",
            ]
            for snippet in expected_snippets:
                self.assertIn(snippet, output)

    def test_uninstall_dry_run_preserves_user_data_by_default(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            rt, out, err = make_runtime(Path(tmp))
            user_support = rt.home_dir / "Library/Application Support/Mozc"
            user_support.mkdir(parents=True)

            rc = mi.main(["uninstall", "--dry-run"], runtime=rt)
            self.assertEqual(rc, 0, err.getvalue())
            output = out.getvalue()
            self.assertIn("launchctl bootout gui/501", output)
            self.assertIn("sudo rm -rf '/Library/Input Methods/Mozc.app'", output)
            self.assertIn("sudo pkgutil --forget org.mozc.pkg.JapaneseInput", output)
            self.assertIn("User data was preserved", output)
            self.assertTrue(user_support.exists())

    def test_uninstall_purge_user_data_dry_run_and_confirmation(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            rt, out, err = make_runtime(Path(tmp))
            user_support = rt.home_dir / "Library/Application Support/Mozc"
            user_support.mkdir(parents=True)
            pref_file = rt.home_dir / "Library/Preferences/org.mozc.inputmethod.Japanese.plist"
            pref_file.parent.mkdir(parents=True)
            pref_file.write_text("dummy", encoding="utf-8")

            rc = mi.main(["uninstall", "--purge-user-data", "--dry-run"], runtime=rt)
            self.assertEqual(rc, 0, err.getvalue())
            output = out.getvalue()
            self.assertIn(f"[dry-run] rm -rf {shlex.quote(str(user_support))}", output)
            self.assertIn(f"[dry-run] rm -rf {shlex.quote(str(pref_file))}", output)
            self.assertTrue(user_support.exists())
            self.assertTrue(pref_file.exists())

    def test_uninstall_purge_user_data_decline_preserves_and_accept_deletes(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            def fake_cmd(cmd, *, cwd=None, capture=False, env=None):
                if cmd[:2] == ["launchctl", "print"]:
                    return mi.CommandResult(113, "", "Could not find service")
                if cmd[0] == "ps":
                    return mi.CommandResult(0, "")
                if cmd[:2] == ["pkgutil", "--pkg-info"]:
                    return mi.CommandResult(1, "", "No receipt")
                return mi.CommandResult(0)

            rt, _, err = make_runtime(
                Path(tmp), run_cmd=fake_cmd, confirm=lambda prompt: False
            )
            user_support = rt.home_dir / "Library/Application Support/Mozc"
            user_support.mkdir(parents=True)

            rc = mi.main(["uninstall", "--purge-user-data"], runtime=rt)
            self.assertEqual(rc, 0, err.getvalue())
            self.assertTrue(user_support.exists())

            rt.confirm = lambda prompt: True
            rc = mi.main(["uninstall", "--purge-user-data"], runtime=rt)
            self.assertEqual(rc, 0, err.getvalue())
            self.assertFalse(user_support.exists())


class PkgValidationTests(unittest.TestCase):
    def test_non_pkg_suffix_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            dummy = Path(tmp) / "Mozc.dmg"
            dummy.write_bytes(b"dmg")
            with self.assertRaises(mi.MozcInstallError) as ctx:
                mi.acquire_pkg_local_file(str(dummy))
            self.assertEqual(ctx.exception.step, "pkg-validate")

    def test_missing_pkg_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            missing = Path(tmp) / "missing.pkg"
            with self.assertRaises(mi.MozcInstallError) as ctx:
                mi.acquire_pkg_local_file(str(missing))
            self.assertEqual(ctx.exception.step, "pkg-validate")


class CiDownloadCleanupTests(unittest.TestCase):
    def test_tmp_dir_cleaned_up_on_install_failure(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            download_dir_holder: list[Path] = []

            def fake_cmd(cmd, *, cwd=None, capture=False, env=None):
                if cmd[:3] == ["gh", "auth", "status"]:
                    return mi.CommandResult(0)
                if cmd[:2] == ["gh", "api"]:
                    return mi.CommandResult(
                        0,
                        '{"artifacts":[{"name":"Mozc_arm64.pkg","expired":false}]}',
                    )
                if cmd[:3] == ["gh", "run", "download"]:
                    dest = Path(cmd[cmd.index("-D") + 1])
                    download_dir_holder.append(dest)
                    (dest / "Mozc.pkg").write_bytes(b"pkg")
                    return mi.CommandResult(0)
                if cmd[:2] == ["launchctl", "print"]:
                    return mi.CommandResult(113, "", "Could not find service")
                if cmd[0] == "ps":
                    return mi.CommandResult(0, "")
                if cmd[:2] == ["xattr", "-p"]:
                    return mi.CommandResult(1, "", "No such xattr: com.apple.quarantine")
                if cmd[:2] == ["sudo", "installer"]:
                    return mi.CommandResult(1, "", "installer failed")
                return mi.CommandResult(0)

            rt, _, err = make_runtime(tmp_path, run_cmd=fake_cmd)
            rc = mi.main(["install", "--from-ci", "--run-id", "99999"], runtime=rt)
            self.assertEqual(rc, 1)
            self.assertIn("installer", err.getvalue())
            self.assertEqual(len(download_dir_holder), 1)
            self.assertFalse(download_dir_holder[0].exists())


class DoctorTests(unittest.TestCase):
    def test_doctor_ci_mode_allows_python_39(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            def fake_cmd(cmd, *, cwd=None, capture=False, env=None):
                if cmd[:3] == ["gh", "auth", "status"]:
                    return mi.CommandResult(0, "Logged in")
                return mi.CommandResult(0)

            rt, out, _ = make_runtime(
                Path(tmp),
                python_version=(3, 9, 6),
                run_cmd=fake_cmd,
                which_map={"gh": "/opt/homebrew/bin/gh"},
            )
            rc = mi.main(["doctor", "--mode", "ci"], runtime=rt)
            self.assertEqual(rc, 0)
            self.assertIn("Python 3.9.6", out.getvalue())

    def test_doctor_build_mode_reports_missing_tools(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            def fake_cmd(cmd, *, cwd=None, capture=False, env=None):
                if cmd[:2] == ["xcode-select", "-p"]:
                    return mi.CommandResult(0, "/Library/Developer/CommandLineTools\n")
                return mi.CommandResult(0)

            rt, out, _ = make_runtime(
                Path(tmp),
                python_version=(3, 9, 6),
                run_cmd=fake_cmd,
                which_map={"bazelisk": None, "cmake": None},
            )
            rc = mi.main(["doctor", "--mode", "build"], runtime=rt)
            self.assertEqual(rc, 1)
            output = out.getvalue()
            self.assertIn("[NG] python3 (>= 3.12)", output)
            self.assertIn("[NG] Xcode.app", output)
            self.assertIn("brew install bazelisk", output)
            self.assertIn("brew install cmake", output)


class SslCertEnvTests(unittest.TestCase):
    def test_sets_macos_ca_bundle_when_default_paths_missing(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            rt, out, _ = make_runtime(Path(tmp), environ={})
            rt.ssl_verify_paths = lambda: ssl.DefaultVerifyPaths(
                cafile=None,
                capath=None,
                openssl_cafile_env="SSL_CERT_FILE",
                openssl_cafile="/nonexistent/cert.pem",
                openssl_capath_env="SSL_CERT_DIR",
                openssl_capath="/nonexistent/certs",
            )
            env = mi._build_update_deps_env(rt)
            if Path("/etc/ssl/cert.pem").is_file():
                self.assertIsNotNone(env)
                self.assertEqual(env["SSL_CERT_FILE"], "/etc/ssl/cert.pem")
                self.assertIn("/etc/ssl/cert.pem", out.getvalue())

    def test_respects_existing_ssl_cert_file_env(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            rt, _, _ = make_runtime(
                Path(tmp), environ={"SSL_CERT_FILE": "/custom/ca.pem"}
            )
            self.assertIsNone(mi._build_update_deps_env(rt))


if __name__ == "__main__":
    unittest.main()
