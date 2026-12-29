#!/bin/zsh
# Unit tests for scripts/mac/mozc_install.sh (pure Zsh, no Python dependency).

setopt pipe_fail nounset

SCRIPT_DIR="${${(%):-%x}:A:h}"
REPO_ROOT_REAL="${SCRIPT_DIR:h:h}"
TARGET_SCRIPT="${SCRIPT_DIR}/mozc_install.sh"

source "$TARGET_SCRIPT"

# Ensure tests never touch files outside the repository.
TEST_TMP_BASE="${REPO_ROOT_REAL}/tmp"
mkdir -p "$TEST_TMP_BASE"
TEST_SANDBOX="$(mktemp -d "${TEST_TMP_BASE}/.mozc-install-test.XXXXXX")"

cleanup_test_sandbox() {
  if [[ -n "${TEST_SANDBOX:-}" && -d "$TEST_SANDBOX" ]]; then
    rm -rf -- "$TEST_SANDBOX"
  fi
}
trap cleanup_test_sandbox EXIT

typeset -g PASS_COUNT=0
typeset -g FAIL_COUNT=0
typeset -g CURRENT_TEST=""
typeset -g TEST_FAILED=0

fail_assert() {
  print -r -- "  FAIL [${CURRENT_TEST}]: $1" >&2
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

# Test runtime defaults and helpers
setup_mock_runtime() {
  local case_dir="$1"
  init_runtime_defaults
  REPO_ROOT="${case_dir}/repo"
  HOME_DIR="${case_dir}/home"
  mkdir -p "${REPO_ROOT}/src" "${HOME_DIR}"
  unset MOZC_QT_PATH

  MOCK_PLATFORM_SYSTEM="Darwin"
  MOCK_MAC_VER="15.2"
  MOCK_MACHINE="arm64"
  MOCK_UID="501"
  MOCK_CONFIRM_RC=0
  typeset -gA MOCK_WHICH_MAP=()
  MOCK_CMD_LOG=()

  rt_platform_system() { print -r -- "$MOCK_PLATFORM_SYSTEM"; }
  rt_mac_ver() { print -r -- "$MOCK_MAC_VER"; }
  rt_machine() { print -r -- "$MOCK_MACHINE"; }
  rt_geteuid() { print -r -- "$MOCK_UID"; }
  rt_which() {
    local name="$1"
    if (( ${+MOCK_WHICH_MAP[$name]} )); then
      local val="${MOCK_WHICH_MAP[$name]}"
      if [[ -z "$val" ]]; then
        return 1
      fi
      print -r -- "$val"
      return 0
    fi
    print -r -- "/usr/local/bin/${name}"
    return 0
  }
  rt_kill_pid() { return 0; }
  rt_sleep() { return 0; }
  rt_now() { print -r -- "0.0"; }
  rt_confirm() { return "$MOCK_CONFIRM_RC"; }
  rt_run_cmd() {
    local cwd="$1"
    local capture="$2"
    shift 2
    MOCK_CMD_LOG+=("${(j: :)@}")
    CMD_RC=0
    CMD_STDOUT=""
    CMD_STDERR=""
    if [[ "${1:-}" == "git" && "${2:-}" == "rev-parse" && "${3:-}" == "--abbrev-ref" ]]; then
      CMD_STDOUT="feat/test"
    fi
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
  rm -f "$out_file" "$err_file"
}

run_test() {
  local fn="$1"
  CURRENT_TEST="$fn"
  TEST_FAILED=0
  local case_dir="$(mktemp -d "${TEST_SANDBOX}/case.XXXXXX")"
  setup_mock_runtime "$case_dir"
  "$fn" "$case_dir"
  rm -rf -- "$case_dir"
  if (( TEST_FAILED == 0 )); then
    PASS_COUNT=$(( PASS_COUNT + 1 ))
    print -r -- "[PASS] ${fn}"
  else
    FAIL_COUNT=$(( FAIL_COUNT + 1 ))
    print -r -- "[FAIL] ${fn}"
  fi
}

# --- Argument parsing tests ---

test_install_defaults_to_local_build() {
  parse_and_validate_args install
  assert_eq "0" "$?"
  assert_eq "install" "$PARSED_SUBCOMMAND"
  assert_eq "0" "$OPT_FROM_CI"
  assert_eq "" "$OPT_PKG"
  assert_eq "" "$OPT_ARCH"
  assert_eq "0" "$OPT_REBUILD_QT"
  assert_eq "0" "$OPT_CLEAN"
  assert_eq "0" "$OPT_DRY_RUN"
}

test_mutually_exclusive_sources() {
  parse_and_validate_args install --from-ci --pkg Mozc.pkg 2>/dev/null
  assert_ne "0" "$?"
}

test_local_build_options_rejected_with_from_ci() {
  parse_and_validate_args install --from-ci --arch arm64 2>/dev/null
  assert_ne "0" "$?"
  parse_and_validate_args install --from-ci --rebuild-qt 2>/dev/null
  assert_ne "0" "$?"
}

test_local_build_options_rejected_with_pkg() {
  parse_and_validate_args install --pkg Mozc.pkg --arch x86_64 2>/dev/null
  assert_ne "0" "$?"
  parse_and_validate_args install --pkg Mozc.pkg --rebuild-qt 2>/dev/null
  assert_ne "0" "$?"
}

test_ci_options_rejected_without_from_ci() {
  parse_and_validate_args install --branch master 2>/dev/null
  assert_ne "0" "$?"
  parse_and_validate_args install --run-id 123 2>/dev/null
  assert_ne "0" "$?"
  parse_and_validate_args install --artifact Mozc_arm64.pkg 2>/dev/null
  assert_ne "0" "$?"
}

test_branch_and_run_id_rejected_together() {
  parse_and_validate_args install --from-ci --branch master --run-id 12345 2>/dev/null
  assert_ne "0" "$?"
}

test_non_numeric_run_id_rejected() {
  parse_and_validate_args install --from-ci --run-id abc 2>/dev/null
  assert_ne "0" "$?"
}

# --- Architecture resolution tests ---

test_arch_host_resolution() {
  resolve_arch host arm64
  assert_eq "0" "$?"
  assert_eq "arm64" "$RESOLVED_MACOS_CPUS"
  assert_eq "arm64" "${(j:,:)RESOLVED_REQUIRED_ARCHS}"

  resolve_arch host x86_64
  assert_eq "0" "$?"
  assert_eq "x86_64" "$RESOLVED_MACOS_CPUS"
  assert_eq "x86_64" "${(j:,:)RESOLVED_REQUIRED_ARCHS}"
}

test_arch_explicit() {
  resolve_arch arm64 arm64
  assert_eq "0" "$?"
  assert_eq "arm64" "$RESOLVED_MACOS_CPUS"

  resolve_arch x86_64 arm64
  assert_eq "0" "$?"
  assert_eq "x86_64" "$RESOLVED_MACOS_CPUS"

  resolve_arch x86_64 x86_64
  assert_eq "0" "$?"
  assert_eq "x86_64" "$RESOLVED_MACOS_CPUS"

  resolve_arch universal arm64
  assert_eq "0" "$?"
  assert_eq "x86_64,arm64" "$RESOLVED_MACOS_CPUS"
  assert_eq "x86_64,arm64" "${(j:,:)RESOLVED_REQUIRED_ARCHS}"
}

test_arch_arm64_on_intel_fails() {
  local err=""
  err="$(resolve_arch arm64 x86_64 2>&1)"
  assert_ne "0" "$?"
  assert_contains "Step 'arch' failed" "$err"
}

# --- CI artifact selection tests ---

test_ci_artifact_selection() {
  select_ci_artifact arm64 "" Mozc_universal_binary.pkg Mozc_arm64.pkg Mozc_intel64.pkg
  assert_eq "0" "$?"
  assert_eq "Mozc_arm64.pkg" "$SELECTED_ARTIFACT"

  select_ci_artifact x86_64 "" Mozc_universal_binary.pkg Mozc_intel64.pkg
  assert_eq "0" "$?"
  assert_eq "Mozc_intel64.pkg" "$SELECTED_ARTIFACT"

  select_ci_artifact arm64 "" Mozc_universal_binary.pkg test-logs-macOS
  assert_eq "0" "$?"
  assert_eq "Mozc_universal_binary.pkg" "$SELECTED_ARTIFACT"

  select_ci_artifact x86_64 "" Mozc_universal_binary.pkg test-logs-macOS
  assert_eq "0" "$?"
  assert_eq "Mozc_universal_binary.pkg" "$SELECTED_ARTIFACT"

  select_ci_artifact arm64 Custom_Mozc.pkg Custom_Mozc.pkg
  assert_eq "0" "$?"
  assert_eq "Custom_Mozc.pkg" "$SELECTED_ARTIFACT"

  local err=""
  err="$(select_ci_artifact arm64 "" test-logs-macOS 2>&1)"
  assert_ne "0" "$?"
  assert_contains "Step 'ci-artifact' failed" "$err"

  err="$(select_ci_artifact arm64 Missing.pkg Custom_Mozc.pkg 2>&1)"
  assert_ne "0" "$?"
  assert_contains "Missing.pkg" "$err"
}

# --- Qt reuse tests ---

test_qt_mozc_qt_path_skips_build() {
  local case_dir="$1"
  local ext_qt="${case_dir}/external_qt"
  mkdir -p "$ext_qt"
  MOZC_QT_PATH="$ext_qt"
  should_skip_qt_build "${REPO_ROOT}/src" 0 arm64
  assert_eq "0" "$?"
  assert_eq "1" "$QT_SKIP_BUILD"
  assert_contains "MOZC_QT_PATH" "$QT_SKIP_REASON"
  unset MOZC_QT_PATH
}

test_qt_mozc_qt_path_with_rebuild_qt_fails() {
  local case_dir="$1"
  local ext_qt="${case_dir}/external_qt"
  mkdir -p "$ext_qt"
  MOZC_QT_PATH="$ext_qt"
  local err=""
  err="$(should_skip_qt_build "${REPO_ROOT}/src" 1 arm64 2>&1)"
  assert_ne "0" "$?"
  assert_contains "--rebuild-qt" "$err"
  unset MOZC_QT_PATH
}

test_qt_existing_matching_arch_skips() {
  rt_run_cmd() {
    shift 2
    CMD_RC=0
    CMD_STDOUT=""
    CMD_STDERR=""
    if [[ "${1:-}" == "lipo" && "${2:-}" == "-archs" ]]; then
      CMD_STDOUT="x86_64 arm64"
    fi
  }
  local qt_core="${REPO_ROOT}/src/third_party/qt/lib/QtCore.framework/QtCore"
  mkdir -p "${qt_core:h}"
  print -r -- "stub" >"$qt_core"

  should_skip_qt_build "${REPO_ROOT}/src" 0 arm64
  assert_eq "0" "$?"
  assert_eq "1" "$QT_SKIP_BUILD"
}

test_qt_existing_missing_arch_rebuilds() {
  rt_run_cmd() {
    shift 2
    CMD_RC=0
    CMD_STDOUT=""
    CMD_STDERR=""
    if [[ "${1:-}" == "lipo" && "${2:-}" == "-archs" ]]; then
      CMD_STDOUT="arm64"
    fi
  }
  local qt_core="${REPO_ROOT}/src/third_party/qt/lib/QtCore.framework/QtCore"
  mkdir -p "${qt_core:h}"
  print -r -- "stub" >"$qt_core"

  should_skip_qt_build "${REPO_ROOT}/src" 0 x86_64 arm64
  assert_eq "0" "$?"
  assert_eq "0" "$QT_SKIP_BUILD"
  assert_contains "x86_64" "$QT_SKIP_REASON"
}

test_qt_rebuild_flag_forces_build() {
  local qt_core="${REPO_ROOT}/src/third_party/qt/lib/QtCore.framework/QtCore"
  mkdir -p "${qt_core:h}"
  print -r -- "stub" >"$qt_core"

  should_skip_qt_build "${REPO_ROOT}/src" 1 arm64
  assert_eq "0" "$?"
  assert_eq "0" "$QT_SKIP_BUILD"
}

# --- Guard and fail-fast tests ---

test_non_macos_rejected() {
  MOCK_PLATFORM_SYSTEM="Linux"
  run_main_captured doctor
  assert_ne "0" "$RUN_RC"
  assert_contains "Unsupported platform" "$RUN_ERR"
}

test_old_macos_rejected() {
  MOCK_MAC_VER="11.7.10"
  run_main_captured doctor
  assert_ne "0" "$RUN_RC"
  assert_contains "11.7.10" "$RUN_ERR"
}

test_root_execution_rejected() {
  MOCK_UID="0"
  run_main_captured uninstall --dry-run
  assert_ne "0" "$RUN_RC"
  assert_contains "root" "$RUN_ERR"
}

test_command_failure_exits_early_with_returncode() {
  rt_run_cmd() {
    shift 2
    MOCK_CMD_LOG+=("${(j: :)@}")
    CMD_RC=0
    CMD_STDOUT=""
    CMD_STDERR=""
    if [[ "${1:-}" == "xcode-select" && "${2:-}" == "-p" ]]; then
      CMD_STDOUT="/Applications/Xcode.app/Contents/Developer"
    elif [[ "${1:-}" == "xcodebuild" && "${2:-}" == "-version" ]]; then
      CMD_STDOUT="Xcode 16.2"
    elif [[ "${(j: :)@}" == *"update_deps.py"* ]]; then
      CMD_RC=42
      CMD_STDERR="network unreachable"
    fi
  }

  run_main_captured install
  assert_eq "42" "$RUN_RC"
  assert_contains "update-deps" "$RUN_ERR"
  assert_contains "network unreachable" "$RUN_ERR"
  assert_not_contains "build_qt.py" "${(F)MOCK_CMD_LOG}"
  assert_not_contains "bazelisk build" "${(F)MOCK_CMD_LOG}"
}

test_local_build_clears_android_sdk_repo_env() {
  local had_android_home=0
  local prev_android_home=""
  if (( ${+ANDROID_HOME} )); then
    had_android_home=1
    prev_android_home="$ANDROID_HOME"
  fi
  local had_android_sdk_root=0
  local prev_android_sdk_root=""
  if (( ${+ANDROID_SDK_ROOT} )); then
    had_android_sdk_root=1
    prev_android_sdk_root="$ANDROID_SDK_ROOT"
  fi

  {
    export ANDROID_HOME="/nonexistent/android/sdk"
    export ANDROID_SDK_ROOT="/nonexistent/android/sdk"

    rt_run_cmd() {
      shift 2
      MOCK_CMD_LOG+=("${(j: :)@}")
      CMD_RC=0
      CMD_STDOUT=""
      CMD_STDERR=""
      if [[ "${1:-}" == "xcode-select" && "${2:-}" == "-p" ]]; then
        CMD_STDOUT="/Applications/Xcode.app/Contents/Developer"
      elif [[ "${1:-}" == "xcodebuild" && "${2:-}" == "-version" ]]; then
        CMD_STDOUT="Xcode 16.2"
      elif [[ "${1:-}" == "bazelisk" && "${2:-}" == "build" ]]; then
        mkdir -p "${REPO_ROOT}/src/bazel-bin/mac"
        print -r -- "pkg" >"${REPO_ROOT}/src/bazel-bin/mac/Mozc.pkg"
      fi
    }

    acquire_pkg_local_build host 0 arm64 >/dev/null
    assert_eq "0" "$?"

    local logged="${(F)MOCK_CMD_LOG}"
    assert_contains "bazelisk run --repo_env=ANDROID_HOME= --repo_env=ANDROID_SDK_ROOT= @rules_python//python/bin:python -- ${REPO_ROOT}/src/build_tools/update_deps.py --nondk" "$logged"
    assert_contains "bazelisk run --repo_env=ANDROID_HOME= --repo_env=ANDROID_SDK_ROOT= @rules_python//python/bin:python -- ${REPO_ROOT}/src/build_tools/build_qt.py --release --confirm_license --macos_cpus=arm64" "$logged"
    assert_contains "bazelisk build --repo_env=ANDROID_HOME= --repo_env=ANDROID_SDK_ROOT= package --config release_build --macos_cpus=arm64" "$logged"
  } always {
    if (( had_android_home )); then
      export ANDROID_HOME="$prev_android_home"
    else
      unset ANDROID_HOME
    fi
    if (( had_android_sdk_root )); then
      export ANDROID_SDK_ROOT="$prev_android_sdk_root"
    else
      unset ANDROID_SDK_ROOT
    fi
  }
}

# --- Dry-run tests ---

test_install_local_build_dry_run_commands() {
  run_main_captured install --clean --dry-run
  assert_eq "0" "$RUN_RC" "dry-run failed: ${RUN_ERR}"

  local snippet=""
  for snippet in \
    "bazelisk run --repo_env=ANDROID_HOME= --repo_env=ANDROID_SDK_ROOT= @rules_python//python/bin:python -- ${REPO_ROOT}/src/build_tools/update_deps.py --nondk" \
    "bazelisk run --repo_env=ANDROID_HOME= --repo_env=ANDROID_SDK_ROOT= @rules_python//python/bin:python -- ${REPO_ROOT}/src/build_tools/build_qt.py --release --confirm_license --macos_cpus=arm64" \
    "bazelisk build --repo_env=ANDROID_HOME= --repo_env=ANDROID_SDK_ROOT= package --config release_build --macos_cpus=arm64" \
    "launchctl bootout gui/501 /Library/LaunchAgents/org.mozc.inputmethod.Japanese.Converter.plist" \
    "launchctl bootout gui/501 /Library/LaunchAgents/org.mozc.inputmethod.Japanese.Renderer.plist" \
    "sudo rm -rf '/Library/Input Methods/Mozc.app'" \
    "sudo pkgutil --forget org.mozc.pkg.JapaneseInput" \
    "xattr -d com.apple.quarantine" \
    "sudo installer -pkg" \
    "launchctl bootstrap gui/501 /Library/LaunchAgents/org.mozc.inputmethod.Japanese.Converter.plist" \
    "launchctl bootstrap gui/501 /Library/LaunchAgents/org.mozc.inputmethod.Japanese.Renderer.plist" \
    "'/Library/Input Methods/Mozc.app/Contents/MacOS/Mozc' --register_input_source" \
    "codesign --verify --deep --strict '/Library/Input Methods/Mozc.app'"
  do
    assert_contains "$snippet" "$RUN_OUT"
  done
  assert_not_contains "python3" "$RUN_OUT"
}

test_install_from_ci_dry_run_commands() {
  run_main_captured install --from-ci --dry-run
  assert_eq "0" "$RUN_RC" "ci dry-run failed: ${RUN_ERR}"

  local snippet=""
  for snippet in \
    "gh auth status" \
    "gh run list --workflow macos.yaml --branch feat/test --status success --limit 1" \
    "gh run download '<run_id>'" \
    "tmp/mac-install-<run_id>" \
    "sudo installer -pkg" \
    "rm -rf"
  do
    assert_contains "$snippet" "$RUN_OUT"
  done
}

test_uninstall_dry_run_preserves_user_data() {
  local user_support="${HOME_DIR}/Library/Application Support/Mozc"
  mkdir -p "$user_support"

  run_main_captured uninstall --dry-run
  assert_eq "0" "$RUN_RC" "uninstall dry-run failed: ${RUN_ERR}"
  assert_contains "launchctl bootout gui/501" "$RUN_OUT"
  assert_contains "sudo rm -rf '/Library/Input Methods/Mozc.app'" "$RUN_OUT"
  assert_contains "sudo pkgutil --forget org.mozc.pkg.JapaneseInput" "$RUN_OUT"
  assert_contains "User data was preserved" "$RUN_OUT"
  assert_path_exists "$user_support"
}

test_uninstall_purge_user_data_dry_run() {
  local user_support="${HOME_DIR}/Library/Application Support/Mozc"
  mkdir -p "$user_support"
  local pref_file="${HOME_DIR}/Library/Preferences/org.mozc.inputmethod.Japanese.plist"
  mkdir -p "${pref_file:h}"
  print -r -- "dummy" >"$pref_file"

  run_main_captured uninstall --purge-user-data --dry-run
  assert_eq "0" "$RUN_RC" "uninstall purge dry-run failed: ${RUN_ERR}"
  assert_contains "[dry-run] rm -rf $(shell_quote "$user_support")" "$RUN_OUT"
  assert_contains "[dry-run] rm -rf $(shell_quote "$pref_file")" "$RUN_OUT"
  assert_path_exists "$user_support"
  assert_path_exists "$pref_file"
}

test_uninstall_purge_user_data_decline_and_accept() {
  rt_run_cmd() {
    shift 2
    CMD_RC=0
    CMD_STDOUT=""
    CMD_STDERR=""
    if [[ "${1:-}" == "launchctl" && "${2:-}" == "print" ]]; then
      CMD_RC=113
      CMD_STDERR="Could not find service"
    elif [[ "${1:-}" == "ps" ]]; then
      CMD_STDOUT=""
    elif [[ "${1:-}" == "pkgutil" && "${2:-}" == "--pkg-info" ]]; then
      CMD_RC=1
      CMD_STDERR="No receipt"
    fi
  }

  local user_support="${HOME_DIR}/Library/Application Support/Mozc"
  mkdir -p "$user_support"

  MOCK_CONFIRM_RC=1
  run_main_captured uninstall --purge-user-data
  assert_eq "0" "$RUN_RC" "${RUN_ERR}"
  assert_path_exists "$user_support"

  MOCK_CONFIRM_RC=0
  run_main_captured uninstall --purge-user-data
  assert_eq "0" "$RUN_RC" "${RUN_ERR}"
  assert_path_not_exists "$user_support"
}

# --- Package validation tests ---

test_pkg_validation_rejects_invalid_and_missing() {
  local case_dir="$1"
  local dummy="${case_dir}/Mozc.dmg"
  print -r -- "dmg" >"$dummy"
  local err=""
  err="$(acquire_pkg_local_file "$dummy" 2>&1)"
  assert_ne "0" "$?"
  assert_contains "Step 'pkg-validate' failed" "$err"

  local missing="${case_dir}/missing.pkg"
  err="$(acquire_pkg_local_file "$missing" 2>&1)"
  assert_ne "0" "$?"
  assert_contains "Step 'pkg-validate' failed" "$err"
}

# --- CI run lookup tests ---

test_ci_no_successful_run_suggests_manual_dispatch() {
  rt_run_cmd() {
    shift 2
    CMD_RC=0
    CMD_STDOUT=""
    CMD_STDERR=""
  }
  MOCK_WHICH_MAP=(gh /opt/homebrew/bin/gh)

  run_main_captured install --from-ci --branch feat/test
  assert_eq "1" "$RUN_RC"
  assert_contains "gh workflow run macos.yaml --ref feat/test" "$RUN_ERR"
}

# --- CI cleanup tests ---

test_ci_tmp_dir_cleaned_up_on_install_failure() {
  local expected_dir="${REPO_ROOT}/tmp/mac-install-99999"

  rt_run_cmd() {
    shift 2
    CMD_RC=0
    CMD_STDOUT=""
    CMD_STDERR=""
    if [[ "${1:-}" == "gh" && "${2:-}" == "auth" && "${3:-}" == "status" ]]; then
      CMD_RC=0
    elif [[ "${1:-}" == "gh" && "${2:-}" == "api" ]]; then
      CMD_STDOUT="Mozc_arm64.pkg"
    elif [[ "${1:-}" == "gh" && "${2:-}" == "run" && "${3:-}" == "download" ]]; then
      local dest=""
      local i=1
      for (( i = 1; i <= $#; i++ )); do
        if [[ "${@[i]}" == "-D" ]]; then
          dest="${@[i+1]}"
          break
        fi
      done
      mkdir -p "$dest"
      print -r -- "pkg" >"${dest}/Mozc.pkg"
    elif [[ "${1:-}" == "launchctl" && "${2:-}" == "print" ]]; then
      CMD_RC=113
      CMD_STDERR="Could not find service"
    elif [[ "${1:-}" == "ps" ]]; then
      CMD_STDOUT=""
    elif [[ "${1:-}" == "xattr" && "${2:-}" == "-p" ]]; then
      CMD_RC=1
      CMD_STDERR="No such xattr: com.apple.quarantine"
    elif [[ "${1:-}" == "sudo" && "${2:-}" == "installer" ]]; then
      CMD_RC=1
      CMD_STDERR="installer failed"
    fi
  }

  run_main_captured install --from-ci --run-id 99999
  assert_eq "1" "$RUN_RC"
  assert_contains "installer" "$RUN_ERR"
  assert_path_not_exists "$expected_dir"
}

# --- Doctor tests ---

test_doctor_ci_mode_no_python_required() {
  rt_run_cmd() {
    shift 2
    CMD_RC=0
    CMD_STDOUT="Logged in"
    CMD_STDERR=""
  }
  MOCK_WHICH_MAP=(gh /opt/homebrew/bin/gh python3 "")

  run_main_captured doctor --mode ci
  assert_eq "0" "$RUN_RC" "${RUN_ERR}"
  assert_contains "[OK] gh:" "$RUN_OUT"
  assert_contains "[OK] gh auth:" "$RUN_OUT"
  assert_not_contains "python3" "$RUN_OUT"
}

test_doctor_build_mode_reports_missing_tools_without_python() {
  rt_run_cmd() {
    shift 2
    CMD_RC=0
    CMD_STDOUT=""
    CMD_STDERR=""
    if [[ "${1:-}" == "xcode-select" && "${2:-}" == "-p" ]]; then
      CMD_STDOUT="/Library/Developer/CommandLineTools"
    fi
  }
  MOCK_WHICH_MAP=(bazelisk "" cmake "" python3 "")

  run_main_captured doctor --mode build
  assert_eq "1" "$RUN_RC"
  assert_contains "[NG] Xcode.app" "$RUN_OUT"
  assert_contains "brew install bazelisk" "$RUN_OUT"
  assert_contains "brew install cmake" "$RUN_OUT"
  assert_not_contains "python3" "$RUN_OUT"
}

test_doctor_build_mode_passes_without_host_python() {
  rt_run_cmd() {
    shift 2
    CMD_RC=0
    CMD_STDOUT=""
    CMD_STDERR=""
    if [[ "${1:-}" == "xcode-select" && "${2:-}" == "-p" ]]; then
      CMD_STDOUT="/Applications/Xcode.app/Contents/Developer"
    elif [[ "${1:-}" == "xcodebuild" && "${2:-}" == "-version" ]]; then
      CMD_STDOUT="Xcode 16.2"
    fi
  }
  MOCK_WHICH_MAP=(bazelisk /opt/homebrew/bin/bazelisk cmake /opt/homebrew/bin/cmake python3 "")

  run_main_captured doctor --mode build
  assert_eq "0" "$RUN_RC" "${RUN_OUT}"
  assert_contains "[OK] Xcode.app" "$RUN_OUT"
  assert_contains "[OK] bazelisk" "$RUN_OUT"
  assert_contains "[OK] cmake" "$RUN_OUT"
  assert_not_contains "python3" "$RUN_OUT"
}

# --- Run all tests ---

run_test test_install_defaults_to_local_build
run_test test_mutually_exclusive_sources
run_test test_local_build_options_rejected_with_from_ci
run_test test_local_build_options_rejected_with_pkg
run_test test_ci_options_rejected_without_from_ci
run_test test_branch_and_run_id_rejected_together
run_test test_non_numeric_run_id_rejected
run_test test_arch_host_resolution
run_test test_arch_explicit
run_test test_arch_arm64_on_intel_fails
run_test test_ci_artifact_selection
run_test test_qt_mozc_qt_path_skips_build
run_test test_qt_mozc_qt_path_with_rebuild_qt_fails
run_test test_qt_existing_matching_arch_skips
run_test test_qt_existing_missing_arch_rebuilds
run_test test_qt_rebuild_flag_forces_build
run_test test_non_macos_rejected
run_test test_old_macos_rejected
run_test test_root_execution_rejected
run_test test_command_failure_exits_early_with_returncode
run_test test_local_build_clears_android_sdk_repo_env
run_test test_install_local_build_dry_run_commands
run_test test_install_from_ci_dry_run_commands
run_test test_uninstall_dry_run_preserves_user_data
run_test test_uninstall_purge_user_data_dry_run
run_test test_uninstall_purge_user_data_decline_and_accept
run_test test_pkg_validation_rejects_invalid_and_missing
run_test test_ci_no_successful_run_suggests_manual_dispatch
run_test test_ci_tmp_dir_cleaned_up_on_install_failure
run_test test_doctor_ci_mode_no_python_required
run_test test_doctor_build_mode_reports_missing_tools_without_python
run_test test_doctor_build_mode_passes_without_host_python

print -r -- ""
print -r -- "Test summary: ${PASS_COUNT} passed, ${FAIL_COUNT} failed."
(( FAIL_COUNT == 0 ))
