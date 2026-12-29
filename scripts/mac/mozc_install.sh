#!/bin/zsh
# macOS installation and management CLI for mozc-custom.
#
# Supports local builds (with NDK skipped, host-only Qt by default, and Bazel
# hermetic Python for upstream helper scripts so no host Python is required),
# GitHub Actions artifact installation, local .pkg installation,
# reliable LaunchAgent/process refresh, input source registration,
# post-install verification, environment diagnostics, and safe uninstallation.

setopt pipe_fail nounset
zmodload zsh/datetime

typeset -gr MIN_MACOS_MAJOR=12
typeset -gr MIN_MACOS_MINOR=0
typeset -gra SUPPORTED_HOST_ARCHS=(arm64 x86_64)

typeset -gr MOZC_APP_PATH="/Library/Input Methods/Mozc.app"
typeset -gr CONVERTER_PLIST_PATH="/Library/LaunchAgents/org.mozc.inputmethod.Japanese.Converter.plist"
typeset -gr RENDERER_PLIST_PATH="/Library/LaunchAgents/org.mozc.inputmethod.Japanese.Renderer.plist"
typeset -gr APPLICATIONS_MOZC_PATH="/Applications/Mozc"

typeset -gra SYSTEM_INSTALL_PATHS=(
  "$MOZC_APP_PATH"
  "$CONVERTER_PLIST_PATH"
  "$RENDERER_PLIST_PATH"
  "$APPLICATIONS_MOZC_PATH"
)

typeset -gr CONVERTER_LABEL="org.mozc.inputmethod.Japanese.Converter"
typeset -gr RENDERER_LABEL="org.mozc.inputmethod.Japanese.Renderer"
typeset -gra LAUNCH_AGENT_LABELS=(
  "$CONVERTER_LABEL"
  "$RENDERER_LABEL"
)
typeset -gra LAUNCH_AGENT_PLISTS=(
  "$CONVERTER_PLIST_PATH"
  "$RENDERER_PLIST_PATH"
)

typeset -gr PACKAGE_RECEIPT_ID="org.mozc.pkg.JapaneseInput"

typeset -gra MOZC_PROCESS_NAMES=(
  Mozc
  MozcConverter
  MozcRenderer
  MozcPrelauncher
  ConfigDialog
  DictionaryTool
  WordRegisterDialog
  AboutDialog
  ErrorMessageDialog
)

typeset -gra VERIFY_BINARY_PATHS=(
  "${MOZC_APP_PATH}/Contents/MacOS/Mozc"
  "${MOZC_APP_PATH}/Contents/Resources/MozcConverter.app/Contents/MacOS/MozcConverter"
  "${MOZC_APP_PATH}/Contents/Resources/MozcRenderer.app/Contents/MacOS/MozcRenderer"
)

typeset -gr CI_WORKFLOW_FILE="macos.yaml"
typeset -gr HERMETIC_PYTHON_TARGET="@rules_python//python/bin:python"
typeset -gr PLIST_BUDDY="/usr/libexec/PlistBuddy"
# Clear host Android SDK env vars so rules_android's android_sdk_repository
# does not fail macOS-only builds when ANDROID_HOME/ANDROID_SDK_ROOT points
# to an SDK directory without installed platform APIs.
typeset -gra BAZEL_MACOS_REPO_ENV_FLAGS=(
  "--repo_env=ANDROID_HOME="
  "--repo_env=ANDROID_SDK_ROOT="
)

typeset -g MOZC_SCRIPT_FILE="${${(%):-%x}:A}"

init_runtime_defaults() {
  REPO_ROOT="${MOZC_SCRIPT_FILE:h:h:h}"
  HOME_DIR="${HOME}"
  DRY_RUN=0
  YES=0

  CMD_RC=0
  CMD_STDOUT=""
  CMD_STDERR=""

  PARSED_SUBCOMMAND=""
  OPT_FROM_CI=0
  OPT_PKG=""
  OPT_ARCH=""
  OPT_REBUILD_QT=0
  OPT_BRANCH=""
  OPT_RUN_ID=""
  OPT_ARTIFACT=""
  OPT_CLEAN=0
  OPT_DRY_RUN=0
  OPT_YES=0
  OPT_PURGE_USER_DATA=0
  OPT_DOCTOR_MODE="all"
  OPT_SHOW_HELP=0

  GUARD_MAC_VER=""
  GUARD_HOST_ARCH=""
  RESOLVED_MACOS_CPUS=""
  RESOLVED_REQUIRED_ARCHS=()
  SELECTED_ARTIFACT=""
  QT_SKIP_BUILD=0
  QT_SKIP_REASON=""
  ACQUIRED_PKG_PATH=""
  ACQUIRED_CLEANUP_DIR=""
  RESOLVED_GIT_BRANCH=""
  FOUND_USER_DATA_PATHS=()
  RUNNING_MOZC_PIDS=()
  RUNNING_MOZC_NAMES=()

  CHECK_NAMES=()
  CHECK_OKS=()
  CHECK_DETAILS=()
  CHECK_HINTS=()
}

init_runtime_defaults

# --- Overridable runtime hooks (for unit testing) ---

rt_platform_system() {
  uname -s
}

rt_mac_ver() {
  sw_vers -productVersion
}

rt_machine() {
  uname -m
}

rt_geteuid() {
  id -u
}

rt_which() {
  whence -p -- "$1" 2>/dev/null
}

rt_kill_pid() {
  local pid="$1"
  local sig="$2"
  kill -s "$sig" "$pid"
}

rt_sleep() {
  sleep "$1"
}

rt_now() {
  print -r -- "$EPOCHREALTIME"
}

rt_confirm() {
  local prompt="$1"
  if [[ ! -t 0 ]]; then
    fail_step "confirm" \
      "Interactive confirmation required, but stdin is not a TTY." \
      "" \
      "Re-run with --yes (-y) to skip interactive confirmation."
    return 2
  fi
  local answer=""
  printf '%s [y/N]: ' "$prompt" >&2
  if ! IFS= read -r answer; then
    return 1
  fi
  answer="$(trim_text "$answer")"
  answer="${answer:l}"
  [[ "$answer" == "y" || "$answer" == "yes" ]]
}

rt_run_cmd() {
  local cwd="$1"
  local capture="$2"
  shift 2
  local -a cmd=("$@")

  CMD_RC=0
  CMD_STDOUT=""
  CMD_STDERR=""

  if (( capture )); then
    local tmp_dir="${REPO_ROOT}/tmp"
    local created_tmp_dir=0
    if [[ ! -d "$tmp_dir" ]]; then
      mkdir -p "$tmp_dir" || return 1
      created_tmp_dir=1
    fi
    local out_file=""
    local err_file=""
    out_file="$(mktemp "${tmp_dir}/.mozc-install-out.XXXXXX")" || return 1
    err_file="$(mktemp "${tmp_dir}/.mozc-install-err.XXXXXX")" || {
      rm -f "$out_file"
      return 1
    }
    {
      if [[ -n "$cwd" ]]; then
        (cd "$cwd" && "${cmd[@]}") >"$out_file" 2>"$err_file"
      else
        "${cmd[@]}" >"$out_file" 2>"$err_file"
      fi
      CMD_RC=$?
      CMD_STDOUT="$(<"$out_file")"
      CMD_STDERR="$(<"$err_file")"
    } always {
      rm -f "$out_file" "$err_file"
      if (( created_tmp_dir )); then
        rmdir "$tmp_dir" 2>/dev/null || true
      fi
    }
  else
    if [[ -n "$cwd" ]]; then
      (cd "$cwd" && "${cmd[@]}")
    else
      "${cmd[@]}"
    fi
    CMD_RC=$?
  fi
  return 0
}

# --- Logging, quoting, and command execution helpers ---

log_out() {
  print -r -- "$1"
}

fail_step() {
  local step="$1"
  local message="$2"
  local returncode="${3:-}"
  local hint="${4:-}"

  print -r -- "[ERROR] Step '${step}' failed: ${message}" >&2
  if [[ -n "$returncode" ]]; then
    print -r -- "  Exit code: ${returncode}" >&2
  fi
  if [[ -n "$hint" ]]; then
    print -r -- "  Hint: ${hint}" >&2
  fi

  if [[ -n "$returncode" && "$returncode" =~ '^[0-9]+$' && "$returncode" -gt 0 ]]; then
    return "$returncode"
  fi
  return 1
}

shell_quote() {
  local arg="$1"
  if [[ -z "$arg" ]]; then
    print -r -- "''"
    return 0
  fi
  if [[ "$arg" =~ '^[A-Za-z0-9_@%+=:,./-]+$' ]]; then
    print -r -- "$arg"
    return 0
  fi
  local escaped="${arg//\'/\'\"\'\"\'}"
  print -r -- "'${escaped}'"
}

format_cmd() {
  local cwd="$1"
  shift
  local -a parts=()
  local arg=""
  for arg in "$@"; do
    parts+=("$(shell_quote "$arg")")
  done
  local rendered="${(j: :)parts}"
  if [[ -n "$cwd" ]]; then
    print -r -- "(cd $(shell_quote "$cwd") && ${rendered})"
  else
    print -r -- "$rendered"
  fi
}

trim_text() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  print -r -- "$s"
}

execute() {
  local step="command"
  local cwd=""
  local capture=0
  local check=1
  local hint=""
  local mutating=1

  while (( $# > 0 )); do
    case "$1" in
      --step)
        step="$2"
        shift 2
        ;;
      --cwd)
        cwd="$2"
        shift 2
        ;;
      --capture)
        capture=1
        shift
        ;;
      --no-check)
        check=0
        shift
        ;;
      --hint)
        hint="$2"
        shift 2
        ;;
      --readonly)
        mutating=0
        shift
        ;;
      --)
        shift
        break
        ;;
      *)
        fail_step "internal" "Unknown execute option: $1"
        return $?
        ;;
    esac
  done

  local -a cmd=("$@")
  if (( DRY_RUN && mutating )); then
    log_out "[dry-run] $(format_cmd "$cwd" "${cmd[@]}")"
    CMD_RC=0
    CMD_STDOUT=""
    CMD_STDERR=""
    return 0
  fi

  rt_run_cmd "$cwd" "$capture" "${cmd[@]}"
  if (( check && CMD_RC != 0 )); then
    local msg="Command failed: $(format_cmd "$cwd" "${cmd[@]}")"
    local stderr_trimmed="$(trim_text "$CMD_STDERR")"
    local stdout_trimmed="$(trim_text "$CMD_STDOUT")"
    if [[ -n "$stderr_trimmed" ]]; then
      msg="${msg}"$'\n'"  stderr: ${stderr_trimmed}"
    elif [[ -n "$stdout_trimmed" ]]; then
      msg="${msg}"$'\n'"  stdout: ${stdout_trimmed}"
    fi
    fail_step "$step" "$msg" "$CMD_RC" "$hint"
    return $?
  fi
  return 0
}

# --- Guards and resolution ---

check_macos_version_supported() {
  local version_str="$(trim_text "$1")"
  if [[ -z "$version_str" ]]; then
    fail_step "guard" \
      "Could not determine macOS version." \
      "" \
      "Verify that this script is running on macOS ${MIN_MACOS_MAJOR}.${MIN_MACOS_MINOR} or later."
    return $?
  fi

  local -a parts=("${(@s:.:)version_str}")
  local token=""
  for token in "${parts[@]}"; do
    if [[ -z "$token" || ! "$token" =~ '^[0-9]+$' ]]; then
      fail_step "guard" \
        "Unexpected macOS version string: '${1}'." \
        "" \
        "Verify that this script is running on macOS ${MIN_MACOS_MAJOR}.${MIN_MACOS_MINOR} or later."
      return $?
    fi
  done

  local major="${parts[1]}"
  local minor="${parts[2]:-0}"
  if (( major < MIN_MACOS_MAJOR || (major == MIN_MACOS_MAJOR && minor < MIN_MACOS_MINOR) )); then
    fail_step "guard" \
      "macOS ${version_str} is not supported (macOS ${MIN_MACOS_MAJOR}.${MIN_MACOS_MINOR}+ required)." \
      "" \
      "Upgrade macOS to ${MIN_MACOS_MAJOR}.${MIN_MACOS_MINOR} or later."
    return $?
  fi
  return 0
}

check_common_guards() {
  local system_name="$(rt_platform_system)"
  if [[ "$system_name" != "Darwin" ]]; then
    fail_step "guard" \
      "Unsupported platform '${system_name}'. macOS (Darwin) is required." \
      "" \
      "Run this script on macOS ${MIN_MACOS_MAJOR}.${MIN_MACOS_MINOR} or later."
    return $?
  fi

  local mac_ver_str="$(rt_mac_ver)"
  check_macos_version_supported "$mac_ver_str" || return $?

  local uid="$(rt_geteuid)"
  if [[ "$uid" == "0" ]]; then
    fail_step "guard" \
      "Running directly as root (e.g. via sudo) is prohibited." \
      "" \
      "Run as your normal macOS login user. This script invokes sudo internally only for privileged operations (installer, system path removal, pkgutil)."
    return $?
  fi

  local host_arch="$(rt_machine)"
  if (( ${SUPPORTED_HOST_ARCHS[(Ie)$host_arch]} == 0 )); then
    fail_step "guard" \
      "Unsupported macOS CPU architecture: '${host_arch}'." \
      "" \
      "Supported architectures: ${(j:, :)SUPPORTED_HOST_ARCHS}."
    return $?
  fi

  GUARD_MAC_VER="$mac_ver_str"
  GUARD_HOST_ARCH="$host_arch"
  return 0
}

resolve_arch() {
  local arch_arg="$1"
  local host_arch="$2"

  if (( ${SUPPORTED_HOST_ARCHS[(Ie)$host_arch]} == 0 )); then
    fail_step "arch" \
      "Unsupported host architecture: '${host_arch}'." \
      "" \
      "Supported architectures: ${(j:, :)SUPPORTED_HOST_ARCHS}."
    return $?
  fi

  case "$arch_arg" in
    host)
      RESOLVED_MACOS_CPUS="$host_arch"
      RESOLVED_REQUIRED_ARCHS=("$host_arch")
      ;;
    arm64)
      if [[ "$host_arch" == "x86_64" ]]; then
        fail_step "arch" \
          "Building --arch arm64 on an Intel (x86_64) Mac is not supported." \
          "" \
          "Use --arch host, --arch x86_64, or --arch universal (on arm64)."
        return $?
      fi
      RESOLVED_MACOS_CPUS="arm64"
      RESOLVED_REQUIRED_ARCHS=(arm64)
      ;;
    x86_64)
      RESOLVED_MACOS_CPUS="x86_64"
      RESOLVED_REQUIRED_ARCHS=(x86_64)
      ;;
    universal)
      RESOLVED_MACOS_CPUS="x86_64,arm64"
      RESOLVED_REQUIRED_ARCHS=(x86_64 arm64)
      ;;
    *)
      fail_step "arch" \
        "Unknown --arch value: '${arch_arg}'." \
        "" \
        "Choose one of: host, arm64, x86_64, universal."
      return $?
      ;;
  esac
  return 0
}

select_ci_artifact() {
  local host_arch="$1"
  local requested_artifact="$2"
  shift 2
  local -a available=("$@")

  local available_display="(none)"
  if (( ${#available[@]} > 0 )); then
    available_display="${(j:, :)available}"
  fi

  if [[ -n "$requested_artifact" ]]; then
    if (( ${available[(Ie)$requested_artifact]} > 0 )); then
      SELECTED_ARTIFACT="$requested_artifact"
      return 0
    fi
    fail_step "ci-artifact" \
      "Requested artifact '${requested_artifact}' was not found (or has expired). Available artifacts: ${available_display}" \
      "" \
      "Verify the artifact name with \`gh run view <run-id>\`."
    return $?
  fi

  local -a candidates=()
  case "$host_arch" in
    arm64)
      candidates=(Mozc_arm64.pkg Mozc_universal_binary.pkg)
      ;;
    x86_64)
      candidates=(Mozc_intel64.pkg Mozc_universal_binary.pkg)
      ;;
    *)
      fail_step "ci-artifact" \
        "No CI artifact mapping defined for host architecture '${host_arch}'." \
        "" \
        "Specify an artifact explicitly with --artifact <NAME>."
      return $?
      ;;
  esac

  local candidate=""
  for candidate in "${candidates[@]}"; do
    if (( ${available[(Ie)$candidate]} > 0 )); then
      SELECTED_ARTIFACT="$candidate"
      return 0
    fi
  done

  fail_step "ci-artifact" \
    "No compatible .pkg artifact found for architecture '${host_arch}'. Expected one of ${(j:, :)candidates}; available: ${available_display}" \
    "" \
    "Check the GitHub Actions run or specify --artifact <NAME> / --run-id <ID>."
  return $?
}

find_qt_core_binary() {
  local qt_root="$1"
  local candidate=""
  for candidate in \
    "${qt_root}/lib/QtCore.framework/QtCore" \
    "${qt_root}/lib/QtCore.framework/Versions/A/QtCore"
  do
    if [[ -e "$candidate" ]]; then
      print -r -- "$candidate"
      return 0
    fi
  done
  return 1
}

should_skip_qt_build() {
  local src_dir="$1"
  local rebuild_qt="$2"
  shift 2
  local -a required_archs=("$@")

  local mozc_qt_path_env="$(trim_text "${MOZC_QT_PATH:-}")"
  if [[ -n "$mozc_qt_path_env" ]]; then
    if (( rebuild_qt )); then
      fail_step "qt-check" \
        "--rebuild-qt cannot be used while MOZC_QT_PATH is set." \
        "" \
        "Unset MOZC_QT_PATH to rebuild src/third_party/qt, or omit --rebuild-qt."
      return $?
    fi
    local qt_dir="$mozc_qt_path_env"
    if [[ "$qt_dir" != /* ]]; then
      qt_dir="${src_dir}/${qt_dir}"
    fi
    if (( ! DRY_RUN )) && [[ ! -d "$qt_dir" ]]; then
      fail_step "qt-check" \
        "MOZC_QT_PATH points to a non-existent directory: ${qt_dir}" \
        "" \
        "Fix or unset MOZC_QT_PATH."
      return $?
    fi
    QT_SKIP_BUILD=1
    QT_SKIP_REASON="Using external Qt from MOZC_QT_PATH=${qt_dir}"
    return 0
  fi

  if (( rebuild_qt )); then
    QT_SKIP_BUILD=0
    QT_SKIP_REASON="--rebuild-qt specified"
    return 0
  fi

  local qt_dir="${src_dir}/third_party/qt"
  local qt_core=""
  if ! qt_core="$(find_qt_core_binary "$qt_dir")"; then
    QT_SKIP_BUILD=0
    QT_SKIP_REASON="Prebuilt Qt not found under ${qt_dir}"
    return 0
  fi

  execute --step "qt-check" --capture --no-check --readonly -- lipo -archs "$qt_core"
  if (( CMD_RC != 0 )); then
    QT_SKIP_BUILD=0
    QT_SKIP_REASON="Could not inspect existing Qt architectures (${qt_core})"
    return 0
  fi

  local -a present_archs=(${=CMD_STDOUT})
  local -a missing=()
  local arch=""
  for arch in "${required_archs[@]}"; do
    if (( ${present_archs[(Ie)$arch]} == 0 )); then
      missing+=("$arch")
    fi
  done

  local -a sorted_present=(${(ou)present_archs})
  if (( ${#missing[@]} == 0 )); then
    QT_SKIP_BUILD=1
    QT_SKIP_REASON="Reusing existing Qt in ${qt_dir} (archs: ${(j: :)sorted_present})"
    return 0
  fi

  QT_SKIP_BUILD=0
  QT_SKIP_REASON="Existing Qt in ${qt_dir} has archs [${(j:, :)sorted_present}], missing [${(j:, :)missing}]"
  return 0
}

# --- Prerequisite checks ---

add_check_result() {
  CHECK_NAMES+=("$1")
  CHECK_OKS+=("$2")
  CHECK_DETAILS+=("$3")
  CHECK_HINTS+=("$4")
}

check_xcode() {
  execute --step "doctor" --capture --no-check --readonly -- xcode-select -p
  if (( CMD_RC != 0 )); then
    local detail="$(trim_text "$CMD_STDERR")"
    [[ -z "$detail" ]] && detail="not configured"
    add_check_result \
      "Xcode.app" \
      0 \
      "xcode-select -p failed: ${detail}" \
      "Install full Xcode.app and run: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
    return 0
  fi

  local dev_dir="$(trim_text "$CMD_STDOUT")"
  if [[ -z "$dev_dir" || "$dev_dir" == *CommandLineTools* ]]; then
    add_check_result \
      "Xcode.app" \
      0 \
      "Active developer dir is CommandLineTools (${dev_dir}); full Xcode.app is required" \
      "Install Xcode.app and run: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
    return 0
  fi

  execute --step "doctor" --capture --no-check --readonly -- xcodebuild -version
  if (( CMD_RC != 0 )); then
    local detail="$(trim_text "$CMD_STDERR")"
    [[ -z "$detail" ]] && detail="$(trim_text "$CMD_STDOUT")"
    add_check_result \
      "Xcode.app" \
      0 \
      "xcodebuild -version failed: ${detail}" \
      "Open Xcode.app once to finish installation and accept the license (\`sudo xcodebuild -license accept\`)."
    return 0
  fi

  local first_line="${${(f)CMD_STDOUT}[1]:-Xcode}"
  add_check_result "Xcode.app" 1 "${first_line} (${dev_dir})" ""
  return 0
}

collect_build_prerequisites() {
  check_xcode

  local bazelisk_path=""
  if bazelisk_path="$(rt_which bazelisk)" && [[ -n "$bazelisk_path" ]]; then
    add_check_result "bazelisk" 1 "$bazelisk_path" ""
  else
    add_check_result "bazelisk" 0 "not found in PATH" "brew install bazelisk"
  fi

  local cmake_path=""
  if cmake_path="$(rt_which cmake)" && [[ -n "$cmake_path" ]]; then
    add_check_result "cmake" 1 "$cmake_path" ""
  else
    add_check_result "cmake" 0 "not found in PATH" "brew install cmake"
  fi
}

collect_ci_prerequisites() {
  local gh_path=""
  if gh_path="$(rt_which gh)" && [[ -n "$gh_path" ]]; then
    add_check_result "gh" 1 "$gh_path" ""
  else
    add_check_result "gh" 0 "not found in PATH" "brew install gh"
    add_check_result "gh auth" 0 "skipped because gh is not installed" "Install gh and run: gh auth login"
    return 0
  fi

  execute --step "doctor" --capture --no-check --readonly -- gh auth status
  if (( CMD_RC == 0 )); then
    add_check_result "gh auth" 1 "authenticated" ""
  else
    local detail="$(trim_text "$CMD_STDERR")"
    [[ -z "$detail" ]] && detail="$(trim_text "$CMD_STDOUT")"
    [[ -z "$detail" ]] && detail="not authenticated"
    local first_line="${${(f)detail}[1]}"
    add_check_result "gh auth" 0 "$first_line" "gh auth login"
  fi
}

ensure_prerequisites() {
  local step="$1"
  local -a missing_lines=()
  local -a unique_hints=()
  local i=1
  for (( i = 1; i <= ${#CHECK_NAMES[@]}; i++ )); do
    if [[ "${CHECK_OKS[$i]}" != "1" ]]; then
      missing_lines+=("  - ${CHECK_NAMES[$i]}: ${CHECK_DETAILS[$i]}")
      if [[ -n "${CHECK_HINTS[$i]}" ]] && (( ${unique_hints[(Ie)${CHECK_HINTS[$i]}]} == 0 )); then
        unique_hints+=("${CHECK_HINTS[$i]}")
      fi
    fi
  done

  if (( ${#missing_lines[@]} == 0 )); then
    return 0
  fi

  local msg="Missing or invalid prerequisites:"$'\n'"${(F)missing_lines}"
  local hint="${(j: ; :)unique_hints}"
  fail_step "$step" "$msg" "" "$hint"
  return $?
}

# --- LaunchAgents, processes, and system installation ---

is_launch_agent_loaded() {
  local uid="$1"
  local label="$2"
  local target="gui/${uid}/${label}"

  execute --step "launchctl-check" --capture --no-check --readonly -- launchctl print "$target"
  if (( CMD_RC == 0 )); then
    return 0
  fi

  local combined="${CMD_STDOUT}"$'\n'"${CMD_STDERR}"
  combined="${combined:l}"
  if [[ "$combined" == *"could not find service"* || "$CMD_RC" -eq 113 ]]; then
    return 1
  fi

  local detail="$(trim_text "$CMD_STDERR")"
  [[ -z "$detail" ]] && detail="$(trim_text "$CMD_STDOUT")"
  fail_step "launchctl-check" \
    "Unexpected launchctl print failure for ${target}: ${detail}" \
    "$CMD_RC" \
    "Check your macOS GUI login session and LaunchAgents state."
  return 2
}

stop_launch_agents() {
  local uid="$(rt_geteuid)"
  local domain="gui/${uid}"
  local i=1
  for (( i = 1; i <= ${#LAUNCH_AGENT_LABELS[@]}; i++ )); do
    local label="${LAUNCH_AGENT_LABELS[$i]}"
    local plist_path="${LAUNCH_AGENT_PLISTS[$i]}"

    if (( DRY_RUN )); then
      execute --step "stop-launch-agents" -- launchctl bootout "$domain" "$plist_path"
      continue
    fi

    is_launch_agent_loaded "$uid" "$label"
    local loaded_rc=$?
    if (( loaded_rc == 2 )); then
      return 1
    elif (( loaded_rc == 1 )); then
      log_out "[skip] LaunchAgent already unloaded: ${label}"
      continue
    fi

    local -a bootout_args=()
    if [[ -e "$plist_path" ]]; then
      bootout_args=("$domain" "$plist_path")
    else
      bootout_args=("${domain}/${label}")
    fi

    execute --step "stop-launch-agents" --capture --no-check -- launchctl bootout "${bootout_args[@]}"
    if (( CMD_RC != 0 )); then
      local bootout_rc="$CMD_RC"
      local bootout_detail="$(trim_text "$CMD_STDERR")"
      [[ -z "$bootout_detail" ]] && bootout_detail="$(trim_text "$CMD_STDOUT")"
      is_launch_agent_loaded "$uid" "$label"
      local recheck_rc=$?
      if (( recheck_rc == 0 || recheck_rc == 2 )); then
        fail_step "stop-launch-agents" \
          "Failed to bootout LaunchAgent ${label}: ${bootout_detail}" \
          "$bootout_rc" \
          "Try logging out and back in, or inspect \`launchctl print\`."
        return $?
      fi
    fi
    log_out "[ok] Stopped LaunchAgent: ${label}"
  done
  return 0
}

reload_launch_agents() {
  local uid="$(rt_geteuid)"
  local domain="gui/${uid}"
  local i=1
  for (( i = 1; i <= ${#LAUNCH_AGENT_LABELS[@]}; i++ )); do
    local label="${LAUNCH_AGENT_LABELS[$i]}"
    local plist_path="${LAUNCH_AGENT_PLISTS[$i]}"

    if (( DRY_RUN )); then
      execute --step "reload-launch-agents" -- launchctl bootstrap "$domain" "$plist_path"
      continue
    fi

    if [[ ! -e "$plist_path" ]]; then
      fail_step "reload-launch-agents" \
        "LaunchAgent plist not found: ${plist_path}" \
        "" \
        "Verify that the Mozc package installed cleanly."
      return $?
    fi

    is_launch_agent_loaded "$uid" "$label"
    local loaded_rc=$?
    if (( loaded_rc == 2 )); then
      return 1
    elif (( loaded_rc == 0 )); then
      execute --step "reload-launch-agents" --capture --no-check -- launchctl bootout "$domain" "$plist_path"
    fi

    execute --step "reload-launch-agents" --capture \
      --hint "Verify plist permissions and ensure you are running in a GUI session." \
      -- launchctl bootstrap "$domain" "$plist_path" || return $?
    log_out "[ok] Loaded LaunchAgent: ${label}"
  done
  return 0
}

list_running_mozc_processes() {
  local uid="$1"
  RUNNING_MOZC_PIDS=()
  RUNNING_MOZC_NAMES=()

  execute --step "process-list" --capture --readonly \
    --hint "Ensure \`ps\` can inspect your current user's processes." \
    -- ps -u "$uid" -o pid=,comm= || return $?

  local raw_line=""
  for raw_line in "${(@f)CMD_STDOUT}"; do
    local line="$(trim_text "$raw_line")"
    [[ -z "$line" ]] && continue
    local pid="${line%%[[:space:]]*}"
    local rest="${line#"$pid"}"
    local comm="$(trim_text "$rest")"
    [[ -z "$pid" || ! "$pid" =~ '^[0-9]+$' || -z "$comm" ]] && continue
    local proc_name="${comm:t}"
    if (( ${MOZC_PROCESS_NAMES[(Ie)$proc_name]} > 0 )); then
      RUNNING_MOZC_PIDS+=("$pid")
      RUNNING_MOZC_NAMES+=("$proc_name")
    fi
  done
  return 0
}

terminate_mozc_processes() {
  local timeout_sec="${1:-5.0}"
  local poll_interval_sec="${2:-0.2}"

  if (( DRY_RUN )); then
    log_out "[dry-run] Terminate running Mozc processes: ${(j:, :)MOZC_PROCESS_NAMES}"
    return 0
  fi

  local uid="$(rt_geteuid)"
  list_running_mozc_processes "$uid" || return $?
  if (( ${#RUNNING_MOZC_PIDS[@]} == 0 )); then
    log_out "[skip] No running Mozc processes found."
    return 0
  fi

  local i=1
  for (( i = 1; i <= ${#RUNNING_MOZC_PIDS[@]}; i++ )); do
    local pid="${RUNNING_MOZC_PIDS[$i]}"
    local name="${RUNNING_MOZC_NAMES[$i]}"
    log_out "[stop] Sending SIGTERM to ${name} (pid=${pid})"
    local kill_err=""
    if ! kill_err="$(rt_kill_pid "$pid" TERM 2>&1)"; then
      if [[ "${kill_err:l}" == *"no such process"* ]]; then
        continue
      fi
      fail_step "stop-processes" \
        "Failed to stop ${name} (pid=${pid}): ${kill_err}" \
        "" \
        "Close the Mozc process manually and retry."
      return $?
    fi
  done

  typeset -F now_ts="$(rt_now)"
  typeset -F deadline=$(( now_ts + timeout_sec ))
  while true; do
    list_running_mozc_processes "$uid" || return $?
    if (( ${#RUNNING_MOZC_PIDS[@]} == 0 )); then
      log_out "[ok] All Mozc processes terminated."
      return 0
    fi
    now_ts="$(rt_now)"
    if (( now_ts >= deadline )); then
      local -a desc=()
      for (( i = 1; i <= ${#RUNNING_MOZC_PIDS[@]}; i++ )); do
        desc+=("${RUNNING_MOZC_NAMES[$i]}(pid=${RUNNING_MOZC_PIDS[$i]})")
      done
      fail_step "stop-processes" \
        "Timed out waiting for Mozc processes to exit: ${(j:, :)desc}" \
        "" \
        "Switch input source away from Mozc or quit Mozc dialogs, then retry."
      return $?
    fi
    rt_sleep "$poll_interval_sec"
  done
}

remove_system_installation() {
  execute --step "remove-system-files" \
    --hint "Verify sudo privileges and retry." \
    -- sudo rm -rf "${SYSTEM_INSTALL_PATHS[@]}" || return $?

  if (( DRY_RUN )); then
    execute --step "forget-receipt" -- sudo pkgutil --forget "$PACKAGE_RECEIPT_ID"
    return 0
  fi

  execute --step "check-receipt" --capture --no-check --readonly -- pkgutil --pkg-info "$PACKAGE_RECEIPT_ID"
  if (( CMD_RC == 0 )); then
    execute --step "forget-receipt" \
      --hint "Verify sudo privileges and retry." \
      -- sudo pkgutil --forget "$PACKAGE_RECEIPT_ID" || return $?
    log_out "[ok] Forgot package receipt: ${PACKAGE_RECEIPT_ID}"
  else
    log_out "[skip] Package receipt not present: ${PACKAGE_RECEIPT_ID}"
  fi
  return 0
}

remove_quarantine() {
  local pkg_path="$1"

  if (( DRY_RUN )); then
    execute --step "remove-quarantine" -- xattr -d com.apple.quarantine "$pkg_path"
    return 0
  fi

  execute --step "check-quarantine" --capture --no-check --readonly -- xattr -p com.apple.quarantine "$pkg_path"
  if (( CMD_RC == 0 )); then
    execute --step "remove-quarantine" --capture \
      --hint "Check file permissions on the .pkg file." \
      -- xattr -d com.apple.quarantine "$pkg_path" || return $?
    log_out "[ok] Removed com.apple.quarantine from ${pkg_path}"
    return 0
  fi

  if [[ "$CMD_STDERR" == *"No such xattr"* || "$CMD_STDERR" == *"No such attribute"* ]]; then
    log_out "[skip] No quarantine attribute on ${pkg_path}"
    return 0
  fi

  local detail="$(trim_text "$CMD_STDERR")"
  [[ -z "$detail" ]] && detail="$(trim_text "$CMD_STDOUT")"
  fail_step "check-quarantine" \
    "Failed to inspect quarantine attribute on ${pkg_path}: ${detail}" \
    "$CMD_RC" \
    "Verify that the .pkg path is readable."
  return $?
}

register_input_source() {
  local mozc_bin="${MOZC_APP_PATH}/Contents/MacOS/Mozc"
  if (( ! DRY_RUN )) && [[ ! -e "$mozc_bin" ]]; then
    fail_step "register-input-source" \
      "Mozc executable not found: ${mozc_bin}" \
      "" \
      "Confirm the package installed /Library/Input Methods/Mozc.app properly."
    return $?
  fi

  execute --step "register-input-source" --capture \
    --hint "Ensure you are running in a macOS GUI login session as a non-root user." \
    -- "$mozc_bin" --register_input_source || return $?
  if (( ! DRY_RUN )); then
    log_out "[ok] Registered Mozc input source."
  fi
  return 0
}

find_user_data_paths() {
  local home_dir="$1"
  FOUND_USER_DATA_PATHS=()

  local candidate=""
  for candidate in \
    "${home_dir}/Library/Application Support/Mozc" \
    "${home_dir}/Library/Logs/Mozc"
  do
    if [[ -e "$candidate" || -L "$candidate" ]]; then
      FOUND_USER_DATA_PATHS+=("$candidate")
    fi
  done

  local -a pref_matches=("${home_dir}/Library/Preferences/org.mozc."*(N))
  if (( ${#pref_matches[@]} > 0 )); then
    pref_matches=(${(o)pref_matches})
    FOUND_USER_DATA_PATHS+=("${pref_matches[@]}")
  fi
  return 0
}

remove_path() {
  local target="$1"
  if [[ -L "$target" || -f "$target" ]]; then
    rm -f -- "$target"
  elif [[ -d "$target" ]]; then
    rm -rf -- "$target"
  fi
}

# --- Package acquisition ---

resolve_git_branch() {
  execute --step "git-branch" --cwd "$REPO_ROOT" --capture --readonly \
    --hint "Specify the target branch explicitly with --branch <BRANCH> or --run-id <ID>." \
    -- git rev-parse --abbrev-ref HEAD || return $?

  local branch="$(trim_text "$CMD_STDOUT")"
  if [[ -z "$branch" || "$branch" == "HEAD" ]]; then
    fail_step "git-branch" \
      "Repository is in detached HEAD state; cannot auto-detect branch." \
      "" \
      "Specify --branch <BRANCH> or --run-id <ID>."
    return $?
  fi
  RESOLVED_GIT_BRANCH="$branch"
  return 0
}

acquire_pkg_local_build() {
  local arch_arg="$1"
  local rebuild_qt="$2"
  local host_arch="$3"

  local src_dir="${REPO_ROOT}/src"
  if (( ! DRY_RUN )) && [[ ! -d "$src_dir" ]]; then
    fail_step "local-build" \
      "Mozc source directory not found: ${src_dir}" \
      "" \
      "Run this script from inside the mozc-custom repository."
    return $?
  fi

  resolve_arch "$arch_arg" "$host_arch" || return $?
  local macos_cpus="$RESOLVED_MACOS_CPUS"
  local -a required_archs=("${RESOLVED_REQUIRED_ARCHS[@]}")

  if (( DRY_RUN )); then
    log_out "[dry-run] Verify build prerequisites: Xcode.app, bazelisk, cmake"
  else
    CHECK_NAMES=()
    CHECK_OKS=()
    CHECK_DETAILS=()
    CHECK_HINTS=()
    collect_build_prerequisites
    ensure_prerequisites "build-prerequisites" || return $?
  fi

  execute --step "update-deps" --cwd "$src_dir" \
    --hint "Check network connectivity and Bazelisk configuration." \
    -- bazelisk run "${BAZEL_MACOS_REPO_ENV_FLAGS[@]}" "$HERMETIC_PYTHON_TARGET" -- "${src_dir}/build_tools/update_deps.py" --nondk || return $?

  should_skip_qt_build "$src_dir" "$rebuild_qt" "${required_archs[@]}" || return $?
  if (( QT_SKIP_BUILD )); then
    log_out "[skip] Qt build: ${QT_SKIP_REASON}"
  else
    log_out "[build] Qt build required: ${QT_SKIP_REASON}"
    execute --step "build-qt" --cwd "$src_dir" \
      --hint "Verify Xcode.app, cmake, and available disk space." \
      -- bazelisk run "${BAZEL_MACOS_REPO_ENV_FLAGS[@]}" "$HERMETIC_PYTHON_TARGET" -- \
      "${src_dir}/build_tools/build_qt.py" --release --confirm_license "--macos_cpus=${macos_cpus}" || return $?
  fi

  execute --step "bazel-build" --cwd "$src_dir" \
    --hint "Check Bazel output above for compilation or signing errors." \
    -- bazelisk build "${BAZEL_MACOS_REPO_ENV_FLAGS[@]}" package --config release_build "--macos_cpus=${macos_cpus}" || return $?

  local pkg_path="${src_dir}/bazel-bin/mac/Mozc.pkg"
  if (( ! DRY_RUN )) && [[ ! -f "$pkg_path" ]]; then
    fail_step "bazel-build" \
      "Expected package was not generated: ${pkg_path}" \
      "" \
      "Inspect the bazelisk build output above."
    return $?
  fi

  ACQUIRED_PKG_PATH="$pkg_path"
  ACQUIRED_CLEANUP_DIR=""
  return 0
}

acquire_pkg_from_ci() {
  local branch="$1"
  local run_id="$2"
  local artifact="$3"
  local host_arch="$4"

  local auto_hint=""
  if [[ "$host_arch" == "arm64" ]]; then
    auto_hint="Mozc_arm64.pkg/Mozc_universal_binary.pkg"
  else
    auto_hint="Mozc_intel64.pkg/Mozc_universal_binary.pkg"
  fi

  if (( DRY_RUN )); then
    execute --step "ci-prerequisites" -- gh auth status
    local resolved_run_id="${run_id:-<run_id>}"
    if [[ -z "$run_id" ]]; then
      local resolved_branch="$branch"
      if [[ -z "$resolved_branch" ]]; then
        resolve_git_branch || return $?
        resolved_branch="$RESOLVED_GIT_BRANCH"
      fi
      execute --step "ci-run-list" --cwd "$REPO_ROOT" -- \
        gh run list \
        --workflow "$CI_WORKFLOW_FILE" \
        --branch "$resolved_branch" \
        --status success \
        --limit 1 \
        --json databaseId,headSha,headBranch,displayTitle,createdAt \
        --jq 'if length == 0 then empty else .[0] | (.databaseId | tostring), (.headBranch // ""), (.headSha // ""), (.displayTitle // "") end'
    fi
    execute --step "ci-artifacts" --cwd "$REPO_ROOT" -- \
      gh api "repos/{owner}/{repo}/actions/runs/${resolved_run_id}/artifacts?per_page=100" \
      --jq '.artifacts[] | select(.expired | not) | .name'
    local artifact_placeholder="${artifact:-<auto:${auto_hint}>}"
    local download_dir="${REPO_ROOT}/tmp/mac-install-${resolved_run_id}"
    execute --step "ci-download" --cwd "$REPO_ROOT" -- \
      gh run download "$resolved_run_id" -n "$artifact_placeholder" -D "$download_dir"
    ACQUIRED_PKG_PATH="${download_dir}/Mozc.pkg"
    ACQUIRED_CLEANUP_DIR="$download_dir"
    return 0
  fi

  CHECK_NAMES=()
  CHECK_OKS=()
  CHECK_DETAILS=()
  CHECK_HINTS=()
  collect_ci_prerequisites
  ensure_prerequisites "ci-prerequisites" || return $?

  local resolved_run_id="$run_id"
  if [[ -z "$resolved_run_id" ]]; then
    local resolved_branch="$branch"
    if [[ -z "$resolved_branch" ]]; then
      resolve_git_branch || return $?
      resolved_branch="$RESOLVED_GIT_BRANCH"
    fi
    execute --step "ci-run-list" --cwd "$REPO_ROOT" --capture --readonly \
      --hint "Ensure GitHub Actions has a successful ${CI_WORKFLOW_FILE} run on this branch." \
      -- gh run list \
      --workflow "$CI_WORKFLOW_FILE" \
      --branch "$resolved_branch" \
      --status success \
      --limit 1 \
      --json databaseId,headSha,headBranch,displayTitle,createdAt \
      --jq 'if length == 0 then empty else .[0] | (.databaseId | tostring), (.headBranch // ""), (.headSha // ""), (.displayTitle // "") end' || return $?

    local -a run_fields=("${(@f)CMD_STDOUT}")
    if (( ${#run_fields[@]} == 0 )) || [[ -z "${run_fields[1]:-}" ]]; then
      fail_step "ci-run-list" \
        "No successful '${CI_WORKFLOW_FILE}' run found on branch '${resolved_branch}'." \
        "" \
        "Start a run with: gh workflow run ${CI_WORKFLOW_FILE} --ref ${resolved_branch} (then retry after it succeeds), or specify --branch <BRANCH> / --run-id <ID>."
      return $?
    fi
    resolved_run_id="${run_fields[1]}"
    local head_branch="${run_fields[2]:-}"
    local head_sha="${run_fields[3]:-}"
    local display_title="${run_fields[4]:-}"
    log_out "[ci] Selected run ${resolved_run_id} (branch=${head_branch}, sha=${head_sha[1,10]}, title=${display_title})"
  fi

  execute --step "ci-artifacts" --cwd "$REPO_ROOT" --capture --readonly \
    --hint "Verify that run ID ${resolved_run_id} exists and you have read access." \
    -- gh api "repos/{owner}/{repo}/actions/runs/${resolved_run_id}/artifacts?per_page=100" \
    --jq '.artifacts[] | select(.expired | not) | .name' || return $?

  local -a available_artifacts=()
  local line=""
  for line in "${(@f)CMD_STDOUT}"; do
    line="$(trim_text "$line")"
    [[ -n "$line" ]] && available_artifacts+=("$line")
  done

  select_ci_artifact "$host_arch" "$artifact" "${available_artifacts[@]}" || return $?
  local selected_artifact="$SELECTED_ARTIFACT"
  log_out "[ci] Selected artifact: ${selected_artifact}"

  local download_dir="${REPO_ROOT}/tmp/mac-install-${resolved_run_id}"
  if [[ -e "$download_dir" ]]; then
    rm -rf -- "$download_dir"
  fi
  mkdir -p "$download_dir" || {
    fail_step "ci-download" "Failed to create temporary directory: ${download_dir}"
    return $?
  }

  local download_ok=0
  {
    execute --step "ci-download" --cwd "$REPO_ROOT" --capture \
      --hint "Verify network connectivity and artifact availability." \
      -- gh run download "$resolved_run_id" -n "$selected_artifact" -D "$download_dir" || return $?

    local -a pkg_files=("${download_dir}"/**/*.pkg(N.))
    pkg_files=(${(o)pkg_files})
    if (( ${#pkg_files[@]} != 1 )); then
      fail_step "ci-download" \
        "Expected exactly 1 .pkg file in artifact '${selected_artifact}', found ${#pkg_files[@]} under ${download_dir}." \
        "" \
        "Inspect the CI artifact contents."
      return $?
    fi

    ACQUIRED_PKG_PATH="${pkg_files[1]}"
    ACQUIRED_CLEANUP_DIR="$download_dir"
    download_ok=1
  } always {
    if (( ! download_ok )) && [[ -e "$download_dir" ]]; then
      rm -rf -- "$download_dir"
    fi
  }
  return 0
}

acquire_pkg_local_file() {
  local pkg_str="$1"
  if [[ "$pkg_str" == "~" ]]; then
    pkg_str="$HOME_DIR"
  elif [[ "$pkg_str" == "~/"* ]]; then
    pkg_str="${HOME_DIR}/${pkg_str#\~/}"
  fi
  local pkg_path="${pkg_str:A}"
  if [[ "${pkg_path:l}" != *.pkg ]]; then
    fail_step "pkg-validate" \
      "Expected a .pkg file, got: ${pkg_path}" \
      "" \
      "Provide a path to a macOS installer .pkg file."
    return $?
  fi
  if [[ ! -f "$pkg_path" ]]; then
    fail_step "pkg-validate" \
      "Package file does not exist: ${pkg_path}" \
      "" \
      "Verify the path passed to --pkg."
    return $?
  fi
  ACQUIRED_PKG_PATH="$pkg_path"
  ACQUIRED_CLEANUP_DIR=""
  return 0
}

# --- Verification ---

verify_installation() {
  local host_arch="$1"
  local after_install="${2:-0}"

  if (( DRY_RUN )); then
    local uid="$(rt_geteuid)"
    log_out "[dry-run] Verify installed files: ${(j:, :)SYSTEM_INSTALL_PATHS}"
    local binary=""
    for binary in "${VERIFY_BINARY_PATHS[@]}"; do
      log_out "[dry-run] $(format_cmd "" lipo -archs "$binary")"
    done
    log_out "[dry-run] $(format_cmd "" codesign --verify --deep --strict "$MOZC_APP_PATH")"
    log_out "[dry-run] Read version from ${MOZC_APP_PATH}/Contents/Info.plist"
    local label=""
    for label in "${LAUNCH_AGENT_LABELS[@]}"; do
      log_out "[dry-run] $(format_cmd "" launchctl print "gui/${uid}/${label}")"
    done
    return 0
  fi

  local -a failures=()
  local target_path=""
  for target_path in "${SYSTEM_INSTALL_PATHS[@]}"; do
    if [[ -e "$target_path" ]]; then
      log_out "[ok] Exists: ${target_path}"
    else
      failures+=("Missing required path: ${target_path}")
    fi
  done

  local binary=""
  for binary in "${VERIFY_BINARY_PATHS[@]}"; do
    if [[ ! -e "$binary" ]]; then
      failures+=("Missing binary: ${binary}")
      continue
    fi
    execute --step "verify-arch" --capture --no-check --readonly -- lipo -archs "$binary"
    if (( CMD_RC != 0 )); then
      failures+=("lipo -archs failed for ${binary}: $(trim_text "$CMD_STDERR")")
      continue
    fi
    local -a archs=(${=CMD_STDOUT})
    if (( ${archs[(Ie)$host_arch]} > 0 )); then
      log_out "[ok] Archs for ${binary:t}: ${(j: :)archs}"
    else
      failures+=("Binary ${binary} has archs [${(j:, :)archs}], missing host arch '${host_arch}'")
    fi
  done

  if [[ -e "$MOZC_APP_PATH" ]]; then
    execute --step "verify-codesign" --capture --no-check --readonly -- \
      codesign --verify --deep --strict "$MOZC_APP_PATH"
    if (( CMD_RC == 0 )); then
      log_out "[ok] Code signature verified: ${MOZC_APP_PATH}"
    else
      local cs_detail="$(trim_text "$CMD_STDERR")"
      [[ -z "$cs_detail" ]] && cs_detail="$(trim_text "$CMD_STDOUT")"
      failures+=("codesign verification failed for ${MOZC_APP_PATH}: ${cs_detail}")
    fi

    local info_plist_path="${MOZC_APP_PATH}/Contents/Info.plist"
    if [[ ! -f "$info_plist_path" ]]; then
      failures+=("Missing Info.plist: ${info_plist_path}")
    else
      local short_ver=""
      local bundle_ver=""
      execute --step "verify-version" --capture --no-check --readonly -- \
        "$PLIST_BUDDY" -c "Print :CFBundleShortVersionString" "$info_plist_path"
      if (( CMD_RC == 0 )); then
        short_ver="$(trim_text "$CMD_STDOUT")"
      fi
      execute --step "verify-version" --capture --no-check --readonly -- \
        "$PLIST_BUDDY" -c "Print :CFBundleVersion" "$info_plist_path"
      if (( CMD_RC == 0 )); then
        bundle_ver="$(trim_text "$CMD_STDOUT")"
      fi

      if [[ -z "$short_ver" && -z "$bundle_ver" ]]; then
        failures+=("Version keys missing in ${info_plist_path}")
      else
        log_out "[ok] Mozc version: CFBundleShortVersionString=${short_ver:-None}, CFBundleVersion=${bundle_ver:-None}"
      fi
    fi
  fi

  local uid="$(rt_geteuid)"
  local label=""
  for label in "${LAUNCH_AGENT_LABELS[@]}"; do
    local target="gui/${uid}/${label}"
    execute --step "verify-launch-agents" --capture --no-check --readonly -- launchctl print "$target"
    if (( CMD_RC == 0 )); then
      log_out "[ok] LaunchAgent loaded: ${target}"
    else
      local lc_detail="$(trim_text "$CMD_STDERR")"
      [[ -z "$lc_detail" ]] && lc_detail="$(trim_text "$CMD_STDOUT")"
      failures+=("LaunchAgent not loaded (${target}): ${lc_detail}")
    fi
  done

  if (( ${#failures[@]} > 0 )); then
    local -a bullet_lines=()
    local item=""
    for item in "${failures[@]}"; do
      bullet_lines+=("  - ${item}")
    done
    fail_step "verify" \
      "Installation verification failed:"$'\n'"${(F)bullet_lines}" \
      "" \
      "Re-run \`install --clean\` or inspect the failing items above."
    return $?
  fi

  log_out "[ok] All Mozc installation checks passed."
  if (( after_install )); then
    log_out "[info] Note: On first installation, or if Mozc does not appear in the menu bar immediately due to macOS InputMethodKit caching, please log out of macOS and log back in."
  fi
  return 0
}

# --- Subcommands ---

cmd_doctor() {
  check_common_guards || return $?
  local uid="$(rt_geteuid)"

  CHECK_NAMES=()
  CHECK_OKS=()
  CHECK_DETAILS=()
  CHECK_HINTS=()

  add_check_result "macOS" 1 "macOS ${GUARD_MAC_VER} (${GUARD_HOST_ARCH})" ""
  add_check_result "user" 1 "non-root (uid=${uid})" ""

  if [[ "$OPT_DOCTOR_MODE" == "all" || "$OPT_DOCTOR_MODE" == "build" ]]; then
    collect_build_prerequisites
  fi
  if [[ "$OPT_DOCTOR_MODE" == "all" || "$OPT_DOCTOR_MODE" == "ci" ]]; then
    collect_ci_prerequisites
  fi

  local has_failure=0
  local -a hints=()
  local i=1
  for (( i = 1; i <= ${#CHECK_NAMES[@]}; i++ )); do
    local status_label="NG"
    if [[ "${CHECK_OKS[$i]}" == "1" ]]; then
      status_label="OK"
    else
      has_failure=1
      if [[ -n "${CHECK_HINTS[$i]}" ]]; then
        hints+=("  - ${CHECK_NAMES[$i]}: ${CHECK_HINTS[$i]}")
      fi
    fi
    log_out "[${status_label}] ${CHECK_NAMES[$i]}: ${CHECK_DETAILS[$i]}"
  done

  if (( has_failure )); then
    log_out ""
    log_out "Remediation:"
    local h=""
    for h in "${hints[@]}"; do
      log_out "$h"
    done
    return 1
  fi

  log_out ""
  log_out "All diagnostic checks passed."
  return 0
}

cmd_verify() {
  check_common_guards || return $?
  verify_installation "$GUARD_HOST_ARCH" 0
}

cmd_uninstall() {
  check_common_guards || return $?
  DRY_RUN="$OPT_DRY_RUN"
  YES="$OPT_YES"

  stop_launch_agents || return $?
  terminate_mozc_processes || return $?
  remove_system_installation || return $?

  find_user_data_paths "$HOME_DIR"
  if (( ! OPT_PURGE_USER_DATA )); then
    log_out "[info] User data was preserved (pass --purge-user-data to remove):"
    if (( ${#FOUND_USER_DATA_PATHS[@]} > 0 )); then
      local p=""
      for p in "${FOUND_USER_DATA_PATHS[@]}"; do
        log_out "  - ${p}"
      done
    else
      log_out "  - ${HOME_DIR}/Library/Application Support/Mozc (not present)"
      log_out "  - ${HOME_DIR}/Library/Logs/Mozc (not present)"
      log_out "  - ${HOME_DIR}/Library/Preferences/org.mozc.* (not present)"
    fi
    return 0
  fi

  if (( ${#FOUND_USER_DATA_PATHS[@]} == 0 )); then
    log_out "[skip] No Mozc user data found to purge."
    return 0
  fi

  log_out "[info] User data targeted for deletion:"
  local p=""
  for p in "${FOUND_USER_DATA_PATHS[@]}"; do
    log_out "  - ${p}"
  done

  if (( DRY_RUN )); then
    for p in "${FOUND_USER_DATA_PATHS[@]}"; do
      log_out "[dry-run] rm -rf $(shell_quote "$p")"
    done
    return 0
  fi

  if (( ! YES )); then
    rt_confirm "Permanently delete the Mozc user data listed above?"
    local confirm_rc=$?
    if (( confirm_rc == 2 )); then
      return 1
    elif (( confirm_rc != 0 )); then
      log_out "[info] User data deletion cancelled; user data was preserved."
      return 0
    fi
  fi

  for p in "${FOUND_USER_DATA_PATHS[@]}"; do
    remove_path "$p" || return $?
    log_out "[ok] Removed user data: ${p}"
  done
  return 0
}

cmd_install() {
  check_common_guards || return $?
  DRY_RUN="$OPT_DRY_RUN"
  YES="$OPT_YES"

  local cleanup_dir=""
  local cmd_rc=0
  {
    if (( OPT_FROM_CI )); then
      acquire_pkg_from_ci "$OPT_BRANCH" "$OPT_RUN_ID" "$OPT_ARTIFACT" "$GUARD_HOST_ARCH"
      cmd_rc=$?
    elif [[ -n "$OPT_PKG" ]]; then
      acquire_pkg_local_file "$OPT_PKG"
      cmd_rc=$?
    else
      acquire_pkg_local_build "${OPT_ARCH:-host}" "$OPT_REBUILD_QT" "$GUARD_HOST_ARCH"
      cmd_rc=$?
    fi
    cleanup_dir="$ACQUIRED_CLEANUP_DIR"
    (( cmd_rc != 0 )) && return "$cmd_rc"

    local pkg_path="$ACQUIRED_PKG_PATH"

    stop_launch_agents || return $?
    terminate_mozc_processes || return $?

    if (( OPT_CLEAN )); then
      remove_system_installation || return $?
    fi

    remove_quarantine "$pkg_path" || return $?

    execute --step "installer" \
      --hint "Check sudo privileges and macOS installer output." \
      -- sudo installer -pkg "$pkg_path" -target / || return $?

    reload_launch_agents || return $?
    register_input_source || return $?
    verify_installation "$GUARD_HOST_ARCH" 1 || return $?
  } always {
    if [[ -n "$cleanup_dir" ]]; then
      if (( DRY_RUN )); then
        log_out "[dry-run] rm -rf $(shell_quote "$cleanup_dir")"
      elif [[ -e "$cleanup_dir" ]]; then
        rm -rf -- "$cleanup_dir"
        log_out "[ok] Cleaned up temporary directory: ${cleanup_dir}"
      fi
    fi
  }
  return 0
}

# --- CLI argument parsing ---

print_usage() {
  local sub="${1:-}"
  case "$sub" in
    install)
      cat <<'EOF'
Usage: mozc_install.sh install [OPTIONS]

Acquire Mozc.pkg (local build, CI, or local file) and install it.

Options:
  --arch host|arm64|x86_64|universal  Target architecture for local build (default: host)
  --rebuild-qt                        Force rebuilding Qt instead of reusing src/third_party/qt
  --from-ci                           Download the latest successful .pkg artifact from GitHub Actions
  --branch <BRANCH>                   Git branch for --from-ci (default: current Git branch)
  --run-id <ID>                       Specific GitHub Actions Run ID for --from-ci
  --artifact <NAME>                   Explicit GitHub Actions artifact name for --from-ci
  --pkg <PATH>                        Install an existing local .pkg file
  --clean                             Uninstall existing system Mozc files before installing
  --dry-run                           Print planned commands and steps without modifying the system
  -y, --yes                           Skip confirmation prompts
  -h, --help                          Show this help message
EOF
      ;;
    uninstall)
      cat <<'EOF'
Usage: mozc_install.sh uninstall [OPTIONS]

Remove system Mozc files, LaunchAgents, and package receipt.

Options:
  --purge-user-data  Also delete Mozc user data (Application Support, Logs, Preferences)
  --dry-run          Print planned commands and steps without modifying the system
  -y, --yes          Skip confirmation prompts
  -h, --help         Show this help message
EOF
      ;;
    verify)
      cat <<'EOF'
Usage: mozc_install.sh verify

Verify installed Mozc files, architectures, signature, version, and LaunchAgents.
EOF
      ;;
    doctor)
      cat <<'EOF'
Usage: mozc_install.sh doctor [--mode all|build|ci]

Diagnose macOS prerequisites for building or fetching CI artifacts.

Options:
  --mode all|build|ci  Diagnostic scope (default: all)
  -h, --help           Show this help message
EOF
      ;;
    *)
      cat <<'EOF'
Usage: mozc_install.sh <install|uninstall|verify|doctor> [OPTIONS]

Build, install, verify, diagnose, and uninstall Mozc on macOS.

Subcommands:
  install    Acquire Mozc.pkg (local build, CI, or local file) and install it.
  uninstall  Remove system Mozc files, LaunchAgents, and package receipt.
  verify     Verify installed Mozc files, architectures, signature, version, and LaunchAgents.
  doctor     Diagnose macOS prerequisites for building or fetching CI artifacts.

Run `mozc_install.sh <subcommand> --help` for subcommand options.
EOF
      ;;
  esac
}

cli_error() {
  print -r -- "mozc_install.sh: error: $1" >&2
  return 2
}

parse_and_validate_args() {
  PARSED_SUBCOMMAND=""
  OPT_FROM_CI=0
  OPT_PKG=""
  OPT_ARCH=""
  OPT_REBUILD_QT=0
  OPT_BRANCH=""
  OPT_RUN_ID=""
  OPT_ARTIFACT=""
  OPT_CLEAN=0
  OPT_DRY_RUN=0
  OPT_YES=0
  OPT_PURGE_USER_DATA=0
  OPT_DOCTOR_MODE="all"
  OPT_SHOW_HELP=0

  if (( $# == 0 )); then
    cli_error "a subcommand is required (install, uninstall, verify, doctor)."
    return $?
  fi

  case "$1" in
    -h|--help)
      OPT_SHOW_HELP=1
      return 0
      ;;
    install|uninstall|verify|doctor)
      PARSED_SUBCOMMAND="$1"
      shift
      ;;
    *)
      cli_error "unknown subcommand '$1' (choose from: install, uninstall, verify, doctor)."
      return $?
      ;;
  esac

  case "$PARSED_SUBCOMMAND" in
    install)
      while (( $# > 0 )); do
        case "$1" in
          -h|--help)
            OPT_SHOW_HELP=1
            return 0
            ;;
          --from-ci)
            OPT_FROM_CI=1
            shift
            ;;
          --pkg)
            (( $# < 2 )) && { cli_error "--pkg requires a value."; return $?; }
            OPT_PKG="$2"
            shift 2
            ;;
          --pkg=*)
            OPT_PKG="${1#--pkg=}"
            [[ -z "$OPT_PKG" ]] && { cli_error "--pkg requires a value."; return $?; }
            shift
            ;;
          --arch)
            (( $# < 2 )) && { cli_error "--arch requires a value."; return $?; }
            OPT_ARCH="$2"
            shift 2
            ;;
          --arch=*)
            OPT_ARCH="${1#--arch=}"
            shift
            ;;
          --rebuild-qt)
            OPT_REBUILD_QT=1
            shift
            ;;
          --branch)
            (( $# < 2 )) && { cli_error "--branch requires a value."; return $?; }
            OPT_BRANCH="$2"
            shift 2
            ;;
          --branch=*)
            OPT_BRANCH="${1#--branch=}"
            [[ -z "$OPT_BRANCH" ]] && { cli_error "--branch requires a value."; return $?; }
            shift
            ;;
          --run-id)
            (( $# < 2 )) && { cli_error "--run-id requires a value."; return $?; }
            OPT_RUN_ID="$2"
            shift 2
            ;;
          --run-id=*)
            OPT_RUN_ID="${1#--run-id=}"
            shift
            ;;
          --artifact)
            (( $# < 2 )) && { cli_error "--artifact requires a value."; return $?; }
            OPT_ARTIFACT="$2"
            shift 2
            ;;
          --artifact=*)
            OPT_ARTIFACT="${1#--artifact=}"
            [[ -z "$OPT_ARTIFACT" ]] && { cli_error "--artifact requires a value."; return $?; }
            shift
            ;;
          --clean)
            OPT_CLEAN=1
            shift
            ;;
          --dry-run)
            OPT_DRY_RUN=1
            shift
            ;;
          -y|--yes)
            OPT_YES=1
            shift
            ;;
          *)
            cli_error "unrecognized argument for install: $1"
            return $?
            ;;
        esac
      done

      if (( OPT_FROM_CI )) && [[ -n "$OPT_PKG" ]]; then
        cli_error "--from-ci cannot be combined with --pkg."
        return $?
      fi

      if [[ -n "$OPT_ARCH" ]]; then
        case "$OPT_ARCH" in
          host|arm64|x86_64|universal) ;;
          *)
            cli_error "invalid --arch value '${OPT_ARCH}' (choose from: host, arm64, x86_64, universal)."
            return $?
            ;;
        esac
      fi

      local is_local_build=0
      if (( ! OPT_FROM_CI )) && [[ -z "$OPT_PKG" ]]; then
        is_local_build=1
      fi

      if (( ! is_local_build )); then
        if [[ -n "$OPT_ARCH" ]]; then
          cli_error "--arch can only be used with local build (without --from-ci or --pkg)."
          return $?
        fi
        if (( OPT_REBUILD_QT )); then
          cli_error "--rebuild-qt can only be used with local build (without --from-ci or --pkg)."
          return $?
        fi
      fi

      if (( ! OPT_FROM_CI )); then
        if [[ -n "$OPT_BRANCH" ]]; then
          cli_error "--branch requires --from-ci."
          return $?
        fi
        if [[ -n "$OPT_RUN_ID" ]]; then
          cli_error "--run-id requires --from-ci."
          return $?
        fi
        if [[ -n "$OPT_ARTIFACT" ]]; then
          cli_error "--artifact requires --from-ci."
          return $?
        fi
      fi

      if (( OPT_FROM_CI )) && [[ -n "$OPT_BRANCH" && -n "$OPT_RUN_ID" ]]; then
        cli_error "--branch cannot be combined with --run-id."
        return $?
      fi

      if [[ -n "$OPT_RUN_ID" && ! "$OPT_RUN_ID" =~ '^[0-9]+$' ]]; then
        cli_error "--run-id must be a numeric GitHub Actions run ID."
        return $?
      fi
      ;;

    uninstall)
      while (( $# > 0 )); do
        case "$1" in
          -h|--help)
            OPT_SHOW_HELP=1
            return 0
            ;;
          --purge-user-data)
            OPT_PURGE_USER_DATA=1
            shift
            ;;
          --dry-run)
            OPT_DRY_RUN=1
            shift
            ;;
          -y|--yes)
            OPT_YES=1
            shift
            ;;
          *)
            cli_error "unrecognized argument for uninstall: $1"
            return $?
            ;;
        esac
      done
      ;;

    verify)
      while (( $# > 0 )); do
        case "$1" in
          -h|--help)
            OPT_SHOW_HELP=1
            return 0
            ;;
          *)
            cli_error "unrecognized argument for verify: $1"
            return $?
            ;;
        esac
      done
      ;;

    doctor)
      while (( $# > 0 )); do
        case "$1" in
          -h|--help)
            OPT_SHOW_HELP=1
            return 0
            ;;
          --mode)
            (( $# < 2 )) && { cli_error "--mode requires a value."; return $?; }
            OPT_DOCTOR_MODE="$2"
            shift 2
            ;;
          --mode=*)
            OPT_DOCTOR_MODE="${1#--mode=}"
            shift
            ;;
          *)
            cli_error "unrecognized argument for doctor: $1"
            return $?
            ;;
        esac
      done
      case "$OPT_DOCTOR_MODE" in
        all|build|ci) ;;
        *)
          cli_error "invalid --mode value '${OPT_DOCTOR_MODE}' (choose from: all, build, ci)."
          return $?
          ;;
      esac
      ;;
  esac

  return 0
}

main() {
  parse_and_validate_args "$@" || return $?
  if (( OPT_SHOW_HELP )); then
    print_usage "$PARSED_SUBCOMMAND"
    return 0
  fi

  case "$PARSED_SUBCOMMAND" in
    doctor) cmd_doctor ;;
    verify) cmd_verify ;;
    uninstall) cmd_uninstall ;;
    install) cmd_install ;;
    *)
      fail_step "cli" "Unknown subcommand: ${PARSED_SUBCOMMAND}"
      return $?
      ;;
  esac
}

if [[ "${ZSH_EVAL_CONTEXT:-}" != *:file* ]]; then
  main "$@"
  exit $?
fi
