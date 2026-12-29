#!/usr/bin/env python3
"""macOS installation and management CLI for mozc-custom.

Supports local builds (with NDK skipped and host-only Qt by default),
GitHub Actions artifact installation, local .pkg installation,
reliable LaunchAgent/process refresh, input source registration,
post-install verification, environment diagnostics, and safe uninstallation.

Standard library only. Python 3.9+ compatible for all operations except
local builds, which require Python 3.12+ per Mozc's build requirements.
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass, field
import glob
import json
import os
from pathlib import Path
import platform
import plistlib
import shlex
import shutil
import signal
import ssl
import subprocess
import sys
import time
from typing import Any, Callable, Mapping, Optional, Sequence, TextIO

MIN_MACOS_VERSION = (12, 0)
MIN_BUILD_PYTHON_VERSION = (3, 12)
SUPPORTED_HOST_ARCHS = ("arm64", "x86_64")

MOZC_APP_PATH = Path("/Library/Input Methods/Mozc.app")
CONVERTER_PLIST_PATH = Path(
    "/Library/LaunchAgents/org.mozc.inputmethod.Japanese.Converter.plist"
)
RENDERER_PLIST_PATH = Path(
    "/Library/LaunchAgents/org.mozc.inputmethod.Japanese.Renderer.plist"
)
APPLICATIONS_MOZC_PATH = Path("/Applications/Mozc")

SYSTEM_INSTALL_PATHS = (
    MOZC_APP_PATH,
    CONVERTER_PLIST_PATH,
    RENDERER_PLIST_PATH,
    APPLICATIONS_MOZC_PATH,
)

CONVERTER_LABEL = "org.mozc.inputmethod.Japanese.Converter"
RENDERER_LABEL = "org.mozc.inputmethod.Japanese.Renderer"
LAUNCH_AGENTS = (
    (CONVERTER_LABEL, CONVERTER_PLIST_PATH),
    (RENDERER_LABEL, RENDERER_PLIST_PATH),
)

PACKAGE_RECEIPT_ID = "org.mozc.pkg.JapaneseInput"

MOZC_PROCESS_NAMES = (
    "Mozc",
    "MozcConverter",
    "MozcRenderer",
    "MozcPrelauncher",
    "ConfigDialog",
    "DictionaryTool",
    "WordRegisterDialog",
    "AboutDialog",
    "ErrorMessageDialog",
)

VERIFY_BINARY_PATHS = (
    MOZC_APP_PATH / "Contents/MacOS/Mozc",
    MOZC_APP_PATH
    / "Contents/Resources/MozcConverter.app/Contents/MacOS/MozcConverter",
    MOZC_APP_PATH
    / "Contents/Resources/MozcRenderer.app/Contents/MacOS/MozcRenderer",
)

CI_WORKFLOW_FILE = "macos.yaml"
CI_ARTIFACT_CANDIDATES = {
    "arm64": ("Mozc_arm64.pkg", "Mozc_universal_binary.pkg"),
    "x86_64": ("Mozc_intel64.pkg", "Mozc_universal_binary.pkg"),
}


class MozcInstallError(Exception):
    """Explicit failure with step context, exit code, and remediation hint."""

    def __init__(
        self,
        step: str,
        message: str,
        *,
        returncode: Optional[int] = None,
        hint: Optional[str] = None,
    ) -> None:
        super().__init__(message)
        self.step = step
        self.message = message
        self.returncode = returncode
        self.hint = hint

    def format_error(self) -> str:
        lines = [f"[ERROR] Step '{self.step}' failed: {self.message}"]
        if self.returncode is not None:
            lines.append(f"  Exit code: {self.returncode}")
        if self.hint:
            lines.append(f"  Hint: {self.hint}")
        return "\n".join(lines)


@dataclass(frozen=True)
class CommandResult:
    returncode: int
    stdout: str = ""
    stderr: str = ""


def _default_run_cmd(
    cmd: Sequence[str],
    *,
    cwd: Optional[Path] = None,
    capture: bool = False,
    env: Optional[Mapping[str, str]] = None,
) -> CommandResult:
    try:
        completed = subprocess.run(
            list(cmd),
            cwd=str(cwd) if cwd is not None else None,
            env=dict(env) if env is not None else None,
            stdout=subprocess.PIPE if capture else None,
            stderr=subprocess.PIPE if capture else None,
            text=True,
            check=False,
        )
    except OSError as exc:
        raise MozcInstallError(
            step="command",
            message=f"Failed to launch command {shlex.join(cmd)}: {exc}",
            hint="Ensure the executable exists and is accessible in PATH.",
        ) from exc
    return CommandResult(
        returncode=completed.returncode,
        stdout=completed.stdout or "",
        stderr=completed.stderr or "",
    )


def _default_confirm(prompt: str) -> bool:
    if not sys.stdin.isatty():
        raise MozcInstallError(
            step="confirm",
            message="Interactive confirmation required, but stdin is not a TTY.",
            hint="Re-run with --yes (-y) to skip interactive confirmation.",
        )
    try:
        answer = input(f"{prompt} [y/N]: ").strip().lower()
    except EOFError:
        return False
    return answer in ("y", "yes")


def default_repo_root() -> Path:
    return Path(__file__).resolve().parents[2]


@dataclass
class Runtime:
    repo_root: Path = field(default_factory=default_repo_root)
    home_dir: Path = field(default_factory=Path.home)
    dry_run: bool = False
    yes: bool = False
    environ: Mapping[str, str] = field(default_factory=lambda: os.environ)
    platform_system: Callable[[], str] = platform.system
    mac_ver: Callable[[], str] = lambda: platform.mac_ver()[0]
    machine: Callable[[], str] = platform.machine
    geteuid: Callable[[], int] = os.geteuid
    python_version: tuple[int, int, int] = field(
        default_factory=lambda: (
            sys.version_info[0],
            sys.version_info[1],
            sys.version_info[2],
        )
    )
    python_executable: str = field(default_factory=lambda: sys.executable)
    ssl_verify_paths: Callable[[], ssl.DefaultVerifyPaths] = (
        ssl.get_default_verify_paths
    )
    which: Callable[[str], Optional[str]] = shutil.which
    run_cmd: Callable[..., CommandResult] = _default_run_cmd
    kill_pid: Callable[[int, int], None] = os.kill
    sleep: Callable[[float], None] = time.sleep
    monotonic: Callable[[], float] = time.monotonic
    confirm: Callable[[str], bool] = _default_confirm
    out: TextIO = field(default_factory=lambda: sys.stdout)
    err: TextIO = field(default_factory=lambda: sys.stderr)

    def log(self, message: str) -> None:
        print(message, file=self.out)

    @staticmethod
    def format_cmd(cmd: Sequence[str], cwd: Optional[Path] = None) -> str:
        rendered = shlex.join(cmd)
        if cwd is not None:
            return f"(cd {shlex.quote(str(cwd))} && {rendered})"
        return rendered

    def execute(
        self,
        cmd: Sequence[str],
        *,
        step: str,
        cwd: Optional[Path] = None,
        capture: bool = False,
        check: bool = True,
        hint: Optional[str] = None,
        mutating: bool = True,
        env: Optional[Mapping[str, str]] = None,
    ) -> CommandResult:
        if self.dry_run and mutating:
            self.log(f"[dry-run] {self.format_cmd(cmd, cwd=cwd)}")
            return CommandResult(returncode=0)

        result = self.run_cmd(cmd, cwd=cwd, capture=capture, env=env)
        if check and result.returncode != 0:
            detail_parts = [f"Command failed: {self.format_cmd(cmd, cwd=cwd)}"]
            stderr_text = result.stderr.strip()
            stdout_text = result.stdout.strip()
            if stderr_text:
                detail_parts.append(f"stderr: {stderr_text}")
            elif stdout_text:
                detail_parts.append(f"stdout: {stdout_text}")
            raise MozcInstallError(
                step=step,
                message="\n  ".join(detail_parts),
                returncode=result.returncode,
                hint=hint,
            )
        return result


def parse_macos_version(version_str: str) -> tuple[int, ...]:
    cleaned = version_str.strip()
    if not cleaned:
        raise MozcInstallError(
            step="guard",
            message="Could not determine macOS version.",
            hint="Verify that this script is running on macOS 12.0 or later.",
        )
    parts: list[int] = []
    for token in cleaned.split("."):
        if not token.isdigit():
            raise MozcInstallError(
                step="guard",
                message=f"Unexpected macOS version string: '{version_str}'.",
                hint="Verify that this script is running on macOS 12.0 or later.",
            )
        parts.append(int(token))
    if len(parts) == 1:
        parts.append(0)
    return tuple(parts)


def check_common_guards(rt: Runtime) -> tuple[str, str]:
    system_name = rt.platform_system()
    if system_name != "Darwin":
        raise MozcInstallError(
            step="guard",
            message=f"Unsupported platform '{system_name}'. macOS (Darwin) is required.",
            hint="Run this script on macOS 12.0 or later.",
        )

    mac_ver_str = rt.mac_ver()
    parsed_ver = parse_macos_version(mac_ver_str)
    if parsed_ver < MIN_MACOS_VERSION:
        raise MozcInstallError(
            step="guard",
            message=(
                f"macOS {mac_ver_str} is not supported "
                f"(macOS {MIN_MACOS_VERSION[0]}.{MIN_MACOS_VERSION[1]}+ required)."
            ),
            hint="Upgrade macOS to 12.0 or later.",
        )

    if rt.geteuid() == 0:
        raise MozcInstallError(
            step="guard",
            message="Running directly as root (e.g. via sudo) is prohibited.",
            hint=(
                "Run as your normal macOS login user. This script invokes sudo "
                "internally only for privileged operations (installer, system "
                "path removal, pkgutil)."
            ),
        )

    host_arch = rt.machine()
    if host_arch not in SUPPORTED_HOST_ARCHS:
        raise MozcInstallError(
            step="guard",
            message=f"Unsupported macOS CPU architecture: '{host_arch}'.",
            hint=f"Supported architectures: {', '.join(SUPPORTED_HOST_ARCHS)}.",
        )

    return mac_ver_str, host_arch


def resolve_arch(arch_arg: str, host_arch: str) -> tuple[str, tuple[str, ...]]:
    if host_arch not in SUPPORTED_HOST_ARCHS:
        raise MozcInstallError(
            step="arch",
            message=f"Unsupported host architecture: '{host_arch}'.",
            hint=f"Supported architectures: {', '.join(SUPPORTED_HOST_ARCHS)}.",
        )

    if arch_arg == "host":
        return host_arch, (host_arch,)
    if arch_arg == "arm64":
        if host_arch == "x86_64":
            raise MozcInstallError(
                step="arch",
                message="Building --arch arm64 on an Intel (x86_64) Mac is not supported.",
                hint="Use --arch host, --arch x86_64, or --arch universal (on arm64).",
            )
        return "arm64", ("arm64",)
    if arch_arg == "x86_64":
        return "x86_64", ("x86_64",)
    if arch_arg == "universal":
        return "x86_64,arm64", ("x86_64", "arm64")

    raise MozcInstallError(
        step="arch",
        message=f"Unknown --arch value: '{arch_arg}'.",
        hint="Choose one of: host, arm64, x86_64, universal.",
    )


def select_ci_artifact(
    artifacts: Sequence[Mapping[str, Any]],
    host_arch: str,
    requested_artifact: Optional[str] = None,
) -> str:
    available = [
        str(item["name"])
        for item in artifacts
        if item.get("name") and not item.get("expired", False)
    ]

    if requested_artifact is not None:
        if requested_artifact in available:
            return requested_artifact
        available_display = ", ".join(available) if available else "(none)"
        raise MozcInstallError(
            step="ci-artifact",
            message=(
                f"Requested artifact '{requested_artifact}' was not found "
                f"(or has expired). Available artifacts: {available_display}"
            ),
            hint="Verify the artifact name with `gh run view <run-id>`.",
        )

    candidates = CI_ARTIFACT_CANDIDATES.get(host_arch)
    if not candidates:
        raise MozcInstallError(
            step="ci-artifact",
            message=f"No CI artifact mapping defined for host architecture '{host_arch}'.",
            hint="Specify an artifact explicitly with --artifact <NAME>.",
        )

    for candidate in candidates:
        if candidate in available:
            return candidate

    available_display = ", ".join(available) if available else "(none)"
    raise MozcInstallError(
        step="ci-artifact",
        message=(
            f"No compatible .pkg artifact found for architecture '{host_arch}'. "
            f"Expected one of {', '.join(candidates)}; available: {available_display}"
        ),
        hint="Check the GitHub Actions run or specify --artifact <NAME> / --run-id <ID>.",
    )


def _find_qt_core_binary(qt_root: Path) -> Optional[Path]:
    candidates = (
        qt_root / "lib/QtCore.framework/QtCore",
        qt_root / "lib/QtCore.framework/Versions/A/QtCore",
    )
    for candidate in candidates:
        if candidate.exists():
            return candidate
    return None


def should_skip_qt_build(
    rt: Runtime,
    src_dir: Path,
    required_archs: Sequence[str],
    rebuild_qt: bool,
) -> tuple[bool, str]:
    mozc_qt_path_env = rt.environ.get("MOZC_QT_PATH", "").strip()
    if mozc_qt_path_env:
        if rebuild_qt:
            raise MozcInstallError(
                step="qt-check",
                message="--rebuild-qt cannot be used while MOZC_QT_PATH is set.",
                hint="Unset MOZC_QT_PATH to rebuild src/third_party/qt, or omit --rebuild-qt.",
            )
        qt_dir = (
            Path(mozc_qt_path_env)
            if mozc_qt_path_env.startswith("/")
            else src_dir / mozc_qt_path_env
        )
        if not rt.dry_run and not qt_dir.is_dir():
            raise MozcInstallError(
                step="qt-check",
                message=f"MOZC_QT_PATH points to a non-existent directory: {qt_dir}",
                hint="Fix or unset MOZC_QT_PATH.",
            )
        return True, f"Using external Qt from MOZC_QT_PATH={qt_dir}"

    if rebuild_qt:
        return False, "--rebuild-qt specified"

    qt_dir = src_dir / "third_party/qt"
    qt_core = _find_qt_core_binary(qt_dir)
    if qt_core is None:
        return False, f"Prebuilt Qt not found under {qt_dir}"

    lipo_res = rt.execute(
        ["lipo", "-archs", str(qt_core)],
        step="qt-check",
        capture=True,
        check=False,
        mutating=False,
    )
    if lipo_res.returncode != 0:
        return False, f"Could not inspect existing Qt architectures ({qt_core})"

    present_archs = set(lipo_res.stdout.strip().split())
    missing = [arch for arch in required_archs if arch not in present_archs]
    if not missing:
        return (
            True,
            f"Reusing existing Qt in {qt_dir} (archs: {' '.join(sorted(present_archs))})",
        )

    return (
        False,
        f"Existing Qt in {qt_dir} has archs {sorted(present_archs)}, "
        f"missing {missing}",
    )


def _check_xcode(rt: Runtime) -> tuple[bool, str, Optional[str]]:
    sel = rt.execute(
        ["xcode-select", "-p"],
        step="doctor",
        capture=True,
        check=False,
        mutating=False,
    )
    if sel.returncode != 0:
        return (
            False,
            f"xcode-select -p failed: {sel.stderr.strip() or 'not configured'}",
            "Install full Xcode.app and run: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer",
        )
    dev_dir = sel.stdout.strip()
    if "CommandLineTools" in dev_dir or not dev_dir:
        return (
            False,
            f"Active developer dir is CommandLineTools ({dev_dir}); full Xcode.app is required",
            "Install Xcode.app and run: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer",
        )
    xb = rt.execute(
        ["xcodebuild", "-version"],
        step="doctor",
        capture=True,
        check=False,
        mutating=False,
    )
    if xb.returncode != 0:
        return (
            False,
            f"xcodebuild -version failed: {xb.stderr.strip() or xb.stdout.strip()}",
            "Open Xcode.app once to finish installation and accept the license (`sudo xcodebuild -license accept`).",
        )
    first_line = xb.stdout.strip().splitlines()[0] if xb.stdout.strip() else "Xcode"
    return True, f"{first_line} ({dev_dir})", None


def _check_build_prerequisites(rt: Runtime) -> list[tuple[str, bool, str, Optional[str]]]:
    results: list[tuple[str, bool, str, Optional[str]]] = []

    py_ver_str = ".".join(str(x) for x in rt.python_version)
    py_ok = rt.python_version[:2] >= MIN_BUILD_PYTHON_VERSION
    results.append(
        (
            "python3 (>= 3.12)",
            py_ok,
            f"Python {py_ver_str} ({rt.python_executable})",
            None
            if py_ok
            else "Install Python 3.12+ (e.g. `brew install python@3.14`) and run with that python3.",
        )
    )

    xcode_ok, xcode_detail, xcode_hint = _check_xcode(rt)
    results.append(("Xcode.app", xcode_ok, xcode_detail, xcode_hint))

    bazelisk_path = rt.which("bazelisk")
    results.append(
        (
            "bazelisk",
            bazelisk_path is not None,
            bazelisk_path or "not found in PATH",
            None if bazelisk_path else "brew install bazelisk",
        )
    )

    cmake_path = rt.which("cmake")
    results.append(
        (
            "cmake",
            cmake_path is not None,
            cmake_path or "not found in PATH",
            None if cmake_path else "brew install cmake",
        )
    )

    return results


def _check_ci_prerequisites(rt: Runtime) -> list[tuple[str, bool, str, Optional[str]]]:
    results: list[tuple[str, bool, str, Optional[str]]] = []
    gh_path = rt.which("gh")
    results.append(
        (
            "gh",
            gh_path is not None,
            gh_path or "not found in PATH",
            None if gh_path else "brew install gh",
        )
    )

    if gh_path is None:
        results.append(
            (
                "gh auth",
                False,
                "skipped because gh is not installed",
                "Install gh and run: gh auth login",
            )
        )
        return results

    auth = rt.execute(
        ["gh", "auth", "status"],
        step="doctor",
        capture=True,
        check=False,
        mutating=False,
    )
    if auth.returncode == 0:
        results.append(("gh auth", True, "authenticated", None))
    else:
        detail = auth.stderr.strip() or auth.stdout.strip() or "not authenticated"
        results.append(("gh auth", False, detail.splitlines()[0], "gh auth login"))
    return results


def _ensure_prerequisites(
    step: str, checks: Sequence[tuple[str, bool, str, Optional[str]]]
) -> None:
    failures = [item for item in checks if not item[1]]
    if not failures:
        return

    missing_lines = [f"  - {name}: {detail}" for name, _, detail, _ in failures]
    hints = [hint for _, _, _, hint in failures if hint]
    unique_hints = list(dict.fromkeys(hints))
    raise MozcInstallError(
        step=step,
        message="Missing or invalid prerequisites:\n" + "\n".join(missing_lines),
        hint=" ; ".join(unique_hints) if unique_hints else None,
    )


def _is_launch_agent_loaded(rt: Runtime, uid: int, label: str) -> bool:
    target = f"gui/{uid}/{label}"
    res = rt.execute(
        ["launchctl", "print", target],
        step="launchctl-check",
        capture=True,
        check=False,
        mutating=False,
    )
    if res.returncode == 0:
        return True
    combined = f"{res.stdout}\n{res.stderr}".lower()
    if "could not find service" in combined or res.returncode == 113:
        return False
    raise MozcInstallError(
        step="launchctl-check",
        message=f"Unexpected launchctl print failure for {target}: {res.stderr.strip() or res.stdout.strip()}",
        returncode=res.returncode,
        hint="Check your macOS GUI login session and LaunchAgents state.",
    )


def stop_launch_agents(rt: Runtime) -> None:
    uid = rt.geteuid()
    domain = f"gui/{uid}"
    for label, plist_path in LAUNCH_AGENTS:
        if rt.dry_run:
            rt.execute(
                ["launchctl", "bootout", domain, str(plist_path)],
                step="stop-launch-agents",
                mutating=True,
            )
            continue

        if not _is_launch_agent_loaded(rt, uid, label):
            rt.log(f"[skip] LaunchAgent already unloaded: {label}")
            continue

        bootout_target = (
            [domain, str(plist_path)]
            if plist_path.exists()
            else [f"{domain}/{label}"]
        )
        res = rt.execute(
            ["launchctl", "bootout", *bootout_target],
            step="stop-launch-agents",
            capture=True,
            check=False,
            mutating=True,
        )
        if res.returncode != 0:
            # Verify whether the service actually unloaded before treating as error.
            if _is_launch_agent_loaded(rt, uid, label):
                raise MozcInstallError(
                    step="stop-launch-agents",
                    message=(
                        f"Failed to bootout LaunchAgent {label}: "
                        f"{res.stderr.strip() or res.stdout.strip()}"
                    ),
                    returncode=res.returncode,
                    hint="Try logging out and back in, or inspect `launchctl print`.",
                )
        rt.log(f"[ok] Stopped LaunchAgent: {label}")


def reload_launch_agents(rt: Runtime) -> None:
    uid = rt.geteuid()
    domain = f"gui/{uid}"
    for label, plist_path in LAUNCH_AGENTS:
        if rt.dry_run:
            rt.execute(
                ["launchctl", "bootstrap", domain, str(plist_path)],
                step="reload-launch-agents",
                mutating=True,
            )
            continue

        if not plist_path.exists():
            raise MozcInstallError(
                step="reload-launch-agents",
                message=f"LaunchAgent plist not found: {plist_path}",
                hint="Verify that the Mozc package installed cleanly.",
            )

        if _is_launch_agent_loaded(rt, uid, label):
            rt.execute(
                ["launchctl", "bootout", domain, str(plist_path)],
                step="reload-launch-agents",
                capture=True,
                check=False,
                mutating=True,
            )

        rt.execute(
            ["launchctl", "bootstrap", domain, str(plist_path)],
            step="reload-launch-agents",
            capture=True,
            check=True,
            hint="Verify plist permissions and ensure you are running in a GUI session.",
            mutating=True,
        )
        rt.log(f"[ok] Loaded LaunchAgent: {label}")


def _list_running_mozc_processes(rt: Runtime, uid: int) -> list[tuple[int, str]]:
    res = rt.execute(
        ["ps", "-u", str(uid), "-o", "pid=,comm="],
        step="process-list",
        capture=True,
        check=True,
        hint="Ensure `ps` can inspect your current user's processes.",
        mutating=False,
    )
    target_set = set(MOZC_PROCESS_NAMES)
    found: list[tuple[int, str]] = []
    for raw_line in res.stdout.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        parts = line.split(None, 1)
        if len(parts) != 2 or not parts[0].isdigit():
            continue
        pid = int(parts[0])
        comm = parts[1].strip()
        name = os.path.basename(comm)
        if name in target_set:
            found.append((pid, name))
    return found


def terminate_mozc_processes(
    rt: Runtime,
    *,
    timeout_sec: float = 5.0,
    poll_interval_sec: float = 0.2,
) -> None:
    if rt.dry_run:
        rt.log(
            "[dry-run] Terminate running Mozc processes: "
            + ", ".join(MOZC_PROCESS_NAMES)
        )
        return

    uid = rt.geteuid()
    running = _list_running_mozc_processes(rt, uid)
    if not running:
        rt.log("[skip] No running Mozc processes found.")
        return

    for pid, name in running:
        rt.log(f"[stop] Sending SIGTERM to {name} (pid={pid})")
        try:
            rt.kill_pid(pid, signal.SIGTERM)
        except ProcessLookupError:
            continue
        except PermissionError as exc:
            raise MozcInstallError(
                step="stop-processes",
                message=f"Permission denied while stopping {name} (pid={pid}): {exc}",
                hint="Close the Mozc process manually and retry.",
            ) from exc

    deadline = rt.monotonic() + timeout_sec
    while True:
        remaining = _list_running_mozc_processes(rt, uid)
        if not remaining:
            rt.log("[ok] All Mozc processes terminated.")
            return
        if rt.monotonic() >= deadline:
            desc = ", ".join(f"{name}(pid={pid})" for pid, name in remaining)
            raise MozcInstallError(
                step="stop-processes",
                message=f"Timed out waiting for Mozc processes to exit: {desc}",
                hint="Switch input source away from Mozc or quit Mozc dialogs, then retry.",
            )
        rt.sleep(poll_interval_sec)


def remove_system_installation(rt: Runtime) -> None:
    rm_cmd = ["sudo", "rm", "-rf", *(str(p) for p in SYSTEM_INSTALL_PATHS)]
    rt.execute(
        rm_cmd,
        step="remove-system-files",
        hint="Verify sudo privileges and retry.",
        mutating=True,
    )

    if rt.dry_run:
        rt.execute(
            ["sudo", "pkgutil", "--forget", PACKAGE_RECEIPT_ID],
            step="forget-receipt",
            mutating=True,
        )
        return

    receipt_check = rt.execute(
        ["pkgutil", "--pkg-info", PACKAGE_RECEIPT_ID],
        step="check-receipt",
        capture=True,
        check=False,
        mutating=False,
    )
    if receipt_check.returncode == 0:
        rt.execute(
            ["sudo", "pkgutil", "--forget", PACKAGE_RECEIPT_ID],
            step="forget-receipt",
            hint="Verify sudo privileges and retry.",
            mutating=True,
        )
        rt.log(f"[ok] Forgot package receipt: {PACKAGE_RECEIPT_ID}")
    else:
        rt.log(f"[skip] Package receipt not present: {PACKAGE_RECEIPT_ID}")


def remove_quarantine(rt: Runtime, pkg_path: Path) -> None:
    if rt.dry_run:
        rt.execute(
            ["xattr", "-d", "com.apple.quarantine", str(pkg_path)],
            step="remove-quarantine",
            mutating=True,
        )
        return

    check = rt.execute(
        ["xattr", "-p", "com.apple.quarantine", str(pkg_path)],
        step="check-quarantine",
        capture=True,
        check=False,
        mutating=False,
    )
    if check.returncode == 0:
        rt.execute(
            ["xattr", "-d", "com.apple.quarantine", str(pkg_path)],
            step="remove-quarantine",
            capture=True,
            check=True,
            hint="Check file permissions on the .pkg file.",
            mutating=True,
        )
        rt.log(f"[ok] Removed com.apple.quarantine from {pkg_path}")
        return

    if "No such xattr" in check.stderr or "No such attribute" in check.stderr:
        rt.log(f"[skip] No quarantine attribute on {pkg_path}")
        return

    raise MozcInstallError(
        step="check-quarantine",
        message=(
            f"Failed to inspect quarantine attribute on {pkg_path}: "
            f"{check.stderr.strip() or check.stdout.strip()}"
        ),
        returncode=check.returncode,
        hint="Verify that the .pkg path is readable.",
    )


def register_input_source(rt: Runtime) -> None:
    mozc_bin = MOZC_APP_PATH / "Contents/MacOS/Mozc"
    if not rt.dry_run and not mozc_bin.exists():
        raise MozcInstallError(
            step="register-input-source",
            message=f"Mozc executable not found: {mozc_bin}",
            hint="Confirm the package installed /Library/Input Methods/Mozc.app properly.",
        )
    rt.execute(
        [str(mozc_bin), "--register_input_source"],
        step="register-input-source",
        capture=True,
        check=True,
        hint="Ensure you are running in a macOS GUI login session as a non-root user.",
        mutating=True,
    )
    if not rt.dry_run:
        rt.log("[ok] Registered Mozc input source.")


def find_user_data_paths(home_dir: Path) -> list[Path]:
    candidates: list[Path] = [
        home_dir / "Library/Application Support/Mozc",
        home_dir / "Library/Logs/Mozc",
    ]
    prefs_pattern = str(home_dir / "Library/Preferences/org.mozc.*")
    pref_matches = sorted(Path(p) for p in glob.glob(prefs_pattern))
    existing = [p for p in candidates if p.exists() or p.is_symlink()]
    existing.extend(pref_matches)
    return existing


def _remove_path(path: Path) -> None:
    if path.is_symlink() or path.is_file():
        path.unlink()
    elif path.is_dir():
        shutil.rmtree(path)


def _resolve_git_branch(rt: Runtime) -> str:
    res = rt.execute(
        ["git", "rev-parse", "--abbrev-ref", "HEAD"],
        step="git-branch",
        cwd=rt.repo_root,
        capture=True,
        check=True,
        hint="Specify the target branch explicitly with --branch <BRANCH> or --run-id <ID>.",
        mutating=False,
    )
    branch = res.stdout.strip()
    if not branch or branch == "HEAD":
        raise MozcInstallError(
            step="git-branch",
            message="Repository is in detached HEAD state; cannot auto-detect branch.",
            hint="Specify --branch <BRANCH> or --run-id <ID>.",
        )
    return branch


def _build_update_deps_env(rt: Runtime) -> Optional[dict[str, str]]:
    """Provides macOS system CA bundle when python.org Python lacks default certs."""
    if rt.environ.get("SSL_CERT_FILE") or rt.environ.get("SSL_CERT_DIR"):
        return None
    verify_paths = rt.ssl_verify_paths()
    has_cafile = bool(verify_paths.cafile and Path(verify_paths.cafile).is_file())
    has_capath = bool(verify_paths.capath and Path(verify_paths.capath).is_dir())
    if has_cafile or has_capath:
        return None
    macos_ca_bundle = Path("/etc/ssl/cert.pem")
    if macos_ca_bundle.is_file():
        env = dict(rt.environ)
        env["SSL_CERT_FILE"] = str(macos_ca_bundle)
        rt.log(f"[info] Using macOS CA bundle for update_deps.py: {macos_ca_bundle}")
        return env
    return None


def acquire_pkg_local_build(
    rt: Runtime,
    *,
    arch_arg: str,
    rebuild_qt: bool,
    host_arch: str,
) -> Path:
    src_dir = rt.repo_root / "src"
    if not rt.dry_run and not src_dir.is_dir():
        raise MozcInstallError(
            step="local-build",
            message=f"Mozc source directory not found: {src_dir}",
            hint="Run this script from inside the mozc-custom repository.",
        )

    macos_cpus, required_archs = resolve_arch(arch_arg, host_arch)

    if rt.dry_run:
        rt.log(
            "[dry-run] Verify build prerequisites: "
            "Xcode.app, bazelisk, cmake, python3 >= 3.12"
        )
    else:
        _ensure_prerequisites("build-prerequisites", _check_build_prerequisites(rt))

    update_deps_env = None if rt.dry_run else _build_update_deps_env(rt)
    rt.execute(
        [rt.python_executable, "build_tools/update_deps.py", "--nondk"],
        step="update-deps",
        cwd=src_dir,
        hint="Check network connectivity, SSL certificates, and Python 3.12+ environment.",
        mutating=True,
        env=update_deps_env,
    )

    skip_qt, qt_reason = should_skip_qt_build(
        rt, src_dir, required_archs, rebuild_qt
    )
    if skip_qt:
        rt.log(f"[skip] Qt build: {qt_reason}")
    else:
        rt.log(f"[build] Qt build required: {qt_reason}")
        rt.execute(
            [
                rt.python_executable,
                "build_tools/build_qt.py",
                "--release",
                "--confirm_license",
                f"--macos_cpus={macos_cpus}",
            ],
            step="build-qt",
            cwd=src_dir,
            hint="Verify Xcode.app, cmake, and available disk space.",
            mutating=True,
        )

    rt.execute(
        [
            "bazelisk",
            "build",
            "package",
            "--config",
            "release_build",
            f"--macos_cpus={macos_cpus}",
        ],
        step="bazel-build",
        cwd=src_dir,
        hint="Check Bazel output above for compilation or signing errors.",
        mutating=True,
    )

    pkg_path = src_dir / "bazel-bin/mac/Mozc.pkg"
    if not rt.dry_run and not pkg_path.is_file():
        raise MozcInstallError(
            step="bazel-build",
            message=f"Expected package was not generated: {pkg_path}",
            hint="Inspect the bazelisk build output above.",
        )
    return pkg_path


def acquire_pkg_from_ci(
    rt: Runtime,
    *,
    branch: Optional[str],
    run_id: Optional[str],
    artifact: Optional[str],
    host_arch: str,
) -> tuple[Path, Optional[Path]]:
    if rt.dry_run:
        rt.execute(["gh", "auth", "status"], step="ci-prerequisites", mutating=True)
        resolved_run_id = run_id or "<run_id>"
        if run_id is None:
            resolved_branch = branch or _resolve_git_branch(rt)
            rt.execute(
                [
                    "gh",
                    "run",
                    "list",
                    "--workflow",
                    CI_WORKFLOW_FILE,
                    "--branch",
                    resolved_branch,
                    "--status",
                    "success",
                    "--limit",
                    "1",
                    "--json",
                    "databaseId,headSha,headBranch,displayTitle,createdAt",
                ],
                step="ci-run-list",
                cwd=rt.repo_root,
                mutating=True,
            )
        rt.execute(
            [
                "gh",
                "api",
                f"repos/{{owner}}/{{repo}}/actions/runs/{resolved_run_id}/artifacts?per_page=100",
            ],
            step="ci-artifacts",
            cwd=rt.repo_root,
            mutating=True,
        )
        artifact_placeholder = (
            artifact or f"<auto:{'/'.join(CI_ARTIFACT_CANDIDATES[host_arch])}>"
        )
        download_dir = rt.repo_root / "tmp" / f"mac-install-{resolved_run_id}"
        rt.execute(
            [
                "gh",
                "run",
                "download",
                resolved_run_id,
                "-n",
                artifact_placeholder,
                "-D",
                str(download_dir),
            ],
            step="ci-download",
            cwd=rt.repo_root,
            mutating=True,
        )
        return download_dir / "Mozc.pkg", download_dir

    _ensure_prerequisites("ci-prerequisites", _check_ci_prerequisites(rt))

    if run_id is None:
        resolved_branch = branch or _resolve_git_branch(rt)
        list_res = rt.execute(
            [
                "gh",
                "run",
                "list",
                "--workflow",
                CI_WORKFLOW_FILE,
                "--branch",
                resolved_branch,
                "--status",
                "success",
                "--limit",
                "1",
                "--json",
                "databaseId,headSha,headBranch,displayTitle,createdAt",
            ],
            step="ci-run-list",
            cwd=rt.repo_root,
            capture=True,
            check=True,
            hint="Ensure GitHub Actions has a successful macos.yaml run on this branch.",
            mutating=False,
        )
        try:
            runs = json.loads(list_res.stdout)
        except json.JSONDecodeError as exc:
            raise MozcInstallError(
                step="ci-run-list",
                message=f"Failed to parse gh run list JSON output: {exc}",
            ) from exc

        if not runs:
            raise MozcInstallError(
                step="ci-run-list",
                message=(
                    f"No successful '{CI_WORKFLOW_FILE}' run found on branch "
                    f"'{resolved_branch}'."
                ),
                hint="Specify another branch with --branch <BRANCH> or a specific run with --run-id <ID>.",
            )
        run_info = runs[0]
        resolved_run_id = str(run_info["databaseId"])
        rt.log(
            f"[ci] Selected run {resolved_run_id} "
            f"(branch={run_info.get('headBranch')}, "
            f"sha={str(run_info.get('headSha', ''))[:10]}, "
            f"title={run_info.get('displayTitle')})"
        )
    else:
        resolved_run_id = run_id

    art_res = rt.execute(
        [
            "gh",
            "api",
            f"repos/{{owner}}/{{repo}}/actions/runs/{resolved_run_id}/artifacts?per_page=100",
        ],
        step="ci-artifacts",
        cwd=rt.repo_root,
        capture=True,
        check=True,
        hint=f"Verify that run ID {resolved_run_id} exists and you have read access.",
        mutating=False,
    )
    try:
        payload = json.loads(art_res.stdout)
    except json.JSONDecodeError as exc:
        raise MozcInstallError(
            step="ci-artifacts",
            message=f"Failed to parse artifact list JSON: {exc}",
        ) from exc

    selected_artifact = select_ci_artifact(
        payload.get("artifacts", []),
        host_arch=host_arch,
        requested_artifact=artifact,
    )
    rt.log(f"[ci] Selected artifact: {selected_artifact}")

    download_dir = rt.repo_root / "tmp" / f"mac-install-{resolved_run_id}"
    if download_dir.exists():
        shutil.rmtree(download_dir)
    download_dir.mkdir(parents=True, exist_ok=True)

    try:
        rt.execute(
            [
                "gh",
                "run",
                "download",
                resolved_run_id,
                "-n",
                selected_artifact,
                "-D",
                str(download_dir),
            ],
            step="ci-download",
            cwd=rt.repo_root,
            capture=True,
            check=True,
            hint="Verify network connectivity and artifact availability.",
            mutating=True,
        )
        pkg_files = sorted(download_dir.rglob("*.pkg"))
        if len(pkg_files) != 1:
            raise MozcInstallError(
                step="ci-download",
                message=(
                    f"Expected exactly 1 .pkg file in artifact '{selected_artifact}', "
                    f"found {len(pkg_files)} under {download_dir}."
                ),
                hint="Inspect the CI artifact contents.",
            )
        return pkg_files[0], download_dir
    except Exception:
        if download_dir.exists():
            shutil.rmtree(download_dir)
        raise


def acquire_pkg_local_file(pkg_str: str) -> Path:
    pkg_path = Path(pkg_str).expanduser().resolve()
    if pkg_path.suffix.lower() != ".pkg":
        raise MozcInstallError(
            step="pkg-validate",
            message=f"Expected a .pkg file, got: {pkg_path}",
            hint="Provide a path to a macOS installer .pkg file.",
        )
    if not pkg_path.is_file():
        raise MozcInstallError(
            step="pkg-validate",
            message=f"Package file does not exist: {pkg_path}",
            hint="Verify the path passed to --pkg.",
        )
    return pkg_path


def verify_installation(
    rt: Runtime, *, host_arch: str, after_install: bool = False
) -> None:
    if rt.dry_run:
        uid = rt.geteuid()
        rt.log("[dry-run] Verify installed files: " + ", ".join(str(p) for p in SYSTEM_INSTALL_PATHS))
        for binary in VERIFY_BINARY_PATHS:
            rt.log(f"[dry-run] {rt.format_cmd(['lipo', '-archs', str(binary)])}")
        rt.log(
            f"[dry-run] {rt.format_cmd(['codesign', '--verify', '--deep', '--strict', str(MOZC_APP_PATH)])}"
        )
        rt.log(
            f"[dry-run] Read version from {MOZC_APP_PATH / 'Contents/Info.plist'}"
        )
        for label, _ in LAUNCH_AGENTS:
            rt.log(
                f"[dry-run] {rt.format_cmd(['launchctl', 'print', f'gui/{uid}/{label}'])}"
            )
        return

    failures: list[str] = []

    for path in SYSTEM_INSTALL_PATHS:
        if path.exists():
            rt.log(f"[ok] Exists: {path}")
        else:
            failures.append(f"Missing required path: {path}")

    for binary in VERIFY_BINARY_PATHS:
        if not binary.exists():
            failures.append(f"Missing binary: {binary}")
            continue
        lipo_res = rt.execute(
            ["lipo", "-archs", str(binary)],
            step="verify-arch",
            capture=True,
            check=False,
            mutating=False,
        )
        if lipo_res.returncode != 0:
            failures.append(
                f"lipo -archs failed for {binary}: {lipo_res.stderr.strip()}"
            )
            continue
        archs = lipo_res.stdout.strip().split()
        if host_arch in archs:
            rt.log(f"[ok] Archs for {binary.name}: {' '.join(archs)}")
        else:
            failures.append(
                f"Binary {binary} has archs {archs}, missing host arch '{host_arch}'"
            )

    if MOZC_APP_PATH.exists():
        cs_res = rt.execute(
            ["codesign", "--verify", "--deep", "--strict", str(MOZC_APP_PATH)],
            step="verify-codesign",
            capture=True,
            check=False,
            mutating=False,
        )
        if cs_res.returncode == 0:
            rt.log(f"[ok] Code signature verified: {MOZC_APP_PATH}")
        else:
            failures.append(
                f"codesign verification failed for {MOZC_APP_PATH}: "
                f"{cs_res.stderr.strip() or cs_res.stdout.strip()}"
            )

        info_plist_path = MOZC_APP_PATH / "Contents/Info.plist"
        if not info_plist_path.is_file():
            failures.append(f"Missing Info.plist: {info_plist_path}")
        else:
            try:
                with info_plist_path.open("rb") as fp:
                    plist = plistlib.load(fp)
            except Exception as exc:
                failures.append(f"Failed to read {info_plist_path}: {exc}")
            else:
                short_ver = plist.get("CFBundleShortVersionString")
                bundle_ver = plist.get("CFBundleVersion")
                if not short_ver and not bundle_ver:
                    failures.append(
                        f"Version keys missing in {info_plist_path}"
                    )
                else:
                    rt.log(
                        f"[ok] Mozc version: "
                        f"CFBundleShortVersionString={short_ver}, "
                        f"CFBundleVersion={bundle_ver}"
                    )

    uid = rt.geteuid()
    for label, _ in LAUNCH_AGENTS:
        target = f"gui/{uid}/{label}"
        lc_res = rt.execute(
            ["launchctl", "print", target],
            step="verify-launch-agents",
            capture=True,
            check=False,
            mutating=False,
        )
        if lc_res.returncode == 0:
            rt.log(f"[ok] LaunchAgent loaded: {target}")
        else:
            failures.append(
                f"LaunchAgent not loaded ({target}): "
                f"{lc_res.stderr.strip() or lc_res.stdout.strip()}"
            )

    if failures:
        raise MozcInstallError(
            step="verify",
            message="Installation verification failed:\n"
            + "\n".join(f"  - {item}" for item in failures),
            hint="Re-run `install --clean` or inspect the failing items above.",
        )

    rt.log("[ok] All Mozc installation checks passed.")
    if after_install:
        rt.log(
            "[info] Note: On first installation, or if Mozc does not appear "
            "in the menu bar immediately due to macOS InputMethodKit caching, "
            "please log out of macOS and log back in."
        )


def cmd_doctor(rt: Runtime, args: argparse.Namespace) -> int:
    mac_ver_str, host_arch = check_common_guards(rt)
    uid = rt.geteuid()

    checks: list[tuple[str, bool, str, Optional[str]]] = [
        ("macOS", True, f"macOS {mac_ver_str} ({host_arch})", None),
        ("user", True, f"non-root (uid={uid})", None),
    ]

    if args.mode in ("all", "build"):
        checks.extend(_check_build_prerequisites(rt))
    else:
        py_ver_str = ".".join(str(x) for x in rt.python_version)
        checks.append(
            ("python3 (>= 3.9)", True, f"Python {py_ver_str} ({rt.python_executable})", None)
        )

    if args.mode in ("all", "ci"):
        checks.extend(_check_ci_prerequisites(rt))

    has_failure = False
    hints: list[str] = []
    for name, ok, detail, hint in checks:
        status = "OK" if ok else "NG"
        rt.log(f"[{status}] {name}: {detail}")
        if not ok:
            has_failure = True
            if hint:
                hints.append(f"  - {name}: {hint}")

    if has_failure:
        rt.log("\nRemediation:")
        for line in hints:
            rt.log(line)
        return 1

    rt.log("\nAll diagnostic checks passed.")
    return 0


def cmd_verify(rt: Runtime) -> int:
    _, host_arch = check_common_guards(rt)
    verify_installation(rt, host_arch=host_arch, after_install=False)
    return 0


def cmd_uninstall(rt: Runtime, args: argparse.Namespace) -> int:
    check_common_guards(rt)
    rt.dry_run = args.dry_run
    rt.yes = args.yes

    stop_launch_agents(rt)
    terminate_mozc_processes(rt)
    remove_system_installation(rt)

    user_data_paths = find_user_data_paths(rt.home_dir)
    if not args.purge_user_data:
        rt.log("[info] User data was preserved (pass --purge-user-data to remove):")
        if user_data_paths:
            for path in user_data_paths:
                rt.log(f"  - {path}")
        else:
            rt.log(
                f"  - {rt.home_dir / 'Library/Application Support/Mozc'} (not present)\n"
                f"  - {rt.home_dir / 'Library/Logs/Mozc'} (not present)\n"
                f"  - {rt.home_dir / 'Library/Preferences/org.mozc.*'} (not present)"
            )
        return 0

    if not user_data_paths:
        rt.log("[skip] No Mozc user data found to purge.")
        return 0

    rt.log("[info] User data targeted for deletion:")
    for path in user_data_paths:
        rt.log(f"  - {path}")

    if rt.dry_run:
        for path in user_data_paths:
            rt.log(f"[dry-run] rm -rf {shlex.quote(str(path))}")
        return 0

    if not rt.yes:
        if not rt.confirm("Permanently delete the Mozc user data listed above?"):
            rt.log("[info] User data deletion cancelled; user data was preserved.")
            return 0

    for path in user_data_paths:
        _remove_path(path)
        rt.log(f"[ok] Removed user data: {path}")

    return 0


def cmd_install(rt: Runtime, args: argparse.Namespace) -> int:
    _, host_arch = check_common_guards(rt)
    rt.dry_run = args.dry_run
    rt.yes = args.yes

    cleanup_dir: Optional[Path] = None
    try:
        if args.from_ci:
            pkg_path, cleanup_dir = acquire_pkg_from_ci(
                rt,
                branch=args.branch,
                run_id=args.run_id,
                artifact=args.artifact,
                host_arch=host_arch,
            )
        elif args.pkg is not None:
            pkg_path = acquire_pkg_local_file(args.pkg)
        else:
            pkg_path = acquire_pkg_local_build(
                rt,
                arch_arg=args.arch or "host",
                rebuild_qt=args.rebuild_qt,
                host_arch=host_arch,
            )

        stop_launch_agents(rt)
        terminate_mozc_processes(rt)

        if args.clean:
            remove_system_installation(rt)

        remove_quarantine(rt, pkg_path)

        rt.execute(
            ["sudo", "installer", "-pkg", str(pkg_path), "-target", "/"],
            step="installer",
            hint="Check sudo privileges and macOS installer output.",
            mutating=True,
        )

        reload_launch_agents(rt)
        register_input_source(rt)
        verify_installation(rt, host_arch=host_arch, after_install=True)
    finally:
        if cleanup_dir is not None:
            if rt.dry_run:
                rt.log(f"[dry-run] rm -rf {shlex.quote(str(cleanup_dir))}")
            elif cleanup_dir.exists():
                shutil.rmtree(cleanup_dir)
                rt.log(f"[ok] Cleaned up temporary directory: {cleanup_dir}")

    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="mozc_install.py",
        description="Build, install, verify, diagnose, and uninstall Mozc on macOS.",
    )
    subparsers = parser.add_subparsers(dest="subcommand", required=True)

    install_p = subparsers.add_parser(
        "install",
        help="Acquire Mozc.pkg (local build, CI, or local file) and install it.",
    )
    source_group = install_p.add_mutually_exclusive_group()
    source_group.add_argument(
        "--from-ci",
        action="store_true",
        help="Download the latest successful .pkg artifact from GitHub Actions.",
    )
    source_group.add_argument(
        "--pkg",
        metavar="PATH",
        help="Install an existing local .pkg file.",
    )
    install_p.add_argument(
        "--arch",
        choices=("host", "arm64", "x86_64", "universal"),
        default=None,
        help="Target architecture for local build (default: host).",
    )
    install_p.add_argument(
        "--rebuild-qt",
        action="store_true",
        help="Force rebuilding Qt instead of reusing src/third_party/qt.",
    )
    install_p.add_argument(
        "--branch",
        metavar="BRANCH",
        help="Git branch for --from-ci (default: current Git branch).",
    )
    install_p.add_argument(
        "--run-id",
        metavar="ID",
        help="Specific GitHub Actions Run ID for --from-ci.",
    )
    install_p.add_argument(
        "--artifact",
        metavar="NAME",
        help="Explicit GitHub Actions artifact name for --from-ci.",
    )
    install_p.add_argument(
        "--clean",
        action="store_true",
        help="Uninstall existing system Mozc files before installing (preserves user data).",
    )
    install_p.add_argument(
        "--dry-run",
        action="store_true",
        help="Print planned commands and steps without modifying the system.",
    )
    install_p.add_argument(
        "-y",
        "--yes",
        action="store_true",
        help="Skip confirmation prompts.",
    )

    uninstall_p = subparsers.add_parser(
        "uninstall",
        help="Remove system Mozc files, LaunchAgents, and package receipt.",
    )
    uninstall_p.add_argument(
        "--purge-user-data",
        action="store_true",
        help="Also delete Mozc user data (Application Support, Logs, Preferences).",
    )
    uninstall_p.add_argument(
        "--dry-run",
        action="store_true",
        help="Print planned commands and steps without modifying the system.",
    )
    uninstall_p.add_argument(
        "-y",
        "--yes",
        action="store_true",
        help="Skip confirmation prompts.",
    )

    subparsers.add_parser(
        "verify",
        help="Verify installed Mozc files, architectures, signature, version, and LaunchAgents.",
    )

    doctor_p = subparsers.add_parser(
        "doctor",
        help="Diagnose macOS prerequisites for building or fetching CI artifacts.",
    )
    doctor_p.add_argument(
        "--mode",
        choices=("all", "build", "ci"),
        default="all",
        help="Diagnostic scope (default: all).",
    )

    return parser


def parse_and_validate_args(
    argv: Optional[Sequence[str]] = None,
) -> argparse.Namespace:
    parser = build_parser()
    args = parser.parse_args(argv)

    if args.subcommand == "install":
        is_local_build = not args.from_ci and args.pkg is None

        if not is_local_build:
            if args.arch is not None:
                parser.error("--arch can only be used with local build (without --from-ci or --pkg).")
            if args.rebuild_qt:
                parser.error("--rebuild-qt can only be used with local build (without --from-ci or --pkg).")

        if not args.from_ci:
            if args.branch is not None:
                parser.error("--branch requires --from-ci.")
            if args.run_id is not None:
                parser.error("--run-id requires --from-ci.")
            if args.artifact is not None:
                parser.error("--artifact requires --from-ci.")

        if args.from_ci and args.branch is not None and args.run_id is not None:
            parser.error("--branch cannot be combined with --run-id.")

        if args.run_id is not None and not args.run_id.isdigit():
            parser.error("--run-id must be a numeric GitHub Actions run ID.")

    return args


def main(
    argv: Optional[Sequence[str]] = None,
    runtime: Optional[Runtime] = None,
) -> int:
    args = parse_and_validate_args(argv)
    rt = runtime if runtime is not None else Runtime()

    try:
        if args.subcommand == "doctor":
            return cmd_doctor(rt, args)
        if args.subcommand == "verify":
            return cmd_verify(rt)
        if args.subcommand == "uninstall":
            return cmd_uninstall(rt, args)
        if args.subcommand == "install":
            return cmd_install(rt, args)
        raise MozcInstallError(
            step="cli",
            message=f"Unknown subcommand: {args.subcommand}",
        )
    except MozcInstallError as exc:
        print(exc.format_error(), file=rt.err)
        return exc.returncode if exc.returncode and exc.returncode > 0 else 1


if __name__ == "__main__":
    sys.exit(main())
