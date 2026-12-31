#!/usr/bin/env bash
# Unit tests for scripts/linux/mozc_install.sh (pure Bash, no Python dependency).

set -uo pipefail

SCRIPT_DIR="$(cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT_REAL="$(cd -P -- "${SCRIPT_DIR}/../.." && pwd)"
TARGET_SCRIPT="${SCRIPT_DIR}/mozc_install.sh"

# shellcheck source=scripts/linux/mozc_install.sh
source "$TARGET_SCRIPT"

# Preserve original rt_run_cmd so filesystem-level tests can run real file ops
# inside INSTALL_ROOT while mocking external/system tools.
eval "$(declare -f rt_run_cmd | sed '1s/^rt_run_cmd/real_rt_run_cmd/')"

# Ensure tests never touch files outside the repository.
TEST_TMP_BASE="${REPO_ROOT_REAL}/tmp"
mkdir -p "$TEST_TMP_BASE"
TEST_SANDBOX="$(mktemp -d "${TEST_TMP_BASE}/.mozc-linux-install-test.XXXXXX")"

cleanup_test_sandbox() {
  if [[ -n "${TEST_SANDBOX:-}" && -d "$TEST_SANDBOX" ]]; then
    rm -rf -- "$TEST_SANDBOX"
  fi
}
trap cleanup_test_sandbox EXIT

PASS_COUNT=0
FAIL_COUNT=0
CURRENT_TEST=""
TEST_FAILED=0

fail_assert() {
  printf '  FAIL [%s]: %s\n' "$CURRENT_TEST" "$1" >&2
  TEST_FAILED=1
}

assert_eq() {
  local expected="$1"
  local actual="$2"
  local label="${3:-expected '$expected', got '$actual'}"
  if [[ "$expected" != "$actual" ]]; then
    fail_assert "${label} (expected='${expected}', actual='${actual}')"
  fi
}

assert_ne() {
  local unexpected="$1"
  local actual="$2"
  local label="${3:-did not expect '$unexpected'}"
  if [[ "$unexpected" == "$actual" ]]; then
    fail_assert "${label} (got='${actual}')"
  fi
}

assert_contains() {
  local needle="$1"
  local haystack="$2"
  local label="${3:-expected output to contain '$needle'}"
  if [[ "$haystack" != *"$needle"* ]]; then
    fail_assert "${label}"
  fi
}

assert_not_contains() {
  local needle="$1"
  local haystack="$2"
  local label="${3:-expected output NOT to contain '$needle'}"
  if [[ "$haystack" == *"$needle"* ]]; then
    fail_assert "${label}"
  fi
}

assert_path_exists() {
  local p="$1"
  if [[ ! -e "$p" ]]; then
    fail_assert "expected path to exist: ${p}"
  fi
}

assert_path_not_exists() {
  local p="$1"
  if [[ -e "$p" ]]; then
    fail_assert "expected path NOT to exist: ${p}"
  fi
}

assert_file_content() {
  local p="$1"
  local expected="$2"
  if [[ ! -f "$p" ]]; then
    fail_assert "expected file to exist: ${p}"
    return
  fi
  local actual=""
  actual="$(<"$p")"
  if [[ "$actual" != "$expected" ]]; then
    fail_assert "file content mismatch for ${p} (expected='${expected}', actual='${actual}')"
  fi
}

assert_file_mode() {
  local p="$1"
  local expected_mode="$2"
  if [[ ! -e "$p" ]]; then
    fail_assert "expected file to exist for mode check: ${p}"
    return
  fi
  local actual_mode=""
  actual_mode="$(stat -c '%04a' "$p")"
  if [[ "$actual_mode" != "$expected_mode" ]]; then
    fail_assert "file mode mismatch for ${p} (expected='${expected_mode}', actual='${actual_mode}')"
  fi
}

# --- Mock runtime setup ---

setup_mock_runtime() {
  local case_dir="$1"
  init_runtime_defaults

  REPO_ROOT="${case_dir}/repo"
  HOME_DIR="${case_dir}/home"
  INSTALL_ROOT="${case_dir}/sysroot"
  STATE_DIR="/var/lib/mozc-custom-linux"
  PRIV_CMD="auto"

  mkdir -p "${REPO_ROOT}/src/unix/fcitx5/gnome_extension/mozc-floating-preedit@mozc-custom-linux" "${HOME_DIR}" "${INSTALL_ROOT}"
  printf '{"uuid":"mozc-floating-preedit@mozc-custom-linux"}\n' > "${REPO_ROOT}/src/unix/fcitx5/gnome_extension/mozc-floating-preedit@mozc-custom-linux/metadata.json"
  printf 'export default class Ext {}\n' > "${REPO_ROOT}/src/unix/fcitx5/gnome_extension/mozc-floating-preedit@mozc-custom-linux/extension.js"
  printf '.mozc-preedit-card {}\n' > "${REPO_ROOT}/src/unix/fcitx5/gnome_extension/mozc-floating-preedit@mozc-custom-linux/stylesheet.css"
  cat > "${REPO_ROOT}/src/version.bzl" <<'EOF'
MAJOR = 3
MINOR = 35
BUILD_OSS = 6354
BUILD = BUILD_OSS
REVISION = 100
EOF

  MOCK_PLATFORM_SYSTEM="Linux"
  MOCK_MACHINE="x86_64"
  MOCK_MULTIARCH="x86_64-linux-gnu"
  MOCK_UID="1000"
  MOCK_OS_RELEASE='PRETTY_NAME="Ubuntu 26.04.1 LTS"'
  MOCK_CONFIRM_RC=0
  MOCK_RESTART_CALLED=0
  MOCK_KILLED_PIDS=()
  MOCK_CMD_LOG=()
  MOCK_NOW_MS=0

  declare -gA MOCK_WHICH_MAP=()
  declare -gA MOCK_ENV_MAP=(
    ["XDG_SESSION_TYPE"]="wayland"
    ["XDG_CURRENT_DESKTOP"]="ubuntu:GNOME"
    ["WAYLAND_DISPLAY"]="wayland-0"
    ["DISPLAY"]=":0"
    ["GTK_IM_MODULE"]="fcitx"
    ["QT_IM_MODULE"]="fcitx"
    ["XMODIFIERS"]="@im=fcitx"
    ["XDG_CONFIG_HOME"]=""
    ["ANDROID_HOME"]=""
    ["ANDROID_SDK_ROOT"]=""
    ["ANDROID_NDK_HOME"]=""
  )

  MOCK_LDD_OUTPUT="	libc.so.6 => /lib/x86_64-linux-gnu/libc.so.6 (0x00007f0000000000)"
  MOCK_LDD_RC=0
  MOCK_NM_OUTPUT="000000000005d910 T fcitx_addon_factory_instance"
  MOCK_NM_RC=0
  MOCK_FCITX5_REMOTE_CHECK_RC=0
  MOCK_FCITX5_REMOTE_M_OUT="mozc"
  MOCK_FCITX5_REMOTE_M_RC=0
  MOCK_PS_OUTPUT=""
  MOCK_GH_AUTH_RC=0
  MOCK_PKG_CONFIG_MISSING=()
  MOCK_GIT_BRANCH="feat/test"

  rt_platform_system() { printf '%s\n' "$MOCK_PLATFORM_SYSTEM"; }
  rt_machine() { printf '%s\n' "$MOCK_MACHINE"; }
  rt_multiarch() { printf '%s\n' "$MOCK_MULTIARCH"; }
  rt_geteuid() { printf '%s\n' "$MOCK_UID"; }
  rt_read_os_release() { printf '%s\n' "$MOCK_OS_RELEASE"; }
  rt_env_var() {
    local k="$1"
    if [[ -n "${MOCK_ENV_MAP[$k]+x}" ]]; then
      printf '%s' "${MOCK_ENV_MAP[$k]}"
    else
      printf ''
    fi
  }
  rt_which() {
    local name="$1"
    if [[ -n "${MOCK_WHICH_MAP[$name]+x}" ]]; then
      local val="${MOCK_WHICH_MAP[$name]}"
      if [[ -z "$val" ]]; then
        return 1
      fi
      printf '%s\n' "$val"
      return 0
    fi
    printf '/usr/bin/%s\n' "$name"
    return 0
  }
  rt_kill_pid() {
    local pid="$1"
    local sig="$2"
    MOCK_KILLED_PIDS+=("${pid}:${sig}")
    return 0
  }
  rt_sleep() { return 0; }
  rt_now() { printf '0.0\n'; }
  rt_confirm() { return "$MOCK_CONFIRM_RC"; }
  rt_restart_fcitx5() {
    MOCK_RESTART_CALLED=$(( MOCK_RESTART_CALLED + 1 ))
    return 0
  }
  rt_run_cmd() {
    local cwd="$1"
    local capture="$2"
    shift 2
    local cmd_str="$*"
    MOCK_CMD_LOG+=("$cmd_str")
    CMD_RC=0
    CMD_STDOUT=""
    CMD_STDERR=""

    case "${1:-}" in
      mkdir|cp|install|mv|rm|sha256sum|stat|unzip)
        real_rt_run_cmd "$cwd" "$capture" "$@"
        return 0
        ;;
      git)
        if [[ "${2:-}" == "rev-parse" && "${3:-}" == "--abbrev-ref" ]]; then
          CMD_STDOUT="$MOCK_GIT_BRANCH"
          return 0
        fi
        ;;
      ldd)
        CMD_RC="$MOCK_LDD_RC"
        CMD_STDOUT="$MOCK_LDD_OUTPUT"
        return 0
        ;;
      nm)
        CMD_RC="$MOCK_NM_RC"
        CMD_STDOUT="$MOCK_NM_OUTPUT"
        return 0
        ;;
      fcitx5)
        if [[ "${2:-}" == "--version" ]]; then
          CMD_STDOUT="5.1.19"
          return 0
        fi
        ;;
      fcitx5-remote)
        if [[ "${2:-}" == "--check" ]]; then
          CMD_RC="$MOCK_FCITX5_REMOTE_CHECK_RC"
          return 0
        elif [[ "${2:-}" == "-m" ]]; then
          CMD_RC="$MOCK_FCITX5_REMOTE_M_RC"
          CMD_STDOUT="$MOCK_FCITX5_REMOTE_M_OUT"
          return 0
        fi
        ;;
      ps)
        CMD_RC=0
        CMD_STDOUT="$MOCK_PS_OUTPUT"
        return 0
        ;;
      dpkg-query)
        CMD_RC=0
        CMD_STDOUT="fcitx5-mozc=2.29.5160.102+dfsg-1.4ubuntu5"
        return 0
        ;;
      pkg-config)
        local sub="${2:-}"
        local mod="${3:-}"
        if [[ "$sub" == "--exists" ]]; then
          if (( ${#MOCK_PKG_CONFIG_MISSING[@]} > 0 )) && array_contains "$mod" "${MOCK_PKG_CONFIG_MISSING[@]}"; then
            CMD_RC=1
          else
            CMD_RC=0
          fi
          return 0
        elif [[ "$sub" == "--modversion" ]]; then
          CMD_RC=0
          CMD_STDOUT="1.0.0"
          return 0
        fi
        ;;
      gh)
        if [[ "${2:-}" == "auth" && "${3:-}" == "status" ]]; then
          CMD_RC="$MOCK_GH_AUTH_RC"
          if (( CMD_RC != 0 )); then
            CMD_STDERR="You are not logged into any GitHub hosts."
          fi
          return 0
        fi
        ;;
    esac
    return 0
  }
}

run_main_captured() {
  local out_file="${TEST_SANDBOX}/.out"
  local err_file="${TEST_SANDBOX}/.err"
  main "$@" >"$out_file" 2>"$err_file"
  RUN_RC=$?
  RUN_OUT="$(<"$out_file")"
  RUN_ERR="$(<"$err_file")"
  rm -f -- "$out_file" "$err_file"
}

run_test() {
  local fn="$1"
  CURRENT_TEST="$fn"
  TEST_FAILED=0
  local case_dir=""
  case_dir="$(mktemp -d "${TEST_SANDBOX}/case.XXXXXX")"
  setup_mock_runtime "$case_dir"
  "$fn" "$case_dir"
  rm -rf -- "$case_dir"
  if (( TEST_FAILED == 0 )); then
    PASS_COUNT=$(( PASS_COUNT + 1 ))
    printf '[PASS] %s\n' "$fn"
  else
    FAIL_COUNT=$(( FAIL_COUNT + 1 ))
    printf '[FAIL] %s\n' "$fn"
  fi
}

create_valid_fcitx5_fixture_dir() {
  local dir="$1"
  local tag="${2:-v1}"
  mkdir -p "$dir"
  printf 'server-%s\n' "$tag" > "${dir}/mozc_server"
  printf 'tool-%s\n' "$tag" > "${dir}/mozc_tool"
  printf 'so-%s\n' "$tag" > "${dir}/fcitx5-mozc.so"
  cat > "${dir}/mozc-addon.conf" <<EOF
[Addon]
Name=Mozc
Library=fcitx5-mozc
# ${tag}
EOF
  cat > "${dir}/mozc.conf" <<EOF
[InputMethod]
Name=Mozc
Addon=mozc
# ${tag}
EOF
}

# ==============================================================================
# 1. Argument parsing tests
# ==============================================================================

test_args_install_defaults() {
  parse_and_validate_args install
  assert_eq "0" "$?"
  assert_eq "install" "$PARSED_SUBCOMMAND"
  assert_eq "fcitx5" "$OPT_TARGET"
  assert_eq "0" "$OPT_FROM_CI"
  assert_eq "" "$OPT_ARCHIVE"
  assert_eq "0" "$OPT_NO_SFRAME"
  assert_eq "0" "$OPT_NO_RESTART"
  assert_eq "0" "$OPT_DRY_RUN"
  assert_eq "0" "$OPT_YES"
}

test_args_exclusive_and_invalid_combinations() {
  parse_and_validate_args install --from-ci --archive /tmp/a.zip 2>/dev/null
  assert_ne "0" "$?" "--from-ci and --archive should be mutually exclusive"

  parse_and_validate_args install --from-ci --no-sframe 2>/dev/null
  assert_ne "0" "$?" "--no-sframe rejected with --from-ci"

  parse_and_validate_args install --archive /tmp/a.zip --no-sframe 2>/dev/null
  assert_ne "0" "$?" "--no-sframe rejected with --archive"

  parse_and_validate_args install --branch main 2>/dev/null
  assert_ne "0" "$?" "--branch requires --from-ci"

  parse_and_validate_args install --run-id 12345 2>/dev/null
  assert_ne "0" "$?" "--run-id requires --from-ci"

  parse_and_validate_args install --artifact mozc.zip 2>/dev/null
  assert_ne "0" "$?" "--artifact requires --from-ci"

  parse_and_validate_args install --from-ci --branch main --run-id 12345 2>/dev/null
  assert_ne "0" "$?" "--branch and --run-id mutually exclusive"

  parse_and_validate_args install --from-ci --run-id abc123 2>/dev/null
  assert_ne "0" "$?" "non-numeric --run-id rejected"

  parse_and_validate_args install --target invalid 2>/dev/null
  assert_ne "0" "$?" "invalid --target rejected"

  parse_and_validate_args doctor --mode invalid 2>/dev/null
  assert_ne "0" "$?" "invalid --mode rejected"

  parse_and_validate_args install --unknown-flag 2>/dev/null
  assert_ne "0" "$?" "unknown option rejected"

  parse_and_validate_args 2>/dev/null
  assert_ne "0" "$?" "missing subcommand rejected"
}

test_args_equals_form_and_flags() {
  parse_and_validate_args install --target=package --from-ci --run-id=98765 \
    --artifact=mozc.zip,fcitx5-mozc --artifact extra --no-restart --dry-run -y
  assert_eq "0" "$?"
  assert_eq "package" "$OPT_TARGET"
  assert_eq "1" "$OPT_FROM_CI"
  assert_eq "98765" "$OPT_RUN_ID"
  assert_eq "3" "${#OPT_ARTIFACTS[@]}"
  assert_eq "mozc.zip" "${OPT_ARTIFACTS[0]}"
  assert_eq "fcitx5-mozc" "${OPT_ARTIFACTS[1]}"
  assert_eq "extra" "${OPT_ARTIFACTS[2]}"
  assert_eq "1" "$OPT_NO_RESTART"
  assert_eq "1" "$OPT_DRY_RUN"
  assert_eq "1" "$OPT_YES"

  run_main_captured --help
  assert_eq "0" "$RUN_RC"
  assert_contains "Usage: mozc_install.sh" "$RUN_OUT"

  run_main_captured install --help
  assert_eq "0" "$RUN_RC"
  assert_contains "--no-sframe" "$RUN_OUT"
}

# ==============================================================================
# 2. Common guard tests
# ==============================================================================

test_guard_rejects_non_linux() {
  MOCK_PLATFORM_SYSTEM="Darwin"
  run_main_captured doctor
  assert_ne "0" "$RUN_RC"
  assert_contains "Linux is required" "$RUN_ERR"
}

test_guard_rejects_root() {
  MOCK_UID="0"
  run_main_captured doctor
  assert_ne "0" "$RUN_RC"
  assert_contains "Running directly as root" "$RUN_ERR"
}

# ==============================================================================
# 3. Local build command construction & ANDROID_* clearing tests
# ==============================================================================

test_local_build_dry_run_default_fcitx5_and_android_clear() {
  run_main_captured install --dry-run
  assert_eq "0" "$RUN_RC"
  assert_contains "env -u ANDROID_HOME -u ANDROID_SDK_ROOT -u ANDROID_NDK_HOME bazelisk build --repo_env=ANDROID_HOME= --repo_env=ANDROID_SDK_ROOT= --repo_env=ANDROID_NDK_HOME= //server:mozc_server //gui/tool:mozc_tool //unix/fcitx5:fcitx5-mozc.so --config release_build" "$RUN_OUT"
  assert_not_contains "--config no_sframe" "$RUN_OUT"
}

test_local_build_dry_run_ibus_package_and_no_sframe() {
  run_main_captured install --target ibus --no-sframe --dry-run
  assert_eq "0" "$RUN_RC"
  assert_contains "//renderer/qt:mozc_renderer //unix/ibus:ibus_mozc //unix/ibus:gen_mozc_xml --config release_build --config no_sframe" "$RUN_OUT"

  run_main_captured install --target package --dry-run
  assert_eq "0" "$RUN_RC"
  assert_contains "package //unix/fcitx5:fcitx5-mozc.so --config release_build" "$RUN_OUT"
}

# ==============================================================================
# 4. CI download & temporary directory cleanup tests
# ==============================================================================

test_ci_dry_run_commands_and_cleanup_plan() {
  run_main_captured install --from-ci --dry-run
  assert_eq "0" "$RUN_RC"
  assert_contains "gh run list --workflow linux.yaml --branch feat/test --status success --limit 1" "$RUN_OUT"
  assert_contains "gh api 'repos/{owner}/{repo}/actions/runs/<run_id>/artifacts?per_page=100'" "$RUN_OUT"
  assert_contains "gh run download '<run_id>' -n mozc.zip" "$RUN_OUT"
  assert_contains "gh run download '<run_id>' -n fcitx5-mozc" "$RUN_OUT"
  assert_contains "rm -rf" "$RUN_OUT"
  assert_contains "tmp/linux-install-<run_id>" "$RUN_OUT"
}

test_ci_no_successful_run_shows_workflow_hint() {
  rt_run_cmd() {
    local cwd="$1"
    local capture="$2"
    shift 2
    CMD_RC=0
    CMD_STDOUT=""
    CMD_STDERR=""
    if [[ "${1:-}" == "git" ]]; then
      CMD_STDOUT="feat/my-branch"
    elif [[ "${1:-}" == "gh" && "${2:-}" == "run" && "${3:-}" == "list" ]]; then
      CMD_STDOUT=""
    fi
    return 0
  }

  run_main_captured install --from-ci --yes
  assert_ne "0" "$RUN_RC"
  assert_contains "gh workflow run linux.yaml --ref feat/my-branch" "$RUN_ERR"
}

test_ci_download_failure_cleans_temp_dir() {
  local expected_dir="${REPO_ROOT}/tmp/linux-install-55555"

  rt_run_cmd() {
    local cwd="$1"
    local capture="$2"
    shift 2
    CMD_RC=0
    CMD_STDOUT=""
    CMD_STDERR=""
    if [[ "${1:-}" == "gh" && "${2:-}" == "api" ]]; then
      CMD_STDOUT=$'mozc.zip\nfcitx5-mozc'
    elif [[ "${1:-}" == "gh" && "${2:-}" == "run" && "${3:-}" == "download" ]]; then
      CMD_RC=1
      CMD_STDERR="network error during download"
    fi
    return 0
  }

  run_main_captured install --from-ci --run-id 55555 --yes
  assert_ne "0" "$RUN_RC"
  assert_path_not_exists "$expected_dir"
}

test_ci_explicit_artifact_missing_errors() {
  rt_run_cmd() {
    local cwd="$1"
    local capture="$2"
    shift 2
    CMD_RC=0
    CMD_STDOUT=""
    CMD_STDERR=""
    if [[ "${1:-}" == "gh" && "${2:-}" == "api" ]]; then
      CMD_STDOUT=$'mozc.zip\nfcitx5-mozc'
    fi
    return 0
  }

  run_main_captured install --from-ci --run-id 77777 --artifact nonexistent-art --yes
  assert_ne "0" "$RUN_RC"
  assert_contains "nonexistent-art" "$RUN_ERR"
  assert_contains "mozc.zip, fcitx5-mozc" "$RUN_ERR"
}

# ==============================================================================
# 5. Archive installation tests
# ==============================================================================

test_archive_zip_ignores_tmp_and_cleans_temp_dir() {
  local case_dir="$1"
  local zip_src="${case_dir}/zip_src"
  local zip_path="${case_dir}/mozc.zip"

  mkdir -p \
    "${zip_src}/usr/lib/mozc" \
    "${zip_src}/usr/lib/ibus-mozc" \
    "${zip_src}/usr/share/ibus/component" \
    "${zip_src}/usr/share/icons/mozc" \
    "${zip_src}/tmp"

  printf 'zip-server\n' > "${zip_src}/usr/lib/mozc/mozc_server"
  printf 'zip-tool\n' > "${zip_src}/usr/lib/mozc/mozc_tool"
  printf 'zip-renderer\n' > "${zip_src}/usr/lib/mozc/mozc_renderer"
  printf 'zip-ibus\n' > "${zip_src}/usr/lib/ibus-mozc/ibus-engine-mozc"
  printf '<component>mozc</component>\n' > "${zip_src}/usr/share/ibus/component/mozc.xml"
  printf 'icon-data\n' > "${zip_src}/usr/share/icons/mozc/mozc.png"
  printf 'should-be-ignored\n' > "${zip_src}/tmp/icons.zip"

  (cd "$zip_src" && zip -q -r "$zip_path" .)

  run_main_captured install --archive "$zip_path" --yes --no-restart
  assert_eq "0" "$RUN_RC" "zip archive install should succeed (err: ${RUN_ERR})"

  assert_file_content "${INSTALL_ROOT}/usr/lib/mozc/mozc_server" "zip-server"
  assert_file_mode "${INSTALL_ROOT}/usr/lib/mozc/mozc_server" "0755"
  assert_file_content "${INSTALL_ROOT}/usr/share/ibus/component/mozc.xml" "<component>mozc</component>"
  assert_file_mode "${INSTALL_ROOT}/usr/share/ibus/component/mozc.xml" "0644"
  assert_file_content "${INSTALL_ROOT}/usr/share/icons/mozc/mozc.png" "icon-data"
  assert_path_not_exists "${INSTALL_ROOT}/tmp/icons.zip"

  # Ensure no temp extraction directory remains
  local leftover=""
  leftover="$(find "${REPO_ROOT}/tmp" -maxdepth 1 -name 'linux-install-archive-*' 2>/dev/null || true)"
  assert_eq "" "$leftover" "temporary extraction directory should be cleaned up"
}

test_archive_directory_flat_and_bazel_layout() {
  local case_dir="$1"
  local flat_dir="${case_dir}/flat_archive"
  create_valid_fcitx5_fixture_dir "$flat_dir" "flat"

  run_main_captured install --archive "$flat_dir" --yes --no-restart
  assert_eq "0" "$RUN_RC" "flat dir install should succeed (err: ${RUN_ERR})"

  assert_file_content "${INSTALL_ROOT}/usr/lib/mozc/mozc_server" "server-flat"
  assert_file_content "${INSTALL_ROOT}/usr/lib/mozc/mozc_tool" "tool-flat"
  assert_file_content "${INSTALL_ROOT}/usr/lib/x86_64-linux-gnu/fcitx5/fcitx5-mozc.so" "so-flat"
  assert_file_mode "${INSTALL_ROOT}/usr/lib/x86_64-linux-gnu/fcitx5/fcitx5-mozc.so" "0644"
  assert_contains "Library=fcitx5-mozc" "$(<"${INSTALL_ROOT}/usr/share/fcitx5/addon/mozc.conf")"
  assert_contains "Addon=mozc" "$(<"${INSTALL_ROOT}/usr/share/fcitx5/inputmethod/mozc.conf")"

  # Also test bazel-bin style nested layout
  local bazel_dir="${case_dir}/bazel_archive"
  mkdir -p "${bazel_dir}/bazel-bin/server" "${bazel_dir}/bazel-bin/gui/tool" "${bazel_dir}/bazel-bin/unix/fcitx5" "${bazel_dir}/unix/fcitx5"
  printf 'server-bzl\n' > "${bazel_dir}/bazel-bin/server/mozc_server"
  printf 'tool-bzl\n' > "${bazel_dir}/bazel-bin/gui/tool/mozc_tool"
  printf 'so-bzl\n' > "${bazel_dir}/bazel-bin/unix/fcitx5/fcitx5-mozc.so"
  printf '[Addon]\nLibrary=fcitx5-mozc\n' > "${bazel_dir}/unix/fcitx5/mozc-addon.conf"
  printf '[InputMethod]\nAddon=mozc\n' > "${bazel_dir}/unix/fcitx5/mozc.conf"

  run_main_captured install --archive "$bazel_dir" --yes --no-restart
  assert_eq "0" "$RUN_RC" "bazel-bin layout install should succeed (err: ${RUN_ERR})"
  assert_file_content "${INSTALL_ROOT}/usr/lib/mozc/mozc_server" "server-bzl"
  assert_file_content "${INSTALL_ROOT}/usr/lib/x86_64-linux-gnu/fcitx5/fcitx5-mozc.so" "so-bzl"
}

test_archive_nonexistent_and_empty_dir_errors() {
  local case_dir="$1"
  run_main_captured install --archive "${case_dir}/does-not-exist" --yes --no-restart
  assert_ne "0" "$RUN_RC"
  assert_contains "does not exist" "$RUN_ERR"

  local empty_dir="${case_dir}/empty_dir"
  mkdir -p "$empty_dir"
  run_main_captured install --archive "$empty_dir" --yes --no-restart
  assert_ne "0" "$RUN_RC"
  assert_contains "No installable Mozc files found" "$RUN_ERR"
}

# ==============================================================================
# 6. Backup, idempotency, restore, uninstall, and user data protection tests
# ==============================================================================

test_backup_idempotency_and_uninstall_restore() {
  local case_dir="$1"

  # Pre-populate original system files (but leave mozc_tool absent to test existed=0)
  mkdir -p "${INSTALL_ROOT}/usr/lib/mozc" "${INSTALL_ROOT}/usr/lib/x86_64-linux-gnu/fcitx5" \
    "${INSTALL_ROOT}/usr/share/fcitx5/addon" "${INSTALL_ROOT}/usr/share/fcitx5/inputmethod"
  printf 'orig-server\n' > "${INSTALL_ROOT}/usr/lib/mozc/mozc_server"
  chmod 0755 "${INSTALL_ROOT}/usr/lib/mozc/mozc_server"
  printf 'orig-so\n' > "${INSTALL_ROOT}/usr/lib/x86_64-linux-gnu/fcitx5/fcitx5-mozc.so"
  chmod 0644 "${INSTALL_ROOT}/usr/lib/x86_64-linux-gnu/fcitx5/fcitx5-mozc.so"
  printf '[Addon]\nLibrary=fcitx5-mozc\n# orig\n' > "${INSTALL_ROOT}/usr/share/fcitx5/addon/mozc.conf"
  printf '[InputMethod]\nAddon=mozc\n# orig\n' > "${INSTALL_ROOT}/usr/share/fcitx5/inputmethod/mozc.conf"

  local arch_v1="${case_dir}/arch_v1"
  local arch_v2="${case_dir}/arch_v2"
  create_valid_fcitx5_fixture_dir "$arch_v1" "v1"
  create_valid_fcitx5_fixture_dir "$arch_v2" "v2"

  # 1st install
  run_main_captured install --archive "$arch_v1" --yes --no-restart
  assert_eq "0" "$RUN_RC" "1st install should succeed (err: ${RUN_ERR})"

  local state_dir="${INSTALL_ROOT}/var/lib/mozc-custom-linux"
  assert_path_exists "${state_dir}/manifest.tsv"
  assert_path_exists "${state_dir}/metadata.env"
  assert_path_exists "${HOME_DIR}/.local/share/gnome-shell/extensions/mozc-floating-preedit@mozc-custom-linux/extension.js"
  assert_path_exists "${HOME_DIR}/.local/share/gnome-shell/extensions/mozc-floating-preedit@mozc-custom-linux/metadata.json"
  assert_path_exists "${HOME_DIR}/.local/share/gnome-shell/extensions/mozc-floating-preedit@mozc-custom-linux/stylesheet.css"
  assert_file_content "${state_dir}/backup/usr/lib/mozc/mozc_server" "orig-server"
  assert_file_content "${INSTALL_ROOT}/usr/lib/mozc/mozc_server" "server-v1"
  assert_file_content "${INSTALL_ROOT}/usr/lib/mozc/mozc_tool" "tool-v1"
  assert_contains $'/usr/lib/mozc/mozc_tool\t0755\t0\t' "$(<"${state_dir}/manifest.tsv")"
  assert_contains $'/usr/lib/mozc/mozc_server\t0755\t1\t' "$(<"${state_dir}/manifest.tsv")"

  # 2nd install: backup MUST preserve original, NOT v1!
  run_main_captured install --archive "$arch_v2" --yes --no-restart
  assert_eq "0" "$RUN_RC" "2nd install should succeed (err: ${RUN_ERR})"

  assert_file_content "${state_dir}/backup/usr/lib/mozc/mozc_server" "orig-server"
  assert_file_content "${INSTALL_ROOT}/usr/lib/mozc/mozc_server" "server-v2"
  assert_contains $'/usr/lib/mozc/mozc_tool\t0755\t0\t' "$(<"${state_dir}/manifest.tsv")"

  # Uninstall: restores original files, removes newly created mozc_tool, removes state_dir
  run_main_captured uninstall --yes --no-restart
  assert_eq "0" "$RUN_RC" "uninstall should succeed (err: ${RUN_ERR})"

  assert_file_content "${INSTALL_ROOT}/usr/lib/mozc/mozc_server" "orig-server"
  assert_file_content "${INSTALL_ROOT}/usr/lib/x86_64-linux-gnu/fcitx5/fcitx5-mozc.so" "orig-so"
  assert_path_not_exists "${INSTALL_ROOT}/usr/lib/mozc/mozc_tool"
  assert_path_not_exists "$state_dir"
  assert_path_not_exists "${HOME_DIR}/.local/share/gnome-shell/extensions/mozc-floating-preedit@mozc-custom-linux"
}

test_uninstall_user_data_preservation_and_purge() {
  local case_dir="$1"
  mkdir -p "${HOME_DIR}/.config/mozc" "${HOME_DIR}/.mozc"
  printf 'dict\n' > "${HOME_DIR}/.config/mozc/user_dictionary.db"
  printf 'legacy\n' > "${HOME_DIR}/.mozc/config1.db"

  # Default uninstall preserves user data
  run_main_captured uninstall --no-restart
  assert_eq "0" "$RUN_RC"
  assert_path_exists "${HOME_DIR}/.config/mozc/user_dictionary.db"
  assert_path_exists "${HOME_DIR}/.mozc/config1.db"
  assert_contains "User data was preserved" "$RUN_OUT"

  # --purge-user-data --dry-run only prints rm -rf and keeps files
  run_main_captured uninstall --purge-user-data --dry-run --no-restart
  assert_eq "0" "$RUN_RC"
  assert_contains "[dry-run] rm -rf" "$RUN_OUT"
  assert_path_exists "${HOME_DIR}/.config/mozc/user_dictionary.db"
  assert_path_exists "${HOME_DIR}/.mozc/config1.db"

  # Non-TTY confirmation fails with non-zero and preserves user data
  MOCK_CONFIRM_RC=2
  run_main_captured uninstall --purge-user-data --no-restart
  assert_ne "0" "$RUN_RC"
  assert_path_exists "${HOME_DIR}/.config/mozc/user_dictionary.db"

  # User cancels confirmation (rc=1): returns 0 and preserves user data
  MOCK_CONFIRM_RC=1
  run_main_captured uninstall --purge-user-data --no-restart
  assert_eq "0" "$RUN_RC"
  assert_contains "cancelled" "$RUN_OUT"
  assert_path_exists "${HOME_DIR}/.config/mozc/user_dictionary.db"

  # --purge-user-data --yes deletes user data
  run_main_captured uninstall --purge-user-data --yes --no-restart
  assert_eq "0" "$RUN_RC"
  assert_path_not_exists "${HOME_DIR}/.config/mozc"
  assert_path_not_exists "${HOME_DIR}/.mozc"
}

test_uninstall_without_manifest_does_not_modify_system() {
  mkdir -p "${INSTALL_ROOT}/usr/lib/mozc"
  printf 'apt-managed-server\n' > "${INSTALL_ROOT}/usr/lib/mozc/mozc_server"

  run_main_captured uninstall --yes --no-restart
  assert_eq "0" "$RUN_RC"
  assert_contains "No custom Mozc installation manifest found" "$RUN_OUT"
  assert_file_content "${INSTALL_ROOT}/usr/lib/mozc/mozc_server" "apt-managed-server"
}

# ==============================================================================
# 7. Process stop & --no-restart tests
# ==============================================================================

test_process_stop_and_fcitx5_restart() {
  local case_dir="$1"
  local arch_dir="${case_dir}/arch"
  local kill_log="${case_dir}/killed.log"
  create_valid_fcitx5_fixture_dir "$arch_dir" "proc"

  : > "$kill_log"
  rt_kill_pid() {
    printf '%s:%s\n' "$1" "$2" >> "$kill_log"
    return 0
  }

  local ps_calls=0
  local base_rt_run_cmd=""
  base_rt_run_cmd="$(declare -f rt_run_cmd)"
  eval "${base_rt_run_cmd/rt_run_cmd/prev_rt_run_cmd}"
  rt_run_cmd() {
    if [[ "${3:-}" == "ps" ]]; then
      ps_calls=$(( ps_calls + 1 ))
      CMD_RC=0
      CMD_STDERR=""
      if (( ps_calls == 1 )); then
        CMD_STDOUT=$'  4242 mozc_server\n  9999 bash'
      else
        CMD_STDOUT=$'  9999 bash'
      fi
      return 0
    fi
    prev_rt_run_cmd "$@"
  }

  # Normal install with GUI env vars should send SIGTERM and restart Fcitx5
  run_main_captured install --archive "$arch_dir" --yes
  assert_eq "0" "$RUN_RC" "install should succeed (err: ${RUN_ERR})"
  assert_file_content "$kill_log" "4242:TERM"
  assert_eq "1" "$MOCK_RESTART_CALLED" "should restart Fcitx5 in GUI session"

  # If Fcitx5 immediately respawns mozc_server with a NEW pid after the old pid exits,
  # terminate_mozc_processes must succeed (since the new binary is already deployed).
  : > "$kill_log"
  MOCK_RESTART_CALLED=0
  ps_calls=0
  rt_run_cmd() {
    if [[ "${3:-}" == "ps" ]]; then
      ps_calls=$(( ps_calls + 1 ))
      CMD_RC=0
      CMD_STDERR=""
      if (( ps_calls == 1 )); then
        CMD_STDOUT=$'  4242 mozc_server\n  9999 bash'
      else
        CMD_STDOUT=$'  7777 mozc_server\n  9999 bash'
      fi
      return 0
    fi
    prev_rt_run_cmd "$@"
  }
  run_main_captured install --archive "$arch_dir" --yes
  assert_eq "0" "$RUN_RC" "install should succeed when Fcitx5 respawns a new mozc_server PID (err: ${RUN_ERR})"
  assert_file_content "$kill_log" "4242:TERM"
  assert_contains "Previous Mozc processes terminated" "$RUN_OUT"
  assert_eq "1" "$MOCK_RESTART_CALLED" "should still restart Fcitx5 after respawn"

  # If the original PID refuses to exit, terminate_mozc_processes must time out and report it.
  local fake_now=100
  rt_now() { printf '%s\n' "$fake_now"; }
  rt_sleep() { fake_now=$(( fake_now + 3 )); }
  rt_run_cmd() {
    if [[ "${3:-}" == "ps" ]]; then
      CMD_RC=0
      CMD_STDERR=""
      CMD_STDOUT=$'  4242 mozc_server\n  9999 bash'
      return 0
    fi
    prev_rt_run_cmd "$@"
  }
  run_main_captured install --archive "$arch_dir" --yes
  assert_ne "0" "$RUN_RC" "install should time out if original PID never exits"
  assert_contains "mozc_server(pid=4242)" "$RUN_ERR"

  # With --no-restart: neither rt_kill_pid nor rt_restart_fcitx5 should be called
  : > "$kill_log"
  MOCK_RESTART_CALLED=0
  ps_calls=0
  run_main_captured install --archive "$arch_dir" --yes --no-restart
  assert_eq "0" "$RUN_RC"
  assert_file_content "$kill_log" ""
  assert_eq "0" "$MOCK_RESTART_CALLED" "--no-restart must not restart Fcitx5"
}

test_install_confirmation_non_tty_and_cancel() {
  local case_dir="$1"
  local arch_dir="${case_dir}/arch"
  create_valid_fcitx5_fixture_dir "$arch_dir" "confirm"

  # Non-TTY without --yes fails
  MOCK_CONFIRM_RC=2
  run_main_captured install --archive "$arch_dir" --no-restart
  assert_ne "0" "$RUN_RC"
  assert_path_not_exists "${INSTALL_ROOT}/usr/lib/mozc/mozc_server"

  # Cancelled by user returns 0 and makes no changes
  MOCK_CONFIRM_RC=1
  run_main_captured install --archive "$arch_dir" --no-restart
  assert_eq "0" "$RUN_RC"
  assert_contains "cancelled" "$RUN_OUT"
  assert_path_not_exists "${INSTALL_ROOT}/usr/lib/mozc/mozc_server"
}

# ==============================================================================
# 8. doctor & verify tests
# ==============================================================================

test_doctor_all_ok_and_missing_remediation() {
  run_main_captured doctor --mode all
  assert_eq "0" "$RUN_RC" "doctor --mode all should pass (out: ${RUN_OUT})"
  assert_contains "All diagnostic checks passed." "$RUN_OUT"

  run_main_captured doctor --mode build
  assert_eq "0" "$RUN_RC"

  run_main_captured doctor --mode ci
  assert_eq "0" "$RUN_RC"

  # Unset IM env vars & set ANDROID_HOME should be WARN/INFO (not fatal)
  MOCK_ENV_MAP["GTK_IM_MODULE"]=""
  MOCK_ENV_MAP["ANDROID_HOME"]="/opt/android-sdk"
  run_main_captured doctor --mode all
  assert_eq "0" "$RUN_RC" "WARN and INFO should not cause doctor to fail"
  assert_contains "[WARN] IM env vars" "$RUN_OUT"
  assert_contains "[INFO] Android env vars" "$RUN_OUT"
  MOCK_ENV_MAP["GTK_IM_MODULE"]="fcitx"
  MOCK_ENV_MAP["ANDROID_HOME"]=""

  # Older gh CLI without --active flag should fall back to `gh auth status`
  local base_rt_run_cmd=""
  base_rt_run_cmd="$(declare -f rt_run_cmd)"
  eval "${base_rt_run_cmd/rt_run_cmd/prev_doctor_rt_run_cmd}"
  rt_run_cmd() {
    if [[ "${3:-}" == "gh" && "${4:-}" == "auth" && "${5:-}" == "status" ]]; then
      if [[ "${6:-}" == "--active" ]]; then
        CMD_RC=1
        CMD_STDOUT=""
        CMD_STDERR="unknown flag: --active"
        return 0
      fi
      CMD_RC=0
      CMD_STDOUT="Logged in"
      CMD_STDERR=""
      return 0
    fi
    prev_doctor_rt_run_cmd "$@"
  }
  run_main_captured doctor --mode ci
  assert_eq "0" "$RUN_RC" "doctor should fall back to plain gh auth status when --active is unsupported (out: ${RUN_OUT})"
  assert_contains "[OK] gh auth: authenticated" "$RUN_OUT"
  eval "${base_rt_run_cmd}"

  # Missing pkg-config module and gh unauthenticated -> exit 1 with Remediation
  MOCK_PKG_CONFIG_MISSING=("Fcitx5Core" "Qt6Widgets")
  MOCK_GH_AUTH_RC=1
  run_main_captured doctor --mode all
  assert_eq "1" "$RUN_RC"
  assert_contains "[NG] Fcitx5 dev (pkg-config)" "$RUN_OUT"
  assert_contains "[NG] Qt6 dev (pkg-config)" "$RUN_OUT"
  assert_contains "[NG] gh auth" "$RUN_OUT"
  assert_contains "Remediation:" "$RUN_OUT"
  assert_contains "sudo apt-get install -y" "$RUN_OUT"
  assert_contains "gh auth login" "$RUN_OUT"
}

test_verify_success_and_failure_cases() {
  local case_dir="$1"
  local arch_dir="${case_dir}/arch"
  create_valid_fcitx5_fixture_dir "$arch_dir" "ver"

  # Install fixture so manifest, metadata, files, and permissions are valid
  run_main_captured install --archive "$arch_dir" --yes --no-restart
  assert_eq "0" "$RUN_RC"

  # Healthy verify
  run_main_captured verify
  assert_eq "0" "$RUN_RC" "verify should pass on valid installation (err: ${RUN_ERR})"
  assert_contains "[ok] All Mozc Linux installation checks passed." "$RUN_OUT"
  assert_contains "[ok] Fcitx5 recognizes input method: mozc" "$RUN_OUT"

  # Headless / D-Bus unavailable fcitx5-remote --check failure should warn, not fail
  MOCK_FCITX5_REMOTE_CHECK_RC=134
  run_main_captured verify
  assert_eq "0" "$RUN_RC" "verify should pass with warning when D-Bus is unavailable"
  assert_contains "[warn] Skipping live Fcitx5 IM check" "$RUN_OUT"
  MOCK_FCITX5_REMOTE_CHECK_RC=0

  # External overwrite triggers SHA-256 mismatch warning (not fatal if binary still valid)
  printf 'apt-overwritten-tool\n' > "${INSTALL_ROOT}/usr/lib/mozc/mozc_tool"
  chmod 0755 "${INSTALL_ROOT}/usr/lib/mozc/mozc_tool"
  run_main_captured verify
  assert_eq "0" "$RUN_RC"
  assert_contains "[WARN] SHA-256 mismatch for /usr/lib/mozc/mozc_tool" "$RUN_OUT"

  # Failure case 1: ldd reports 'not found'
  MOCK_LDD_OUTPUT="	libmissing.so.1 => not found"
  run_main_captured verify
  assert_ne "0" "$RUN_RC"
  assert_contains "Unresolved shared library" "$RUN_ERR"
  MOCK_LDD_OUTPUT="	libc.so.6 => /lib/x86_64-linux-gnu/libc.so.6 (0x00007f0000000000)"

  # Failure case 2: fcitx5-remote -m mozc mismatch
  MOCK_FCITX5_REMOTE_M_OUT="keyboard-us"
  run_main_captured verify
  assert_ne "0" "$RUN_RC"
  assert_contains "fcitx5-remote -m mozc did not return 'mozc'" "$RUN_ERR"
  MOCK_FCITX5_REMOTE_M_OUT="mozc"

  # Failure case 3: corrupted addon/mozc.conf
  printf '[Addon]\nName=Mozc\nLibrary=wrong-lib\n' > "${INSTALL_ROOT}/usr/share/fcitx5/addon/mozc.conf"
  run_main_captured verify
  assert_ne "0" "$RUN_RC"
  assert_contains "missing 'Library=fcitx5-mozc'" "$RUN_ERR"
  printf '[Addon]\nName=Mozc\nLibrary=fcitx5-mozc\n' > "${INSTALL_ROOT}/usr/share/fcitx5/addon/mozc.conf"

  # Failure case 4: missing required binary
  rm -f "${INSTALL_ROOT}/usr/lib/mozc/mozc_server"
  run_main_captured verify
  assert_ne "0" "$RUN_RC"
  assert_contains "Missing required binary: /usr/lib/mozc/mozc_server" "$RUN_ERR"
}

# --- Test runner ---

main_tests() {
  run_test test_args_install_defaults
  run_test test_args_exclusive_and_invalid_combinations
  run_test test_args_equals_form_and_flags
  run_test test_guard_rejects_non_linux
  run_test test_guard_rejects_root
  run_test test_local_build_dry_run_default_fcitx5_and_android_clear
  run_test test_local_build_dry_run_ibus_package_and_no_sframe
  run_test test_ci_dry_run_commands_and_cleanup_plan
  run_test test_ci_no_successful_run_shows_workflow_hint
  run_test test_ci_download_failure_cleans_temp_dir
  run_test test_ci_explicit_artifact_missing_errors
  run_test test_archive_zip_ignores_tmp_and_cleans_temp_dir
  run_test test_archive_directory_flat_and_bazel_layout
  run_test test_archive_nonexistent_and_empty_dir_errors
  run_test test_backup_idempotency_and_uninstall_restore
  run_test test_uninstall_user_data_preservation_and_purge
  run_test test_uninstall_without_manifest_does_not_modify_system
  run_test test_process_stop_and_fcitx5_restart
  run_test test_install_confirmation_non_tty_and_cancel
  run_test test_doctor_all_ok_and_missing_remediation
  run_test test_verify_success_and_failure_cases

  printf '\nSummary: %d passed, %d failed\n' "$PASS_COUNT" "$FAIL_COUNT"
  if (( FAIL_COUNT > 0 )); then
    return 1
  fi
  return 0
}

main_tests
exit $?
