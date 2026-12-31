#!/usr/bin/env bash
# Linux installation and management CLI for mozc-custom-linux.
#
# Supports local Bazel builds (with Android SDK/NDK env vars cleared),
# GitHub Actions (linux.yaml) artifact downloads, local .zip/directory archive
# installation, idempotent backup/atomic deployment/restore, Fcitx5 refresh,
# post-install verification, environment diagnostics, and safe uninstallation.
#
# Runs with standard Ubuntu bash (no Python or extra runtime dependencies).

set -uo pipefail

readonly CI_WORKFLOW_FILE="linux.yaml"

readonly -a BAZEL_ANDROID_ENV_VARS=(
  "ANDROID_HOME"
  "ANDROID_SDK_ROOT"
  "ANDROID_NDK_HOME"
)

readonly -a BAZEL_LINUX_REPO_ENV_FLAGS=(
  "--repo_env=ANDROID_HOME="
  "--repo_env=ANDROID_SDK_ROOT="
  "--repo_env=ANDROID_NDK_HOME="
)

readonly -a MOZC_BASE_PROCESS_NAMES=(
  "mozc_server"
  "mozc_tool"
  "mozc_renderer"
)

readonly -a MOZC_IBUS_PROCESS_NAMES=(
  "ibus-engine-mozc"
)

readonly GNOME_PREEDIT_EXT_UUID="mozc-floating-preedit@mozc-custom-linux"

readonly -a FCITX5_PKG_CONFIG_MODULES=(
  "Fcitx5Core"
  "Fcitx5Config"
  "Fcitx5Utils"
  "Fcitx5Module"
)

readonly -a QT6_PKG_CONFIG_MODULES=(
  "Qt6Core"
  "Qt6Gui"
  "Qt6Widgets"
)

readonly -a IBUS_PKG_CONFIG_MODULES=(
  "ibus-1.0"
  "glib-2.0"
  "gobject-2.0"
)

resolve_script_file() {
  local src="${BASH_SOURCE[0]}"
  local dir=""
  while [[ -L "$src" ]]; do
    dir="$(cd -P -- "$(dirname -- "$src")" && pwd)"
    src="$(readlink -- "$src")"
    [[ "$src" != /* ]] && src="${dir}/${src}"
  done
  dir="$(cd -P -- "$(dirname -- "$src")" && pwd)"
  printf '%s/%s\n' "$dir" "$(basename -- "$src")"
}

MOZC_SCRIPT_FILE="$(resolve_script_file)"

init_runtime_defaults() {
  local script_dir=""
  script_dir="$(dirname -- "$MOZC_SCRIPT_FILE")"
  REPO_ROOT="$(cd -P -- "${script_dir}/../.." && pwd)"
  HOME_DIR="${HOME}"
  INSTALL_ROOT=""
  STATE_DIR="/var/lib/mozc-custom-linux"
  PRIV_CMD="auto"

  DRY_RUN=0
  YES=0

  CMD_RC=0
  CMD_STDOUT=""
  CMD_STDERR=""

  PARSED_SUBCOMMAND=""
  OPT_TARGET="fcitx5"
  OPT_TARGET_EXPLICIT=0
  OPT_FROM_CI=0
  OPT_BRANCH=""
  OPT_RUN_ID=""
  OPT_ARTIFACTS=()
  OPT_ARCHIVE=""
  OPT_NO_SFRAME=0
  OPT_NO_RESTART=0
  OPT_DRY_RUN=0
  OPT_YES=0
  OPT_PURGE_USER_DATA=0
  OPT_DOCTOR_MODE="all"
  OPT_SHOW_HELP=0

  GUARD_HOST_ARCH=""
  GUARD_MULTIARCH=""
  RESOLVED_GIT_BRANCH=""

  ACQUIRED_CLEANUP_DIR=""
  INSTALL_SOURCE=""
  INSTALL_VERSION=""
  RESOLVED_VERIFY_TARGET=""

  STAGED_SRCS=()
  STAGED_DESTS=()
  STAGED_MODES=()

  FOUND_USER_DATA_PATHS=()
  RUNNING_MOZC_PIDS=()
  RUNNING_MOZC_NAMES=()

  CHECK_NAMES=()
  CHECK_STATUSES=()
  CHECK_DETAILS=()
  CHECK_HINTS=()
  CHECK_APT_PKGS=()
}

init_runtime_defaults

# --- Path and privilege helpers ---

sys_path() {
  local p="$1"
  if [[ -n "$INSTALL_ROOT" ]]; then
    printf '%s%s\n' "${INSTALL_ROOT%/}" "$p"
  else
    printf '%s\n' "$p"
  fi
}

get_state_dir() {
  if [[ "$STATE_DIR" == "/var/lib/mozc-custom-linux" && -n "$INSTALL_ROOT" ]]; then
    printf '%s/var/lib/mozc-custom-linux\n' "${INSTALL_ROOT%/}"
  else
    printf '%s\n' "$STATE_DIR"
  fi
}

get_priv_cmd() {
  if [[ "$PRIV_CMD" == "auto" ]]; then
    if [[ -n "$INSTALL_ROOT" ]]; then
      printf '\n'
    else
      printf 'sudo\n'
    fi
  else
    printf '%s\n' "$PRIV_CMD"
  fi
}

# --- Overridable runtime hooks (for unit testing) ---

rt_platform_system() {
  uname -s
}

rt_machine() {
  uname -m
}

rt_geteuid() {
  id -u
}

rt_which() {
  type -P -- "$1" 2>/dev/null
}

rt_read_os_release() {
  if [[ -r /etc/os-release ]]; then
    cat /etc/os-release
    return 0
  fi
  return 1
}

rt_multiarch() {
  local arch=""
  if rt_which dpkg-architecture >/dev/null 2>&1; then
    arch="$(dpkg-architecture -qDEB_HOST_MULTIARCH 2>/dev/null || true)"
    arch="$(trim_text "$arch")"
    if [[ -n "$arch" ]]; then
      printf '%s\n' "$arch"
      return 0
    fi
  fi
  if rt_which pkg-config >/dev/null 2>&1; then
    local libdir=""
    libdir="$(pkg-config --variable=libdir Fcitx5Core 2>/dev/null || true)"
    libdir="$(trim_text "$libdir")"
    if [[ -n "$libdir" && "$libdir" == /usr/lib/* ]]; then
      arch="${libdir#/usr/lib/}"
      arch="${arch%%/*}"
      if [[ -n "$arch" ]]; then
        printf '%s\n' "$arch"
        return 0
      fi
    fi
  fi
  local machine=""
  machine="$(rt_machine)"
  case "$machine" in
    x86_64) printf 'x86_64-linux-gnu\n' ;;
    aarch64|arm64) printf 'aarch64-linux-gnu\n' ;;
    *) printf '%s-linux-gnu\n' "$machine" ;;
  esac
  return 0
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
  if [[ -n "${EPOCHREALTIME:-}" ]]; then
    printf '%s\n' "$EPOCHREALTIME"
  else
    date +%s
  fi
}

rt_env_var() {
  local name="$1"
  printf '%s' "${!name-}"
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
  answer="${answer,,}"
  [[ "$answer" == "y" || "$answer" == "yes" ]]
}

rt_restart_fcitx5() {
  fcitx5 -r -d </dev/null >/dev/null 2>&1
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
      if mkdir -p "$tmp_dir" 2>/dev/null; then
        created_tmp_dir=1
      else
        tmp_dir="/tmp"
      fi
    fi
    local out_file=""
    local err_file=""
    out_file="$(mktemp "${tmp_dir}/.mozc-linux-install-out.XXXXXX")" || return 1
    err_file="$(mktemp "${tmp_dir}/.mozc-linux-install-err.XXXXXX")" || {
      rm -f -- "$out_file"
      return 1
    }

    # Wrap in subshell with explicit `exit $?` so aborted children (e.g.
    # fcitx5-remote SIGABRT when D-Bus is unavailable) do not print shell
    # signal notices to the parent stderr.
    if [[ -n "$cwd" ]]; then
      (
        cd "$cwd" || exit 1
        "${cmd[@]}"
        exit $?
      ) >"$out_file" 2>"$err_file"
      CMD_RC=$?
    else
      (
        "${cmd[@]}"
        exit $?
      ) >"$out_file" 2>"$err_file"
      CMD_RC=$?
    fi

    CMD_STDOUT="$(<"$out_file")"
    CMD_STDERR="$(<"$err_file")"

    rm -f -- "$out_file" "$err_file"
    if (( created_tmp_dir )); then
      rmdir "$tmp_dir" 2>/dev/null || true
    fi
  else
    if [[ -n "$cwd" ]]; then
      (
        cd "$cwd" || exit 1
        "${cmd[@]}"
      )
      CMD_RC=$?
    else
      "${cmd[@]}"
      CMD_RC=$?
    fi
  fi
  return 0
}

# --- Logging, quoting, and command execution helpers ---

log_out() {
  printf '%s\n' "$1"
}

fail_step() {
  local step="$1"
  local message="$2"
  local returncode="${3:-}"
  local hint="${4:-}"

  printf '[ERROR] Step '\''%s'\'' failed: %s\n' "$step" "$message" >&2
  if [[ -n "$returncode" ]]; then
    printf '  Exit code: %s\n' "$returncode" >&2
  fi
  if [[ -n "$hint" ]]; then
    printf '  Hint: %s\n' "$hint" >&2
  fi

  if [[ -n "$returncode" && "$returncode" =~ ^[0-9]+$ && "$returncode" -gt 0 ]]; then
    return "$returncode"
  fi
  return 1
}

shell_quote() {
  local arg="$1"
  if [[ -z "$arg" ]]; then
    printf "''"
    return 0
  fi
  if [[ "$arg" =~ ^[A-Za-z0-9_@%+=:,./-]+$ ]]; then
    printf '%s' "$arg"
    return 0
  fi
  local escaped="${arg//\'/\'\"\'\"\'}"
  printf "'%s'" "$escaped"
}

format_cmd() {
  local cwd="$1"
  shift
  local rendered=""
  local arg=""
  local quoted=""
  for arg in "$@"; do
    quoted="$(shell_quote "$arg")"
    if [[ -z "$rendered" ]]; then
      rendered="$quoted"
    else
      rendered="${rendered} ${quoted}"
    fi
  done
  if [[ -n "$cwd" ]]; then
    printf '(cd %s && %s)' "$(shell_quote "$cwd")" "$rendered"
  else
    printf '%s' "$rendered"
  fi
}

trim_text() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

join_by() {
  local sep="$1"
  shift
  local out=""
  local item=""
  for item in "$@"; do
    if [[ -z "$out" ]]; then
      out="$item"
    else
      out="${out}${sep}${item}"
    fi
  done
  printf '%s' "$out"
}

array_contains() {
  local needle="$1"
  shift
  local item=""
  for item in "$@"; do
    if [[ "$item" == "$needle" ]]; then
      return 0
    fi
  done
  return 1
}

to_millis() {
  local val="$1"
  val="$(trim_text "$val")"
  local sec="${val%%.*}"
  local frac=""
  if [[ "$val" == *.* ]]; then
    frac="${val#*.}"
  fi
  frac="${frac}000"
  frac="${frac:0:3}"
  sec="${sec:-0}"
  if [[ ! "$sec" =~ ^[0-9]+$ ]]; then
    sec="0"
  fi
  if [[ ! "$frac" =~ ^[0-9]+$ ]]; then
    frac="000"
  fi
  printf '%d\n' $(( 10#$sec * 1000 + 10#$frac ))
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
    local stderr_trimmed=""
    local stdout_trimmed=""
    stderr_trimmed="$(trim_text "$CMD_STDERR")"
    stdout_trimmed="$(trim_text "$CMD_STDOUT")"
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

priv_execute() {
  local -a exec_opts=()
  while (( $# > 0 )); do
    if [[ "$1" == "--" ]]; then
      shift
      break
    fi
    exec_opts+=("$1")
    shift
  done
  local priv=""
  priv="$(get_priv_cmd)"
  if [[ -n "$priv" ]]; then
    execute "${exec_opts[@]}" -- "$priv" "$@"
  else
    execute "${exec_opts[@]}" -- "$@"
  fi
}

# --- Guards, OS info, and version helpers ---

check_common_guards() {
  local system_name=""
  system_name="$(rt_platform_system)"
  if [[ "$system_name" != "Linux" ]]; then
    fail_step "guard" \
      "Unsupported platform '${system_name}'. Linux is required." \
      "" \
      "Run this script on a Linux desktop environment (e.g. Ubuntu)."
    return $?
  fi

  local uid=""
  uid="$(rt_geteuid)"
  if [[ "$uid" == "0" ]]; then
    fail_step "guard" \
      "Running directly as root (e.g. via sudo) is prohibited." \
      "" \
      "Run as your normal Linux user. This script invokes sudo internally only when writing to system directories."
    return $?
  fi

  GUARD_HOST_ARCH="$(rt_machine)"
  GUARD_MULTIARCH="$(resolve_multiarch)"
  return 0
}

resolve_multiarch() {
  local multiarch=""
  multiarch="$(rt_multiarch)"
  multiarch="$(trim_text "$multiarch")"
  if [[ -z "$multiarch" ]]; then
    local machine=""
    machine="$(rt_machine)"
    multiarch="${machine}-linux-gnu"
  fi
  printf '%s\n' "$multiarch"
}

read_os_pretty_name() {
  local content=""
  if ! content="$(rt_read_os_release 2>/dev/null)"; then
    printf 'Linux (unknown distribution)\n'
    return 0
  fi
  local line=""
  local pretty=""
  while IFS= read -r line; do
    if [[ "$line" == PRETTY_NAME=* ]]; then
      pretty="${line#PRETTY_NAME=}"
      pretty="${pretty#\"}"
      pretty="${pretty%\"}"
      pretty="${pretty#\'}"
      pretty="${pretty%\'}"
      break
    fi
  done <<< "$content"
  if [[ -n "$pretty" ]]; then
    printf '%s\n' "$pretty"
  else
    printf 'Linux (unknown distribution)\n'
  fi
}

read_repo_version() {
  local ver_file="${REPO_ROOT}/src/version.bzl"
  if [[ ! -f "$ver_file" ]]; then
    printf 'unknown\n'
    return 0
  fi
  local major="" minor="" build_oss="" build="" revision=""
  local line=""
  while IFS= read -r line; do
    line="$(trim_text "$line")"
    case "$line" in
      MAJOR\ =*)
        major="$(trim_text "${line#MAJOR =}")"
        ;;
      MINOR\ =*)
        minor="$(trim_text "${line#MINOR =}")"
        ;;
      BUILD_OSS\ =*)
        build_oss="$(trim_text "${line#BUILD_OSS =}")"
        ;;
      BUILD\ =*)
        build="$(trim_text "${line#BUILD =}")"
        ;;
      REVISION\ =*)
        revision="$(trim_text "${line#REVISION =}")"
        ;;
    esac
  done < "$ver_file"

  if [[ "$build" == "BUILD_OSS" || -z "$build" ]]; then
    build="$build_oss"
  fi
  if [[ "$major" =~ ^[0-9]+$ && "$minor" =~ ^[0-9]+$ && "$build" =~ ^[0-9]+$ && "$revision" =~ ^[0-9]+$ ]]; then
    local linux_rev=$(( 10#$revision + 2 ))
    printf '%s.%s.%s.%s\n' "$major" "$minor" "$build" "$linux_rev"
  else
    printf 'unknown\n'
  fi
}

compute_sha256() {
  local file_path="$1"
  if [[ ! -f "$file_path" ]]; then
    printf '\n'
    return 1
  fi
  execute --step "sha256" --capture --no-check --readonly -- sha256sum -- "$file_path"
  if (( CMD_RC != 0 )); then
    printf '\n'
    return 1
  fi
  local hash="${CMD_STDOUT%%[[:space:]]*}"
  printf '%s\n' "$hash"
  return 0
}

# --- Prerequisite checks and doctor diagnostics ---

reset_checks() {
  CHECK_NAMES=()
  CHECK_STATUSES=()
  CHECK_DETAILS=()
  CHECK_HINTS=()
  CHECK_APT_PKGS=()
}

add_check_result() {
  local name="$1"
  local status="$2"
  local detail="$3"
  local hint="${4:-}"
  local apt_pkgs="${5:-}"
  CHECK_NAMES+=("$name")
  CHECK_STATUSES+=("$status")
  CHECK_DETAILS+=("$detail")
  CHECK_HINTS+=("$hint")
  CHECK_APT_PKGS+=("$apt_pkgs")
}

check_pkg_config_group() {
  local label="$1"
  local apt_pkgs="$2"
  shift 2
  local -a modules=("$@")

  if ! rt_which pkg-config >/dev/null 2>&1; then
    add_check_result \
      "$label" \
      "NG" \
      "skipped because pkg-config is not installed" \
      "Install pkg-config and development packages" \
      "pkg-config ${apt_pkgs}"
    return 0
  fi

  local -a missing=()
  local -a versions=()
  local mod=""
  for mod in "${modules[@]}"; do
    execute --step "doctor" --capture --no-check --readonly -- pkg-config --exists "$mod"
    if (( CMD_RC == 0 )); then
      execute --step "doctor" --capture --no-check --readonly -- pkg-config --modversion "$mod"
      local ver=""
      ver="$(trim_text "$CMD_STDOUT")"
      versions+=("${mod}=${ver:-ok}")
    else
      missing+=("$mod")
    fi
  done

  if (( ${#missing[@]} == 0 )); then
    add_check_result "$label" "OK" "$(join_by ', ' "${versions[@]}")" "" ""
  else
    add_check_result \
      "$label" \
      "NG" \
      "missing pkg-config modules: $(join_by ', ' "${missing[@]}")" \
      "" \
      "$apt_pkgs"
  fi
  return 0
}

collect_common_environment_checks() {
  local uid=""
  uid="$(rt_geteuid)"
  local os_pretty=""
  os_pretty="$(read_os_pretty_name)"

  add_check_result "OS / Arch" "OK" "${os_pretty} (${GUARD_HOST_ARCH}, multiarch=${GUARD_MULTIARCH})" "" ""
  add_check_result "user" "OK" "non-root (uid=${uid})" "" ""

  local session_type="" desktop="" wayland_disp="" x_disp=""
  session_type="$(rt_env_var XDG_SESSION_TYPE)"
  desktop="$(rt_env_var XDG_CURRENT_DESKTOP)"
  wayland_disp="$(rt_env_var WAYLAND_DISPLAY)"
  x_disp="$(rt_env_var DISPLAY)"

  if [[ -n "$session_type" || -n "$desktop" || -n "$wayland_disp" || -n "$x_disp" ]]; then
    local -a sess_parts=()
    [[ -n "$session_type" ]] && sess_parts+=("type=${session_type}")
    [[ -n "$desktop" ]] && sess_parts+=("desktop=${desktop}")
    [[ -n "$wayland_disp" ]] && sess_parts+=("WAYLAND_DISPLAY=${wayland_disp}")
    [[ -n "$x_disp" ]] && sess_parts+=("DISPLAY=${x_disp}")
    add_check_result "desktop session" "OK" "$(join_by ', ' "${sess_parts[@]}")" "" ""
  else
    add_check_result "desktop session" "INFO" "headless / no GUI session variables detected" "" ""
  fi

  local fcitx5_path=""
  if fcitx5_path="$(rt_which fcitx5)" && [[ -n "$fcitx5_path" ]]; then
    execute --step "doctor" --capture --no-check --readonly -- fcitx5 --version
    local fcitx5_ver=""
    fcitx5_ver="$(trim_text "$CMD_STDOUT")"
    fcitx5_ver="${fcitx5_ver%%$'\n'*}"
    add_check_result "fcitx5" "OK" "${fcitx5_ver:-installed} (${fcitx5_path})" "" ""
  else
    add_check_result "fcitx5" "NG" "not found in PATH" "" "fcitx5 fcitx5-mozc"
  fi

  local fcitx5_remote_path=""
  if fcitx5_remote_path="$(rt_which fcitx5-remote)" && [[ -n "$fcitx5_remote_path" ]]; then
    execute --step "doctor" --capture --no-check --readonly -- fcitx5-remote --check
    if (( CMD_RC == 0 )); then
      add_check_result "fcitx5-remote" "OK" "fcitx5 daemon is running (${fcitx5_remote_path})" "" ""
    else
      add_check_result "fcitx5-remote" "INFO" "installed (${fcitx5_remote_path}), daemon not running or D-Bus unavailable" "" ""
    fi
  else
    add_check_result "fcitx5-remote" "NG" "not found in PATH" "" "fcitx5"
  fi

  local gtk_im="" qt_im="" xmod=""
  gtk_im="$(rt_env_var GTK_IM_MODULE)"
  qt_im="$(rt_env_var QT_IM_MODULE)"
  xmod="$(rt_env_var XMODIFIERS)"

  local im_summary="GTK_IM_MODULE=${gtk_im:-<unset>}, QT_IM_MODULE=${qt_im:-<unset>}, XMODIFIERS=${xmod:-<unset>}"
  if [[ ( "$gtk_im" == "fcitx" || "$gtk_im" == "fcitx5" ) && \
        ( "$qt_im" == "fcitx" || "$qt_im" == "fcitx5" ) && \
        ( "$xmod" == "@im=fcitx" || "$xmod" == "@im=fcitx5" ) ]]; then
    add_check_result "IM env vars" "OK" "$im_summary" "" ""
  else
    add_check_result \
      "IM env vars" \
      "WARN" \
      "${im_summary} (recommended for X11/XWayland: GTK_IM_MODULE=fcitx QT_IM_MODULE=fcitx XMODIFIERS=@im=fcitx; note: Wayland GNOME may work without GTK_IM_MODULE)" \
      "" \
      ""
  fi
}

collect_build_prerequisites() {
  local target="${1:-all}"

  local bazelisk_path=""
  if bazelisk_path="$(rt_which bazelisk)" && [[ -n "$bazelisk_path" ]]; then
    add_check_result "bazelisk" "OK" "$bazelisk_path" "" ""
  else
    add_check_result \
      "bazelisk" \
      "NG" \
      "not found in PATH" \
      "Install bazelisk (e.g. curl -fsSL -o ~/.local/bin/bazelisk https://github.com/bazelbuild/bazelisk/releases/latest/download/bazelisk-linux-amd64 && chmod +x ~/.local/bin/bazelisk)" \
      ""
  fi

  local cxx_path=""
  if cxx_path="$(rt_which g++)" && [[ -n "$cxx_path" ]]; then
    add_check_result "C++ compiler" "OK" "$cxx_path" "" ""
  elif cxx_path="$(rt_which clang++)" && [[ -n "$cxx_path" ]]; then
    add_check_result "C++ compiler" "OK" "$cxx_path" "" ""
  else
    add_check_result "C++ compiler" "NG" "neither g++ nor clang++ found in PATH" "" "build-essential"
  fi

  local pkgcfg_path=""
  if pkgcfg_path="$(rt_which pkg-config)" && [[ -n "$pkgcfg_path" ]]; then
    add_check_result "pkg-config" "OK" "$pkgcfg_path" "" ""
  else
    add_check_result "pkg-config" "NG" "not found in PATH" "" "pkg-config"
  fi

  if [[ "$target" == "all" || "$target" == "fcitx5" || "$target" == "package" ]]; then
    check_pkg_config_group \
      "Fcitx5 dev (pkg-config)" \
      "fcitx5-modules-dev libfcitx5core-dev libfcitx5config-dev libfcitx5utils-dev" \
      "${FCITX5_PKG_CONFIG_MODULES[@]}"
  fi

  check_pkg_config_group \
    "Qt6 dev (pkg-config)" \
    "qt6-base-dev" \
    "${QT6_PKG_CONFIG_MODULES[@]}"

  if [[ "$target" == "all" || "$target" == "ibus" || "$target" == "package" ]]; then
    check_pkg_config_group \
      "IBus dev (pkg-config)" \
      "libibus-1.0-dev" \
      "${IBUS_PKG_CONFIG_MODULES[@]}"
  fi

  if [[ "$target" == "package" ]]; then
    local unzip_path=""
    if unzip_path="$(rt_which unzip)" && [[ -n "$unzip_path" ]]; then
      add_check_result "unzip" "OK" "$unzip_path" "" ""
    else
      add_check_result "unzip" "NG" "not found in PATH" "" "unzip"
    fi
  fi

  local -a set_android=()
  local var="" val=""
  for var in "${BAZEL_ANDROID_ENV_VARS[@]}"; do
    val="$(rt_env_var "$var")"
    if [[ -n "$val" ]]; then
      set_android+=("${var}=${val}")
    fi
  done
  if (( ${#set_android[@]} > 0 )); then
    add_check_result \
      "Android env vars" \
      "INFO" \
      "$(join_by ', ' "${set_android[@]}") (automatically cleared during install)" \
      "" \
      ""
  fi
}

collect_ci_prerequisites() {
  local gh_path=""
  if gh_path="$(rt_which gh)" && [[ -n "$gh_path" ]]; then
    add_check_result "gh" "OK" "$gh_path" "" ""
    execute --step "doctor" --capture --no-check --readonly -- gh auth status --active
    if (( CMD_RC != 0 )); then
      local lower_err="${CMD_STDERR,,}"
      if [[ "$lower_err" == *"unknown flag"* && "$lower_err" == *"--active"* ]]; then
        execute --step "doctor" --capture --no-check --readonly -- gh auth status
      fi
    fi
    if (( CMD_RC == 0 )); then
      add_check_result "gh auth" "OK" "authenticated" "" ""
    else
      local detail=""
      detail="$(trim_text "$CMD_STDERR")"
      [[ -z "$detail" ]] && detail="$(trim_text "$CMD_STDOUT")"
      [[ -z "$detail" ]] && detail="not authenticated"
      detail="${detail%%$'\n'*}"
      add_check_result "gh auth" "NG" "$detail" "gh auth login" ""
    fi
  else
    add_check_result "gh" "NG" "not found in PATH" "Install GitHub CLI (gh): https://cli.github.com/" ""
    add_check_result "gh auth" "NG" "skipped because gh is not installed" "gh auth login" ""
  fi

  local unzip_path=""
  if unzip_path="$(rt_which unzip)" && [[ -n "$unzip_path" ]]; then
    add_check_result "unzip" "OK" "$unzip_path" "" ""
  else
    add_check_result "unzip" "NG" "not found in PATH" "" "unzip"
  fi
}

collect_remediation_lines() {
  REMEDIATION_LINES=()
  local -a apt_pkgs=()
  local -a other_hints=()
  local i=0
  for (( i = 0; i < ${#CHECK_NAMES[@]}; i++ )); do
    if [[ "${CHECK_STATUSES[$i]}" != "NG" ]]; then
      continue
    fi
    if [[ -n "${CHECK_APT_PKGS[$i]}" ]]; then
      local pkg=""
      for pkg in ${CHECK_APT_PKGS[$i]}; do
        if (( ${#apt_pkgs[@]} == 0 )) || ! array_contains "$pkg" "${apt_pkgs[@]}"; then
          apt_pkgs+=("$pkg")
        fi
      done
    fi
    if [[ -n "${CHECK_HINTS[$i]}" ]]; then
      if (( ${#other_hints[@]} == 0 )) || ! array_contains "${CHECK_HINTS[$i]}" "${other_hints[@]}"; then
        other_hints+=("${CHECK_HINTS[$i]}")
      fi
    fi
  done

  if (( ${#apt_pkgs[@]} > 0 )); then
    REMEDIATION_LINES+=("sudo apt-get install -y $(join_by ' ' "${apt_pkgs[@]}")")
  fi
  if (( ${#other_hints[@]} > 0 )); then
    local h=""
    for h in "${other_hints[@]}"; do
      REMEDIATION_LINES+=("$h")
    done
  fi
}

ensure_prerequisites() {
  local step="$1"
  local -a missing_lines=()
  local i=0
  for (( i = 0; i < ${#CHECK_NAMES[@]}; i++ )); do
    if [[ "${CHECK_STATUSES[$i]}" == "NG" ]]; then
      missing_lines+=("  - ${CHECK_NAMES[$i]}: ${CHECK_DETAILS[$i]}")
    fi
  done

  if (( ${#missing_lines[@]} == 0 )); then
    return 0
  fi

  collect_remediation_lines
  local msg="Missing or invalid prerequisites:"$'\n'"$(join_by $'\n' "${missing_lines[@]}")"
  local hint=""
  if (( ${#REMEDIATION_LINES[@]} > 0 )); then
    hint="$(join_by ' ; ' "${REMEDIATION_LINES[@]}")"
  fi
  fail_step "$step" "$msg" "" "$hint"
  return $?
}

# --- Process management and Fcitx5 restart ---

list_running_mozc_processes() {
  local uid="$1"
  local include_ibus="${2:-1}"
  RUNNING_MOZC_PIDS=()
  RUNNING_MOZC_NAMES=()

  local -a target_names=("${MOZC_BASE_PROCESS_NAMES[@]}")
  if (( include_ibus )); then
    target_names+=("${MOZC_IBUS_PROCESS_NAMES[@]}")
  fi

  execute --step "process-list" --capture --readonly \
    --hint "Ensure \`ps\` can inspect your current user's processes." \
    -- ps -u "$uid" -o pid=,comm= || return $?

  local raw_line=""
  while IFS= read -r raw_line; do
    local line=""
    line="$(trim_text "$raw_line")"
    [[ -z "$line" ]] && continue
    local pid="${line%%[[:space:]]*}"
    local rest="${line#"$pid"}"
    local comm=""
    comm="$(trim_text "$rest")"
    [[ -z "$pid" || ! "$pid" =~ ^[0-9]+$ || -z "$comm" ]] && continue
    local proc_name="${comm##*/}"
    if array_contains "$proc_name" "${target_names[@]}"; then
      RUNNING_MOZC_PIDS+=("$pid")
      RUNNING_MOZC_NAMES+=("$proc_name")
    fi
  done <<< "$CMD_STDOUT"
  return 0
}

terminate_mozc_processes() {
  local include_ibus="${1:-1}"
  local timeout_sec="${2:-5.0}"
  local poll_interval_sec="${3:-0.2}"

  local -a target_names=("${MOZC_BASE_PROCESS_NAMES[@]}")
  if (( include_ibus )); then
    target_names+=("${MOZC_IBUS_PROCESS_NAMES[@]}")
  fi

  if (( DRY_RUN )); then
    log_out "[dry-run] Terminate running Mozc processes: $(join_by ', ' "${target_names[@]}")"
    return 0
  fi

  local uid=""
  uid="$(rt_geteuid)"
  list_running_mozc_processes "$uid" "$include_ibus" || return $?
  if (( ${#RUNNING_MOZC_PIDS[@]} == 0 )); then
    log_out "[skip] No running Mozc processes found."
    return 0
  fi

  local -a target_pids=("${RUNNING_MOZC_PIDS[@]}")
  local -a target_proc_names=("${RUNNING_MOZC_NAMES[@]}")

  local i=0
  for (( i = 0; i < ${#target_pids[@]}; i++ )); do
    local pid="${target_pids[$i]}"
    local name="${target_proc_names[$i]}"
    log_out "[stop] Sending SIGTERM to ${name} (pid=${pid})"
    local kill_err=""
    if ! kill_err="$(rt_kill_pid "$pid" TERM 2>&1)"; then
      local lower_err="${kill_err,,}"
      if [[ "$lower_err" == *"no such process"* ]]; then
        continue
      fi
      fail_step "stop-processes" \
        "Failed to stop ${name} (pid=${pid}): ${kill_err}" \
        "" \
        "Close the Mozc process manually and retry."
      return $?
    fi
  done

  local now_ms=0
  local timeout_ms=0
  local deadline_ms=0
  now_ms="$(to_millis "$(rt_now)")"
  timeout_ms="$(to_millis "$timeout_sec")"
  deadline_ms=$(( now_ms + timeout_ms ))

  while true; do
    list_running_mozc_processes "$uid" "$include_ibus" || return $?
    local -a remaining_desc=()
    for (( i = 0; i < ${#target_pids[@]}; i++ )); do
      local orig_pid="${target_pids[$i]}"
      if (( ${#RUNNING_MOZC_PIDS[@]} > 0 )) && array_contains "$orig_pid" "${RUNNING_MOZC_PIDS[@]}"; then
        remaining_desc+=("${target_proc_names[$i]}(pid=${orig_pid})")
      fi
    done

    if (( ${#remaining_desc[@]} == 0 )); then
      if (( ${#RUNNING_MOZC_PIDS[@]} == 0 )); then
        log_out "[ok] All Mozc processes terminated."
      else
        log_out "[ok] Previous Mozc processes terminated (Fcitx5/IBus spawned a fresh Mozc process automatically)."
      fi
      return 0
    fi
    now_ms="$(to_millis "$(rt_now)")"
    if (( now_ms >= deadline_ms )); then
      fail_step "stop-processes" \
        "Timed out waiting for Mozc processes to exit: $(join_by ', ' "${remaining_desc[@]}")" \
        "" \
        "Close Mozc dialogs or switch input method away from Mozc, then retry."
      return $?
    fi
    rt_sleep "$poll_interval_sec"
  done
}

restart_fcitx5_if_needed() {
  local has_fcitx5="$1"

  if (( OPT_NO_RESTART )); then
    log_out "[skip] Fcitx5 restart skipped (--no-restart). Run \`fcitx5 -r -d\` manually to apply changes."
    return 0
  fi

  if (( ! has_fcitx5 )); then
    return 0
  fi

  local disp="" wayland_disp=""
  disp="$(rt_env_var DISPLAY)"
  wayland_disp="$(rt_env_var WAYLAND_DISPLAY)"

  if [[ -z "$disp" && -z "$wayland_disp" ]]; then
    log_out "[skip] No GUI display (DISPLAY/WAYLAND_DISPLAY unset); skipping Fcitx5 restart. Run \`fcitx5 -r -d\` in your desktop session."
    return 0
  fi

  if ! rt_which fcitx5 >/dev/null 2>&1; then
    log_out "[skip] fcitx5 command not found; skipping Fcitx5 restart. Run \`fcitx5 -r -d\` after installing fcitx5."
    return 0
  fi

  if (( DRY_RUN )); then
    log_out "[dry-run] fcitx5 -r -d"
    return 0
  fi

  if ! rt_restart_fcitx5; then
    log_out "[warn] Failed to restart Fcitx5 automatically. Run \`fcitx5 -r -d\` manually in your desktop session."
    return 0
  fi
  log_out "[ok] Restarted Fcitx5 (fcitx5 -r -d)."
  return 0
}

is_gnome_desktop_env() {
  local desktop=""
  desktop="$(rt_env_var XDG_CURRENT_DESKTOP)"
  local lower="${desktop,,}"
  [[ "$lower" == *"gnome"* ]]
}

gnome_preedit_ext_src_dir() {
  printf '%s/src/unix/fcitx5/gnome_extension/%s\n' "$REPO_ROOT" "$GNOME_PREEDIT_EXT_UUID"
}

gnome_preedit_ext_dest_dir() {
  printf '%s/.local/share/gnome-shell/extensions/%s\n' "$HOME_DIR" "$GNOME_PREEDIT_EXT_UUID"
}

install_gnome_preedit_extension_if_applicable() {
  local has_fcitx5="$1"
  if (( ! has_fcitx5 )); then
    return 0
  fi

  local src_dir=""
  src_dir="$(gnome_preedit_ext_src_dir)"
  if [[ ! -f "${src_dir}/metadata.json" || ! -f "${src_dir}/extension.js" ]]; then
    return 0
  fi

  local dest_dir=""
  dest_dir="$(gnome_preedit_ext_dest_dir)"
  if ! is_gnome_desktop_env && [[ ! -d "${HOME_DIR}/.local/share/gnome-shell/extensions" ]]; then
    return 0
  fi

  if (( DRY_RUN )); then
    log_out "[dry-run] Install GNOME Shell extension (${GNOME_PREEDIT_EXT_UUID}) -> ${dest_dir}"
    return 0
  fi

  mkdir -p "$dest_dir" || {
    log_out "[warn] Failed to create GNOME Shell extension directory: ${dest_dir}"
    return 0
  }

  local f=""
  for f in metadata.json extension.js stylesheet.css; do
    if [[ -f "${src_dir}/${f}" ]]; then
      install -m 0644 "${src_dir}/${f}" "${dest_dir}/${f}" || {
        log_out "[warn] Failed to install GNOME Shell extension file: ${dest_dir}/${f}"
        return 0
      }
    fi
  done
  log_out "[ok] Installed GNOME Shell floating preedit extension: ${dest_dir}"

  local disp="" wayland_disp=""
  disp="$(rt_env_var DISPLAY)"
  wayland_disp="$(rt_env_var WAYLAND_DISPLAY)"
  if [[ -n "$disp" || -n "$wayland_disp" ]] && rt_which gnome-extensions >/dev/null 2>&1; then
    execute --step "gnome-ext-enable" --capture --no-check --readonly -- \
      gnome-extensions enable "$GNOME_PREEDIT_EXT_UUID"
    if (( CMD_RC == 0 )); then
      log_out "[ok] Enabled GNOME Shell extension: ${GNOME_PREEDIT_EXT_UUID}"
    else
      log_out "[info] GNOME Shell has not loaded ${GNOME_PREEDIT_EXT_UUID} yet. Log out and back in once, then run \`gnome-extensions enable ${GNOME_PREEDIT_EXT_UUID}\` to activate the dedicated floating preedit overlay."
    fi
  fi
  return 0
}

uninstall_gnome_preedit_extension_if_present() {
  local dest_dir=""
  dest_dir="$(gnome_preedit_ext_dest_dir)"
  if [[ ! -e "$dest_dir" && ! -L "$dest_dir" ]]; then
    return 0
  fi

  if (( DRY_RUN )); then
    log_out "[dry-run] Remove GNOME Shell extension: ${dest_dir}"
    return 0
  fi

  local disp="" wayland_disp=""
  disp="$(rt_env_var DISPLAY)"
  wayland_disp="$(rt_env_var WAYLAND_DISPLAY)"
  if [[ -n "$disp" || -n "$wayland_disp" ]] && rt_which gnome-extensions >/dev/null 2>&1; then
    execute --step "gnome-ext-disable" --capture --no-check --readonly -- \
      gnome-extensions disable "$GNOME_PREEDIT_EXT_UUID"
  fi

  rm -rf -- "$dest_dir"
  log_out "[ok] Removed GNOME Shell floating preedit extension: ${dest_dir}"
  return 0
}

# --- Staging helpers ---

reset_staged_files() {
  STAGED_SRCS=()
  STAGED_DESTS=()
  STAGED_MODES=()
}

add_staged_file() {
  local src="$1"
  local dest="$2"
  local mode="$3"

  local i=0
  for (( i = 0; i < ${#STAGED_DESTS[@]}; i++ )); do
    if [[ "${STAGED_DESTS[$i]}" == "$dest" ]]; then
      STAGED_SRCS[$i]="$src"
      STAGED_MODES[$i]="$mode"
      return 0
    fi
  done

  STAGED_SRCS+=("$src")
  STAGED_DESTS+=("$dest")
  STAGED_MODES+=("$mode")
  return 0
}

staged_has_dest() {
  local dest="$1"
  if (( ${#STAGED_DESTS[@]} == 0 )); then
    return 1
  fi
  array_contains "$dest" "${STAGED_DESTS[@]}"
}

staged_includes_fcitx5() {
  local d=""
  if (( ${#STAGED_DESTS[@]} == 0 )); then
    return 1
  fi
  for d in "${STAGED_DESTS[@]}"; do
    if [[ "$d" == */fcitx5/* ]]; then
      return 0
    fi
  done
  return 1
}

is_dest_allowed_for_target() {
  local dest="$1"
  local target="$2"
  case "$target" in
    all|package)
      return 0
      ;;
    fcitx5)
      case "$dest" in
        /usr/lib/mozc/mozc_server|\
        /usr/lib/mozc/mozc_tool|\
        /usr/lib/*/fcitx5/fcitx5-mozc.so|\
        /usr/share/fcitx5/addon/mozc.conf|\
        /usr/share/fcitx5/inputmethod/mozc.conf)
          return 0
          ;;
        *)
          return 1
          ;;
      esac
      ;;
    ibus)
      case "$dest" in
        /usr/lib/mozc/mozc_server|\
        /usr/lib/mozc/mozc_tool|\
        /usr/lib/mozc/mozc_renderer|\
        /usr/lib/ibus-mozc/ibus-engine-mozc|\
        /usr/share/ibus/component/mozc.xml)
          return 0
          ;;
        *)
          return 1
          ;;
      esac
      ;;
    *)
      return 0
      ;;
  esac
}

classify_fcitx5_conf() {
  local file_path="$1"
  if [[ ! -f "$file_path" ]]; then
    printf '\n'
    return 1
  fi
  if grep -qE '^\[Addon\][[:space:]]*$' "$file_path" 2>/dev/null; then
    printf '/usr/share/fcitx5/addon/mozc.conf\n'
    return 0
  fi
  if grep -qE '^\[InputMethod\][[:space:]]*$' "$file_path" 2>/dev/null; then
    printf '/usr/share/fcitx5/inputmethod/mozc.conf\n'
    return 0
  fi
  printf '\n'
  return 1
}

map_usr_relative_path() {
  local usr_rel="$1"
  local multiarch="$2"
  MAPPED_DEST=""
  MAPPED_MODE=""

  case "$usr_rel" in
    usr/lib/mozc/mozc_server)
      MAPPED_DEST="/usr/lib/mozc/mozc_server"
      MAPPED_MODE="0755"
      ;;
    usr/lib/mozc/mozc_tool)
      MAPPED_DEST="/usr/lib/mozc/mozc_tool"
      MAPPED_MODE="0755"
      ;;
    usr/lib/mozc/mozc_renderer)
      MAPPED_DEST="/usr/lib/mozc/mozc_renderer"
      MAPPED_MODE="0755"
      ;;
    usr/lib/ibus-mozc/ibus-engine-mozc)
      MAPPED_DEST="/usr/lib/ibus-mozc/ibus-engine-mozc"
      MAPPED_MODE="0755"
      ;;
    usr/share/ibus/component/mozc.xml)
      MAPPED_DEST="/usr/share/ibus/component/mozc.xml"
      MAPPED_MODE="0644"
      ;;
    usr/bin/mozc_emacs_helper)
      MAPPED_DEST="/usr/bin/mozc_emacs_helper"
      MAPPED_MODE="0755"
      ;;
    usr/share/emacs/site-lisp/emacs-mozc/mozc.el)
      MAPPED_DEST="/usr/share/emacs/site-lisp/emacs-mozc/mozc.el"
      MAPPED_MODE="0644"
      ;;
    usr/share/icons/mozc/*)
      MAPPED_DEST="/${usr_rel}"
      MAPPED_MODE="0644"
      ;;
    usr/share/ibus-mozc/*)
      MAPPED_DEST="/${usr_rel}"
      MAPPED_MODE="0644"
      ;;
    usr/lib/*/fcitx5/fcitx5-mozc.so)
      MAPPED_DEST="/usr/lib/${multiarch}/fcitx5/fcitx5-mozc.so"
      MAPPED_MODE="0644"
      ;;
    usr/share/fcitx5/addon/mozc.conf)
      MAPPED_DEST="/usr/share/fcitx5/addon/mozc.conf"
      MAPPED_MODE="0644"
      ;;
    usr/share/fcitx5/inputmethod/mozc.conf)
      MAPPED_DEST="/usr/share/fcitx5/inputmethod/mozc.conf"
      MAPPED_MODE="0644"
      ;;
    *)
      return 1
      ;;
  esac
  return 0
}

collect_staged_from_dir() {
  local search_root="$1"
  local target_filter="${2:-all}"
  local multiarch="$GUARD_MULTIARCH"

  local -a all_files=()
  local f=""
  while IFS= read -r f; do
    [[ -n "$f" ]] && all_files+=("$f")
  done < <(find "$search_root" -type f | LC_ALL=C sort)

  if (( ${#all_files[@]} == 0 )); then
    return 0
  fi

  # Pass 1: standard usr/ layout (strictly ignoring any tmp/ subtrees)
  local -a unmatched=()
  for f in "${all_files[@]}"; do
    local rel="${f#"${search_root%/}/"}"
    # Strictly ignore tmp/ directories (e.g., mozc.zip's tmp/icons.zip)
    if [[ "$rel" == tmp/* || "$rel" == */tmp/* ]]; then
      continue
    fi

    local usr_rel=""
    if [[ "$rel" == usr/* ]]; then
      usr_rel="$rel"
    elif [[ "$rel" == */usr/* ]]; then
      usr_rel="usr/${rel#*/usr/}"
    fi

    if [[ -n "$usr_rel" ]] && map_usr_relative_path "$usr_rel" "$multiarch"; then
      if is_dest_allowed_for_target "$MAPPED_DEST" "$target_filter"; then
        add_staged_file "$f" "$MAPPED_DEST" "$MAPPED_MODE"
      fi
    else
      unmatched+=("$f")
    fi
  done

  # Pass 2: bazel-bin / flat / artifact layouts
  if (( ${#unmatched[@]} == 0 )); then
    return 0
  fi

  for f in "${unmatched[@]}"; do
    local base=""
    base="$(basename -- "$f")"
    local dest=""
    local mode=""

    case "$base" in
      mozc_server)
        dest="/usr/lib/mozc/mozc_server"
        mode="0755"
        ;;
      mozc_tool)
        dest="/usr/lib/mozc/mozc_tool"
        mode="0755"
        ;;
      mozc_renderer)
        dest="/usr/lib/mozc/mozc_renderer"
        mode="0755"
        ;;
      fcitx5-mozc.so)
        dest="/usr/lib/${multiarch}/fcitx5/fcitx5-mozc.so"
        mode="0644"
        ;;
      ibus_mozc|ibus-engine-mozc)
        dest="/usr/lib/ibus-mozc/ibus-engine-mozc"
        mode="0755"
        ;;
      mozc.xml)
        dest="/usr/share/ibus/component/mozc.xml"
        mode="0644"
        ;;
      mozc_emacs_helper)
        dest="/usr/bin/mozc_emacs_helper"
        mode="0755"
        ;;
      mozc.el)
        dest="/usr/share/emacs/site-lisp/emacs-mozc/mozc.el"
        mode="0644"
        ;;
      mozc-addon.conf)
        dest="$(classify_fcitx5_conf "$f")"
        [[ -z "$dest" ]] && dest="/usr/share/fcitx5/addon/mozc.conf"
        mode="0644"
        ;;
      mozc.conf)
        dest="$(classify_fcitx5_conf "$f")"
        mode="0644"
        ;;
      *)
        continue
        ;;
    esac

    if [[ -n "$dest" ]] && is_dest_allowed_for_target "$dest" "$target_filter"; then
      if ! staged_has_dest "$dest"; then
        add_staged_file "$f" "$dest" "$mode"
      fi
    fi
  done
  return 0
}

infer_verify_target_from_staged() {
  local multiarch="$GUARD_MULTIARCH"
  local has_fcitx5=0
  local has_ibus=0
  if staged_has_dest "/usr/lib/${multiarch}/fcitx5/fcitx5-mozc.so" && \
     staged_has_dest "/usr/share/fcitx5/addon/mozc.conf" && \
     staged_has_dest "/usr/share/fcitx5/inputmethod/mozc.conf" && \
     staged_has_dest "/usr/lib/mozc/mozc_server" && \
     staged_has_dest "/usr/lib/mozc/mozc_tool"; then
    has_fcitx5=1
  fi
  if staged_has_dest "/usr/lib/ibus-mozc/ibus-engine-mozc" && \
     staged_has_dest "/usr/share/ibus/component/mozc.xml" && \
     staged_has_dest "/usr/lib/mozc/mozc_server" && \
     staged_has_dest "/usr/lib/mozc/mozc_tool" && \
     staged_has_dest "/usr/lib/mozc/mozc_renderer"; then
    has_ibus=1
  fi

  if (( has_fcitx5 && has_ibus )); then
    printf 'package\n'
  elif (( has_fcitx5 )); then
    printf 'fcitx5\n'
  elif (( has_ibus )); then
    printf 'ibus\n'
  else
    printf 'archive\n'
  fi
}

# --- Acquisition modes ---

resolve_git_branch() {
  execute --step "git-branch" --cwd "$REPO_ROOT" --capture --readonly \
    --hint "Specify the target branch explicitly with --branch <BRANCH> or --run-id <ID>." \
    -- git rev-parse --abbrev-ref HEAD || return $?

  local branch=""
  branch="$(trim_text "$CMD_STDOUT")"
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

stage_planned_target_files() {
  local target="$1"
  local source_mode="${2:-local}"
  local src_dir="${REPO_ROOT}/src"
  local multiarch="$GUARD_MULTIARCH"
  reset_staged_files

  local bin_prefix="${src_dir}/bazel-bin"
  local conf_prefix="${src_dir}/unix/fcitx5"
  if [[ "$source_mode" == "ci" ]]; then
    bin_prefix="<ci-artifact>"
    conf_prefix="<ci-artifact>"
  fi

  case "$target" in
    fcitx5)
      add_staged_file "${bin_prefix}/server/mozc_server" "/usr/lib/mozc/mozc_server" "0755"
      add_staged_file "${bin_prefix}/gui/tool/mozc_tool" "/usr/lib/mozc/mozc_tool" "0755"
      add_staged_file "${bin_prefix}/unix/fcitx5/fcitx5-mozc.so" "/usr/lib/${multiarch}/fcitx5/fcitx5-mozc.so" "0644"
      add_staged_file "${conf_prefix}/mozc-addon.conf" "/usr/share/fcitx5/addon/mozc.conf" "0644"
      add_staged_file "${conf_prefix}/mozc.conf" "/usr/share/fcitx5/inputmethod/mozc.conf" "0644"
      ;;
    ibus)
      add_staged_file "${bin_prefix}/server/mozc_server" "/usr/lib/mozc/mozc_server" "0755"
      add_staged_file "${bin_prefix}/gui/tool/mozc_tool" "/usr/lib/mozc/mozc_tool" "0755"
      add_staged_file "${bin_prefix}/renderer/qt/mozc_renderer" "/usr/lib/mozc/mozc_renderer" "0755"
      add_staged_file "${bin_prefix}/unix/ibus/ibus_mozc" "/usr/lib/ibus-mozc/ibus-engine-mozc" "0755"
      add_staged_file "${bin_prefix}/unix/ibus/mozc.xml" "/usr/share/ibus/component/mozc.xml" "0644"
      ;;
    package)
      add_staged_file "<mozc.zip>/usr/lib/mozc/mozc_server" "/usr/lib/mozc/mozc_server" "0755"
      add_staged_file "<mozc.zip>/usr/lib/mozc/mozc_tool" "/usr/lib/mozc/mozc_tool" "0755"
      add_staged_file "<mozc.zip>/usr/lib/mozc/mozc_renderer" "/usr/lib/mozc/mozc_renderer" "0755"
      add_staged_file "<mozc.zip>/usr/lib/ibus-mozc/ibus-engine-mozc" "/usr/lib/ibus-mozc/ibus-engine-mozc" "0755"
      add_staged_file "<mozc.zip>/usr/share/ibus/component/mozc.xml" "/usr/share/ibus/component/mozc.xml" "0644"
      add_staged_file "<mozc.zip>/usr/bin/mozc_emacs_helper" "/usr/bin/mozc_emacs_helper" "0755"
      add_staged_file "<mozc.zip>/usr/share/emacs/site-lisp/emacs-mozc/mozc.el" "/usr/share/emacs/site-lisp/emacs-mozc/mozc.el" "0644"
      add_staged_file "<mozc.zip>/usr/share/icons/mozc/*" "/usr/share/icons/mozc/*" "0644"
      add_staged_file "<mozc.zip>/usr/share/ibus-mozc/*" "/usr/share/ibus-mozc/*" "0644"
      add_staged_file "${bin_prefix}/unix/fcitx5/fcitx5-mozc.so" "/usr/lib/${multiarch}/fcitx5/fcitx5-mozc.so" "0644"
      add_staged_file "${conf_prefix}/mozc-addon.conf" "/usr/share/fcitx5/addon/mozc.conf" "0644"
      add_staged_file "${conf_prefix}/mozc.conf" "/usr/share/fcitx5/inputmethod/mozc.conf" "0644"
      ;;
  esac
}

acquire_local_build() {
  local target="$1"
  local no_sframe="$2"
  local src_dir="${REPO_ROOT}/src"
  local multiarch="$GUARD_MULTIARCH"

  if (( ! DRY_RUN )) && [[ ! -d "$src_dir" ]]; then
    fail_step "local-build" \
      "Mozc source directory not found: ${src_dir}" \
      "" \
      "Run this script from inside the mozc-custom-linux repository."
    return $?
  fi

  if (( DRY_RUN )); then
    log_out "[dry-run] Verify build prerequisites for target '${target}'"
  else
    reset_checks
    collect_build_prerequisites "$target"
    ensure_prerequisites "build-prerequisites" || return $?
  fi

  local -a targets=()
  case "$target" in
    fcitx5)
      targets=(
        "//server:mozc_server"
        "//gui/tool:mozc_tool"
        "//unix/fcitx5:fcitx5-mozc.so"
      )
      ;;
    ibus)
      targets=(
        "//server:mozc_server"
        "//gui/tool:mozc_tool"
        "//renderer/qt:mozc_renderer"
        "//unix/ibus:ibus_mozc"
        "//unix/ibus:gen_mozc_xml"
      )
      ;;
    package)
      targets=(
        "package"
        "//unix/fcitx5:fcitx5-mozc.so"
      )
      ;;
    *)
      fail_step "local-build" "Unknown target '${target}'." "" "Choose one of: fcitx5, ibus, package."
      return $?
      ;;
  esac

  local -a bazel_cmd=(
    env
    -u ANDROID_HOME
    -u ANDROID_SDK_ROOT
    -u ANDROID_NDK_HOME
    bazelisk
    build
    "${BAZEL_LINUX_REPO_ENV_FLAGS[@]}"
    "${targets[@]}"
    --config release_build
  )
  if (( no_sframe )); then
    bazel_cmd+=(--config no_sframe)
  fi

  execute --step "bazel-build" --cwd "$src_dir" \
    --hint "Check Bazel output above for compilation or dependency errors." \
    -- "${bazel_cmd[@]}" || return $?

  INSTALL_SOURCE="local-build"
  INSTALL_VERSION="$(read_repo_version)"
  RESOLVED_VERIFY_TARGET="$target"

  if (( DRY_RUN )); then
    if [[ "$target" == "package" ]]; then
      local extract_dir="${REPO_ROOT}/tmp/linux-install-build-$$"
      ACQUIRED_CLEANUP_DIR="$extract_dir"
      execute --step "extract-package" -- unzip -q "${src_dir}/bazel-bin/unix/mozc.zip" -d "$extract_dir"
    fi
    stage_planned_target_files "$target"
    return 0
  fi

  reset_staged_files
  case "$target" in
    fcitx5|ibus)
      stage_planned_target_files "$target"
      ;;
    package)
      local zip_path="${src_dir}/bazel-bin/unix/mozc.zip"
      if [[ ! -f "$zip_path" ]]; then
        fail_step "bazel-build" \
          "Expected package archive was not generated: ${zip_path}" \
          "" \
          "Inspect the bazelisk build output above."
        return $?
      fi
      local extract_dir="${REPO_ROOT}/tmp/linux-install-build-$$"
      if [[ -e "$extract_dir" ]]; then
        rm -rf -- "$extract_dir"
      fi
      mkdir -p "$extract_dir" || {
        fail_step "extract-package" "Failed to create temporary directory: ${extract_dir}"
        return $?
      }
      ACQUIRED_CLEANUP_DIR="$extract_dir"
      execute --step "extract-package" --capture \
        --hint "Verify that unzip is installed and mozc.zip is valid." \
        -- unzip -q "$zip_path" -d "$extract_dir" || return $?

      collect_staged_from_dir "$extract_dir" "package"
      add_staged_file "${src_dir}/bazel-bin/unix/fcitx5/fcitx5-mozc.so" "/usr/lib/${multiarch}/fcitx5/fcitx5-mozc.so" "0644"
      add_staged_file "${src_dir}/unix/fcitx5/mozc-addon.conf" "/usr/share/fcitx5/addon/mozc.conf" "0644"
      add_staged_file "${src_dir}/unix/fcitx5/mozc.conf" "/usr/share/fcitx5/inputmethod/mozc.conf" "0644"
      ;;
  esac

  # Verify all staged source files exist
  local i=0
  for (( i = 0; i < ${#STAGED_SRCS[@]}; i++ )); do
    if [[ ! -f "${STAGED_SRCS[$i]}" ]]; then
      fail_step "bazel-build" \
        "Expected build output not found: ${STAGED_SRCS[$i]}" \
        "" \
        "Inspect the bazelisk build output above."
      return $?
    fi
  done
  return 0
}

resolve_default_ci_artifacts() {
  local target="$1"
  DESIRED_CI_ARTIFACTS=()
  if (( ${#OPT_ARTIFACTS[@]} > 0 )); then
    local a=""
    for a in "${OPT_ARTIFACTS[@]}"; do
      DESIRED_CI_ARTIFACTS+=("$a")
    done
    return 0
  fi

  case "$target" in
    fcitx5|package)
      DESIRED_CI_ARTIFACTS=("mozc.zip" "fcitx5-mozc")
      ;;
    ibus)
      DESIRED_CI_ARTIFACTS=("mozc.zip")
      ;;
    *)
      DESIRED_CI_ARTIFACTS=("mozc.zip" "fcitx5-mozc")
      ;;
  esac
}

acquire_from_ci() {
  local target="$1"
  local branch="$2"
  local run_id="$3"

  resolve_default_ci_artifacts "$target"

  if (( DRY_RUN )); then
    execute --step "ci-prerequisites" -- gh auth status --active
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

    local download_dir="${REPO_ROOT}/tmp/linux-install-${resolved_run_id}"
    ACQUIRED_CLEANUP_DIR="$download_dir"
    local art=""
    for art in "${DESIRED_CI_ARTIFACTS[@]}"; do
      execute --step "ci-download" --cwd "$REPO_ROOT" -- \
        gh run download "$resolved_run_id" -n "$art" -D "${download_dir}/${art}"
    done
    INSTALL_SOURCE="ci:run-${resolved_run_id}"
    INSTALL_VERSION="ci-run-${resolved_run_id}"
    RESOLVED_VERIFY_TARGET="$target"
    stage_planned_target_files "$target" "ci"
    return 0
  fi

  reset_checks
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

    local -a run_fields=()
    local line=""
    while IFS= read -r line; do
      run_fields+=("$line")
    done <<< "$CMD_STDOUT"

    if (( ${#run_fields[@]} == 0 )) || [[ -z "${run_fields[0]:-}" ]]; then
      fail_step "ci-run-list" \
        "No successful '${CI_WORKFLOW_FILE}' run found on branch '${resolved_branch}'." \
        "" \
        "Start a run with: gh workflow run ${CI_WORKFLOW_FILE} --ref ${resolved_branch} (then retry after it succeeds), or specify --branch <BRANCH> / --run-id <ID>."
      return $?
    fi
    resolved_run_id="${run_fields[0]}"
    local head_branch="${run_fields[1]:-}"
    local head_sha="${run_fields[2]:-}"
    local display_title="${run_fields[3]:-}"
    log_out "[ci] Selected run ${resolved_run_id} (branch=${head_branch}, sha=${head_sha:0:10}, title=${display_title})"
  fi

  execute --step "ci-artifacts" --cwd "$REPO_ROOT" --capture --readonly \
    --hint "Verify that run ID ${resolved_run_id} exists and you have read access." \
    -- gh api "repos/{owner}/{repo}/actions/runs/${resolved_run_id}/artifacts?per_page=100" \
    --jq '.artifacts[] | select(.expired | not) | .name' || return $?

  local -a available_artifacts=()
  local art_line=""
  while IFS= read -r art_line; do
    art_line="$(trim_text "$art_line")"
    [[ -n "$art_line" ]] && available_artifacts+=("$art_line")
  done <<< "$CMD_STDOUT"

  local available_display="(none)"
  if (( ${#available_artifacts[@]} > 0 )); then
    available_display="$(join_by ', ' "${available_artifacts[@]}")"
  fi

  local -a missing_artifacts=()
  local req_art=""
  for req_art in "${DESIRED_CI_ARTIFACTS[@]}"; do
    if (( ${#available_artifacts[@]} == 0 )) || ! array_contains "$req_art" "${available_artifacts[@]}"; then
      missing_artifacts+=("$req_art")
    fi
  done

  if (( ${#missing_artifacts[@]} > 0 )); then
    fail_step "ci-artifact" \
      "Required artifact(s) not found (or expired): $(join_by ', ' "${missing_artifacts[@]}"). Available artifacts: ${available_display}" \
      "" \
      "Verify the artifact names with \`gh run view ${resolved_run_id}\` or specify --artifact <NAME>."
    return $?
  fi

  log_out "[ci] Selected artifacts: $(join_by ', ' "${DESIRED_CI_ARTIFACTS[@]}")"

  local download_dir="${REPO_ROOT}/tmp/linux-install-${resolved_run_id}"
  if [[ -e "$download_dir" ]]; then
    rm -rf -- "$download_dir"
  fi
  mkdir -p "$download_dir" || {
    fail_step "ci-download" "Failed to create temporary directory: ${download_dir}"
    return $?
  }
  ACQUIRED_CLEANUP_DIR="$download_dir"

  for req_art in "${DESIRED_CI_ARTIFACTS[@]}"; do
    local art_dir="${download_dir}/${req_art}"
    mkdir -p "$art_dir" || {
      fail_step "ci-download" "Failed to create artifact directory: ${art_dir}"
      return $?
    }
    execute --step "ci-download" --cwd "$REPO_ROOT" --capture \
      --hint "Verify network connectivity and artifact availability." \
      -- gh run download "$resolved_run_id" -n "$req_art" -D "$art_dir" || return $?
  done

  # If any downloaded artifact contains a nested mozc.zip, extract it as well.
  local nested_zip=""
  local zip_idx=0
  while IFS= read -r nested_zip; do
    [[ -z "$nested_zip" ]] && continue
    zip_idx=$(( zip_idx + 1 ))
    local zip_out="${download_dir}/_extracted_zip_${zip_idx}"
    mkdir -p "$zip_out" || return 1
    execute --step "ci-extract" --capture \
      --hint "Verify that unzip is installed and the downloaded archive is valid." \
      -- unzip -q "$nested_zip" -d "$zip_out" || return $?
  done < <(find "$download_dir" -type f -name 'mozc.zip' | LC_ALL=C sort)

  reset_staged_files
  local filter_mode="$target"
  if (( ${#OPT_ARTIFACTS[@]} > 0 )); then
    filter_mode="all"
  fi
  collect_staged_from_dir "$download_dir" "$filter_mode"

  if (( ${#STAGED_SRCS[@]} == 0 )); then
    fail_step "ci-download" \
      "No installable Mozc files were found in downloaded CI artifacts under ${download_dir}." \
      "" \
      "Inspect the CI artifact contents with \`gh run view ${resolved_run_id}\`."
    return $?
  fi

  INSTALL_SOURCE="ci:run-${resolved_run_id}"
  INSTALL_VERSION="ci-run-${resolved_run_id}"
  if (( ${#OPT_ARTIFACTS[@]} > 0 )); then
    RESOLVED_VERIFY_TARGET="$(infer_verify_target_from_staged)"
  else
    RESOLVED_VERIFY_TARGET="$target"
  fi
  return 0
}

resolve_path_input() {
  local raw="$1"
  if [[ "$raw" == "~" ]]; then
    raw="$HOME_DIR"
  elif [[ "$raw" == "~/"* ]]; then
    raw="${HOME_DIR}/${raw#\~/}"
  fi
  if [[ "$raw" != /* ]]; then
    raw="${PWD}/${raw}"
  fi
  if [[ -d "$raw" ]]; then
    (cd -P -- "$raw" && pwd)
  elif [[ -e "$raw" ]]; then
    local d=""
    d="$(cd -P -- "$(dirname -- "$raw")" && pwd)"
    printf '%s/%s\n' "$d" "$(basename -- "$raw")"
  else
    printf '%s\n' "$raw"
  fi
}

acquire_from_archive() {
  local raw_path="$1"
  local archive_path=""
  archive_path="$(resolve_path_input "$raw_path")"

  if [[ ! -e "$archive_path" ]]; then
    fail_step "archive-validate" \
      "Archive path does not exist: ${archive_path}" \
      "" \
      "Verify the path passed to --archive."
    return $?
  fi

  local filter_mode="all"
  if (( OPT_TARGET_EXPLICIT )); then
    filter_mode="$OPT_TARGET"
  fi

  reset_staged_files

  if [[ -f "$archive_path" ]]; then
    local lower_path="${archive_path,,}"
    if [[ "$lower_path" != *.zip ]]; then
      fail_step "archive-validate" \
        "Expected a .zip file or directory for --archive, got: ${archive_path}" \
        "" \
        "Provide a path to mozc.zip or a directory containing built Mozc files."
      return $?
    fi

    if (( ! DRY_RUN )); then
      if ! rt_which unzip >/dev/null 2>&1; then
        fail_step "archive-extract" \
          "unzip is required to extract ${archive_path}, but was not found in PATH." \
          "" \
          "Install unzip: sudo apt-get install -y unzip"
        return $?
      fi
    fi

    local extract_dir="${REPO_ROOT}/tmp/linux-install-archive-$$"
    ACQUIRED_CLEANUP_DIR="$extract_dir"

    if (( DRY_RUN )); then
      execute --step "archive-extract" -- unzip -q "$archive_path" -d "$extract_dir"
      # Inspect zip entries read-only if unzip is available to display an accurate plan.
      if rt_which unzip >/dev/null 2>&1; then
        execute --step "archive-inspect" --capture --no-check --readonly -- unzip -Z1 "$archive_path"
        if (( CMD_RC == 0 )); then
          local entry=""
          while IFS= read -r entry; do
            [[ -z "$entry" || "$entry" == */ ]] && continue
            if [[ "$entry" == tmp/* || "$entry" == */tmp/* ]]; then
              continue
            fi
            local usr_rel=""
            if [[ "$entry" == usr/* ]]; then
              usr_rel="$entry"
            elif [[ "$entry" == */usr/* ]]; then
              usr_rel="usr/${entry#*/usr/}"
            fi
            if [[ -n "$usr_rel" ]] && map_usr_relative_path "$usr_rel" "$GUARD_MULTIARCH"; then
              if is_dest_allowed_for_target "$MAPPED_DEST" "$filter_mode"; then
                add_staged_file "${archive_path}!/${entry}" "$MAPPED_DEST" "$MAPPED_MODE"
              fi
            fi
          done <<< "$CMD_STDOUT"
        fi
      fi
      if (( ${#STAGED_SRCS[@]} == 0 )); then
        stage_planned_target_files "${OPT_TARGET}"
      fi
    else
      if [[ -e "$extract_dir" ]]; then
        rm -rf -- "$extract_dir"
      fi
      mkdir -p "$extract_dir" || {
        fail_step "archive-extract" "Failed to create temporary directory: ${extract_dir}"
        return $?
      }
      execute --step "archive-extract" --capture \
        --hint "Verify that the .zip archive is valid and readable." \
        -- unzip -q "$archive_path" -d "$extract_dir" || return $?
      collect_staged_from_dir "$extract_dir" "$filter_mode"
    fi
  elif [[ -d "$archive_path" ]]; then
    collect_staged_from_dir "$archive_path" "$filter_mode"
  else
    fail_step "archive-validate" \
      "Unsupported archive path type: ${archive_path}" \
      "" \
      "Provide a .zip file or a directory."
    return $?
  fi

  if (( ${#STAGED_SRCS[@]} == 0 )); then
    fail_step "archive-resolve" \
      "No installable Mozc files found in archive: ${archive_path}" \
      "" \
      "Ensure the archive contains Mozc binaries (mozc_server, mozc_tool, fcitx5-mozc.so, etc.) or a usr/ tree."
    return $?
  fi

  INSTALL_SOURCE="archive:${archive_path}"
  INSTALL_VERSION="$(read_repo_version)"
  if (( OPT_TARGET_EXPLICIT )); then
    RESOLVED_VERIFY_TARGET="$OPT_TARGET"
  else
    RESOLVED_VERIFY_TARGET="$(infer_verify_target_from_staged)"
  fi
  return 0
}

# --- Manifest, metadata, backup, atomic deploy, and restore ---

read_metadata_file() {
  local meta_file="$1"
  META_INSTALL_TARGET=""
  META_INSTALL_SOURCE=""
  META_INSTALL_VERSION=""
  META_INSTALL_TIMESTAMP=""

  if [[ ! -f "$meta_file" ]]; then
    return 1
  fi

  local line=""
  while IFS= read -r line; do
    case "$line" in
      INSTALL_TARGET=*) META_INSTALL_TARGET="${line#INSTALL_TARGET=}" ;;
      INSTALL_SOURCE=*) META_INSTALL_SOURCE="${line#INSTALL_SOURCE=}" ;;
      INSTALL_VERSION=*) META_INSTALL_VERSION="${line#INSTALL_VERSION=}" ;;
      INSTALL_TIMESTAMP=*) META_INSTALL_TIMESTAMP="${line#INSTALL_TIMESTAMP=}" ;;
    esac
  done < "$meta_file"
  return 0
}

deploy_staged_files() {
  local state_dir=""
  state_dir="$(get_state_dir)"
  local backup_root="${state_dir}/backup"
  local manifest_file="${state_dir}/manifest.tsv"
  local metadata_file="${state_dir}/metadata.env"

  if (( DRY_RUN )); then
    priv_execute --step "state-dir" -- mkdir -p "$state_dir" "$backup_root"
    local i=0
    for (( i = 0; i < ${#STAGED_DESTS[@]}; i++ )); do
      local src="${STAGED_SRCS[$i]}"
      local dest="${STAGED_DESTS[$i]}"
      local mode="${STAGED_MODES[$i]}"
      local real_dest=""
      real_dest="$(sys_path "$dest")"
      local backup_path="${backup_root}${dest}"
      if [[ -e "$real_dest" || -L "$real_dest" ]] && [[ ! -e "$backup_path" && ! -L "$backup_path" ]]; then
        priv_execute --step "backup" -- mkdir -p "$(dirname -- "$backup_path")"
        priv_execute --step "backup" -- cp -a "$real_dest" "$backup_path"
      fi
      priv_execute --step "deploy" -- mkdir -p "$(dirname -- "$real_dest")"
      priv_execute --step "deploy" -- install -m "$mode" "$src" "${real_dest}.mozc-custom.tmp.$$"
      priv_execute --step "deploy" -- mv -f "${real_dest}.mozc-custom.tmp.$$" "$real_dest"
    done
    log_out "[dry-run] Update manifest: ${manifest_file}"
    log_out "[dry-run] Update metadata: ${metadata_file}"
    return 0
  fi

  # Load existing manifest entries so we preserve original `existed` flags and
  # entries from other targets.
  local -A manifest_mode=()
  local -A manifest_existed=()
  local -A manifest_sha=()
  local -a manifest_order=()

  if [[ -f "$manifest_file" ]]; then
    local m_dest="" m_mode="" m_existed="" m_sha=""
    while IFS=$'\t' read -r m_dest m_mode m_existed m_sha; do
      [[ -z "$m_dest" ]] && continue
      if [[ -z "${manifest_existed[$m_dest]+x}" ]]; then
        manifest_order+=("$m_dest")
      fi
      manifest_mode["$m_dest"]="$m_mode"
      manifest_existed["$m_dest"]="$m_existed"
      manifest_sha["$m_dest"]="$m_sha"
    done < "$manifest_file"
  fi

  priv_execute --step "state-dir" \
    --hint "Verify sudo privileges for creating ${state_dir}." \
    -- mkdir -p "$state_dir" "$backup_root" || return $?

  local i=0
  for (( i = 0; i < ${#STAGED_DESTS[@]}; i++ )); do
    local src="${STAGED_SRCS[$i]}"
    local dest="${STAGED_DESTS[$i]}"
    local mode="${STAGED_MODES[$i]}"
    local real_dest=""
    real_dest="$(sys_path "$dest")"
    local real_dest_dir=""
    real_dest_dir="$(dirname -- "$real_dest")"
    local backup_path="${backup_root}${dest}"
    local backup_dir=""
    backup_dir="$(dirname -- "$backup_path")"

    local existed="0"
    if [[ -n "${manifest_existed[$dest]+x}" ]]; then
      existed="${manifest_existed[$dest]}"
    elif [[ -e "$real_dest" || -L "$real_dest" ]]; then
      existed="1"
    else
      existed="0"
    fi

    # Idempotent backup: only save original system file if no backup exists yet.
    if [[ "$existed" == "1" ]] && [[ -e "$real_dest" || -L "$real_dest" ]]; then
      if [[ ! -e "$backup_path" && ! -L "$backup_path" ]]; then
        priv_execute --step "backup" \
          --hint "Verify sudo privileges for writing backups to ${backup_dir}." \
          -- mkdir -p "$backup_dir" || return $?
        priv_execute --step "backup" \
          --hint "Verify sudo privileges for copying ${real_dest}." \
          -- cp -a "$real_dest" "$backup_path" || return $?
        log_out "[backup] Saved original: ${dest} -> ${backup_path}"
      else
        log_out "[skip] Original backup already exists: ${backup_path}"
      fi
    fi

    priv_execute --step "deploy" \
      --hint "Verify sudo privileges for creating ${real_dest_dir}." \
      -- mkdir -p "$real_dest_dir" || return $?

    local tmp_dest="${real_dest}.mozc-custom.tmp.$$"
    priv_execute --step "deploy" \
      --hint "Verify sudo privileges and disk space for installing ${real_dest}." \
      -- install -m "$mode" "$src" "$tmp_dest" || return $?

    priv_execute --step "deploy" \
      --hint "Verify sudo privileges for replacing ${real_dest}." \
      -- mv -f "$tmp_dest" "$real_dest" || {
        priv_execute --step "deploy-cleanup" --no-check -- rm -f "$tmp_dest"
        return 1
      }

    local sha=""
    sha="$(compute_sha256 "$real_dest" || true)"

    if [[ -z "${manifest_existed[$dest]+x}" ]]; then
      manifest_order+=("$dest")
    fi
    manifest_mode["$dest"]="$mode"
    manifest_existed["$dest"]="$existed"
    manifest_sha["$dest"]="$sha"

    log_out "[ok] Installed (${mode}): ${dest}"
  done

  # Write updated manifest and metadata via user-writable temp files, then install atomically.
  local tmp_base="${REPO_ROOT}/tmp"
  local created_tmp=0
  if [[ ! -d "$tmp_base" ]]; then
    if mkdir -p "$tmp_base" 2>/dev/null; then
      created_tmp=1
    else
      tmp_base="/tmp"
    fi
  fi

  local tmp_manifest=""
  local tmp_metadata=""
  tmp_manifest="$(mktemp "${tmp_base}/.mozc-manifest.XXXXXX")" || return 1
  tmp_metadata="$(mktemp "${tmp_base}/.mozc-metadata.XXXXXX")" || {
    rm -f -- "$tmp_manifest"
    return 1
  }

  local d=""
  for d in "${manifest_order[@]}"; do
    printf '%s\t%s\t%s\t%s\n' \
      "$d" \
      "${manifest_mode[$d]}" \
      "${manifest_existed[$d]}" \
      "${manifest_sha[$d]}" >> "$tmp_manifest"
  done

  local now_iso=""
  now_iso="$(date -Iseconds 2>/dev/null || date +%Y-%m-%dT%H:%M:%S)"
  {
    printf 'INSTALL_TARGET=%s\n' "${RESOLVED_VERIFY_TARGET:-$OPT_TARGET}"
    printf 'INSTALL_SOURCE=%s\n' "${INSTALL_SOURCE}"
    printf 'INSTALL_VERSION=%s\n' "${INSTALL_VERSION}"
    printf 'INSTALL_TIMESTAMP=%s\n' "${now_iso}"
  } > "$tmp_metadata"

  local write_rc=0
  priv_execute --step "manifest" \
    --hint "Verify sudo privileges for updating ${manifest_file}." \
    -- install -m 0644 "$tmp_manifest" "${manifest_file}.tmp.$$" || write_rc=$?
  if (( write_rc == 0 )); then
    priv_execute --step "manifest" \
      --hint "Verify sudo privileges for updating ${manifest_file}." \
      -- mv -f "${manifest_file}.tmp.$$" "$manifest_file" || write_rc=$?
  fi
  if (( write_rc == 0 )); then
    priv_execute --step "metadata" \
      --hint "Verify sudo privileges for updating ${metadata_file}." \
      -- install -m 0644 "$tmp_metadata" "${metadata_file}.tmp.$$" || write_rc=$?
  fi
  if (( write_rc == 0 )); then
    priv_execute --step "metadata" \
      --hint "Verify sudo privileges for updating ${metadata_file}." \
      -- mv -f "${metadata_file}.tmp.$$" "$metadata_file" || write_rc=$?
  fi

  rm -f -- "$tmp_manifest" "$tmp_metadata"
  if (( created_tmp )); then
    rmdir "$tmp_base" 2>/dev/null || true
  fi

  if (( write_rc != 0 )); then
    return "$write_rc"
  fi
  log_out "[ok] Updated install manifest: ${manifest_file}"
  return 0
}

restore_or_remove_custom_install() {
  local state_dir=""
  state_dir="$(get_state_dir)"
  local backup_root="${state_dir}/backup"
  local manifest_file="${state_dir}/manifest.tsv"

  UNINSTALL_MODIFIED_SYSTEM=0
  UNINSTALL_TOUCHED_FCITX5=0

  if [[ ! -f "$manifest_file" ]]; then
    log_out "[skip] No custom Mozc installation manifest found (${manifest_file}); system files were not modified."
    log_out "[info] System apt packages can be managed with: sudo apt-get install --reinstall fcitx5-mozc mozc-server mozc-utils-gui"
    return 0
  fi

  local -a m_dests=()
  local -a m_modes=()
  local -a m_existeds=()
  local d="" mode="" existed="" sha=""
  while IFS=$'\t' read -r d mode existed sha; do
    [[ -z "$d" ]] && continue
    m_dests+=("$d")
    m_modes+=("$mode")
    m_existeds+=("$existed")
  done < "$manifest_file"

  if (( ${#m_dests[@]} == 0 )); then
    log_out "[info] Manifest is empty; removing state directory: ${state_dir}"
    priv_execute --step "uninstall-cleanup" -- rm -rf "$state_dir" || return $?
    return 0
  fi

  log_out "[info] Custom installation uninstall plan (${#m_dests[@]} files):"
  local i=0
  for (( i = 0; i < ${#m_dests[@]}; i++ )); do
    local dest="${m_dests[$i]}"
    local backup_path="${backup_root}${dest}"
    if [[ "${m_existeds[$i]}" == "1" ]] && [[ -e "$backup_path" || -L "$backup_path" ]]; then
      log_out "  - restore: ${dest} <- ${backup_path}"
    else
      log_out "  - remove:  ${dest}"
    fi
  done

  for (( i = 0; i < ${#m_dests[@]}; i++ )); do
    local dest="${m_dests[$i]}"
    local real_dest=""
    real_dest="$(sys_path "$dest")"
    local backup_path="${backup_root}${dest}"

    if [[ "$dest" == */fcitx5/* ]]; then
      UNINSTALL_TOUCHED_FCITX5=1
    fi

    if [[ "${m_existeds[$i]}" == "1" ]] && [[ -e "$backup_path" || -L "$backup_path" ]]; then
      local real_dest_dir=""
      real_dest_dir="$(dirname -- "$real_dest")"
      local tmp_restore="${real_dest}.mozc-custom.restore.$$"
      priv_execute --step "restore" \
        --hint "Verify sudo privileges for restoring ${real_dest}." \
        -- mkdir -p "$real_dest_dir" || return $?
      priv_execute --step "restore" \
        --hint "Verify sudo privileges for restoring ${real_dest}." \
        -- cp -a "$backup_path" "$tmp_restore" || return $?
      priv_execute --step "restore" \
        --hint "Verify sudo privileges for restoring ${real_dest}." \
        -- mv -f "$tmp_restore" "$real_dest" || {
          priv_execute --step "restore-cleanup" --no-check -- rm -f "$tmp_restore"
          return 1
        }
      if (( ! DRY_RUN )); then
        log_out "[ok] Restored original: ${dest}"
      fi
      UNINSTALL_MODIFIED_SYSTEM=1
    else
      if (( DRY_RUN )) || [[ -e "$real_dest" || -L "$real_dest" ]]; then
        priv_execute --step "remove" \
          --hint "Verify sudo privileges for removing ${real_dest}." \
          -- rm -f "$real_dest" || return $?
        if (( ! DRY_RUN )); then
          log_out "[ok] Removed custom file: ${dest}"
        fi
        UNINSTALL_MODIFIED_SYSTEM=1
      else
        log_out "[skip] Already absent: ${dest}"
      fi
    fi
  done

  priv_execute --step "uninstall-cleanup" \
    --hint "Verify sudo privileges for removing ${state_dir}." \
    -- rm -rf "$state_dir" || return $?
  if (( ! DRY_RUN )); then
    log_out "[ok] Removed custom install state: ${state_dir}"
  fi
  return 0
}

# --- User data paths ---

find_user_data_paths() {
  local home_dir="$1"
  FOUND_USER_DATA_PATHS=()

  local xdg_cfg=""
  xdg_cfg="$(rt_env_var XDG_CONFIG_HOME)"

  local -a candidates=()
  candidates+=("${home_dir}/.mozc")
  if [[ -n "$xdg_cfg" ]]; then
    candidates+=("${xdg_cfg%/}/mozc")
  fi
  candidates+=("${home_dir}/.config/mozc")

  local -a unique_candidates=()
  local c=""
  for c in "${candidates[@]}"; do
    if (( ${#unique_candidates[@]} == 0 )) || ! array_contains "$c" "${unique_candidates[@]}"; then
      unique_candidates+=("$c")
    fi
  done

  for c in "${unique_candidates[@]}"; do
    if [[ -e "$c" || -L "$c" ]]; then
      FOUND_USER_DATA_PATHS+=("$c")
    fi
  done
  return 0
}

remove_user_path() {
  local target="$1"
  if [[ -L "$target" || -f "$target" ]]; then
    rm -f -- "$target"
  elif [[ -d "$target" ]]; then
    rm -rf -- "$target"
  fi
}

# --- Verification ---

verify_installation() {
  local target_arg="$1"
  local after_install="${2:-0}"

  local state_dir=""
  state_dir="$(get_state_dir)"
  local backup_root="${state_dir}/backup"
  local manifest_file="${state_dir}/manifest.tsv"
  local metadata_file="${state_dir}/metadata.env"
  local multiarch="$GUARD_MULTIARCH"

  local effective_target="$target_arg"
  local has_manifest=0
  if [[ -f "$manifest_file" ]]; then
    has_manifest=1
  fi
  if [[ -z "$effective_target" ]]; then
    if read_metadata_file "$metadata_file" && [[ -n "$META_INSTALL_TARGET" ]]; then
      effective_target="$META_INSTALL_TARGET"
    else
      effective_target="fcitx5"
    fi
  fi

  if (( DRY_RUN )); then
    log_out "[dry-run] Verify Mozc Linux installation (target=${effective_target})"
    log_out "[dry-run] Check manifest/metadata under ${state_dir}"
    log_out "[dry-run] Check required binaries, permissions, stat, ldd, and config files"
    if [[ "$effective_target" == "fcitx5" || "$effective_target" == "package" ]]; then
      log_out "[dry-run] Check Fcitx5 addon/inputmethod configs, nm -D symbol, and fcitx5-remote -m mozc"
    fi
    return 0
  fi

  local -a failures=()

  # 1. Manifest & backup info / dpkg-query fallback
  if (( has_manifest )); then
    if read_metadata_file "$metadata_file"; then
      log_out "[info] Custom install metadata: target=${META_INSTALL_TARGET:-unknown}, source=${META_INSTALL_SOURCE:-unknown}, version=${META_INSTALL_VERSION:-unknown}, timestamp=${META_INSTALL_TIMESTAMP:-unknown}"
    fi
    local backup_count=0
    if [[ -d "$backup_root" ]]; then
      backup_count="$(find "$backup_root" -type f -o -type l | wc -l | tr -d '[:space:]')"
    fi
    log_out "[info] Backed-up original files: ${backup_count}"

    local m_dest="" m_mode="" m_existed="" m_sha=""
    while IFS=$'\t' read -r m_dest m_mode m_existed m_sha; do
      [[ -z "$m_dest" ]] && continue
      local real_m=""
      real_m="$(sys_path "$m_dest")"
      if [[ ! -e "$real_m" ]]; then
        failures+=("Manifest file is missing: ${m_dest}")
        continue
      fi
      if [[ -n "$m_sha" ]]; then
        local actual_sha=""
        actual_sha="$(compute_sha256 "$real_m" || true)"
        if [[ -n "$actual_sha" && "$actual_sha" != "$m_sha" ]]; then
          log_out "[WARN] SHA-256 mismatch for ${m_dest} (expected=${m_sha:0:12}..., actual=${actual_sha:0:12}...; may have been overwritten by apt upgrade or manual edit)"
        elif [[ -n "$actual_sha" ]]; then
          log_out "[ok] Manifest SHA-256 matches: ${m_dest}"
        fi
      fi
    done < "$manifest_file"
  else
    log_out "[info] No custom install manifest found (checking system installation)"
    if rt_which dpkg-query >/dev/null 2>&1; then
      execute --step "verify-dpkg" --capture --no-check --readonly -- \
        dpkg-query -W -f='${Package}=${Version}\n' fcitx5-mozc mozc-server mozc-utils-gui ibus-mozc
      if [[ -n "$(trim_text "$CMD_STDOUT")" ]]; then
        local pkg_line=""
        while IFS= read -r pkg_line; do
          pkg_line="$(trim_text "$pkg_line")"
          [[ -n "$pkg_line" ]] && log_out "[info] System package: ${pkg_line}"
        done <<< "$CMD_STDOUT"
      fi
    fi
  fi

  # 2. Build required file lists for effective_target
  local -a exec_bins=()
  local -a shared_libs=()
  local -a config_files=()

  case "$effective_target" in
    fcitx5)
      exec_bins=(
        "/usr/lib/mozc/mozc_server"
        "/usr/lib/mozc/mozc_tool"
      )
      shared_libs=(
        "/usr/lib/${multiarch}/fcitx5/fcitx5-mozc.so"
      )
      config_files=(
        "/usr/share/fcitx5/addon/mozc.conf"
        "/usr/share/fcitx5/inputmethod/mozc.conf"
      )
      ;;
    ibus)
      exec_bins=(
        "/usr/lib/mozc/mozc_server"
        "/usr/lib/mozc/mozc_tool"
        "/usr/lib/mozc/mozc_renderer"
        "/usr/lib/ibus-mozc/ibus-engine-mozc"
      )
      config_files=(
        "/usr/share/ibus/component/mozc.xml"
      )
      ;;
    package)
      exec_bins=(
        "/usr/lib/mozc/mozc_server"
        "/usr/lib/mozc/mozc_tool"
        "/usr/lib/mozc/mozc_renderer"
        "/usr/lib/ibus-mozc/ibus-engine-mozc"
        "/usr/bin/mozc_emacs_helper"
      )
      shared_libs=(
        "/usr/lib/${multiarch}/fcitx5/fcitx5-mozc.so"
      )
      config_files=(
        "/usr/share/ibus/component/mozc.xml"
        "/usr/share/emacs/site-lisp/emacs-mozc/mozc.el"
        "/usr/share/fcitx5/addon/mozc.conf"
        "/usr/share/fcitx5/inputmethod/mozc.conf"
      )
      ;;
    archive)
      if (( has_manifest )); then
        local a_dest="" a_mode="" a_existed="" a_sha=""
        while IFS=$'\t' read -r a_dest a_mode a_existed a_sha; do
          [[ -z "$a_dest" ]] && continue
          if [[ "$a_dest" == *.so ]]; then
            shared_libs+=("$a_dest")
          elif [[ "$a_mode" == *7* ]]; then
            exec_bins+=("$a_dest")
          else
            config_files+=("$a_dest")
          fi
        done < "$manifest_file"
      fi
      ;;
    *)
      failures+=("Unknown verification target: ${effective_target}")
      ;;
  esac

  # 3. Check existence, permissions, stat, and ldd
  local f=""
  if (( ${#exec_bins[@]} > 0 )); then
    for f in "${exec_bins[@]}"; do
      local real_f=""
      real_f="$(sys_path "$f")"
      if [[ ! -f "$real_f" ]]; then
        failures+=("Missing required binary: ${f}")
        continue
      fi
      if [[ ! -x "$real_f" ]]; then
        failures+=("Binary is not executable: ${f}")
      fi
      execute --step "verify-stat" --capture --no-check --readonly -- stat -c '%a %s %y' "$real_f"
      local stat_info=""
      stat_info="$(trim_text "$CMD_STDOUT")"
      log_out "[ok] Binary: ${f} (${stat_info:-present})"

      execute --step "verify-ldd" --capture --no-check --readonly -- ldd "$real_f"
      if [[ "$CMD_STDOUT" == *"not found"* || "$CMD_STDERR" == *"not found"* ]]; then
        failures+=("Unresolved shared library in ${f}: $(printf '%s' "$CMD_STDOUT" | grep 'not found' | tr '\n' '; ')")
      elif (( CMD_RC == 0 )); then
        log_out "[ok] Shared libraries resolved: ${f}"
      else
        log_out "[warn] ldd returned exit code ${CMD_RC} for ${f}"
      fi
    done
  fi

  if (( ${#shared_libs[@]} > 0 )); then
    for f in "${shared_libs[@]}"; do
      local real_f=""
      real_f="$(sys_path "$f")"
      if [[ ! -f "$real_f" ]]; then
        failures+=("Missing required shared library: ${f}")
        continue
      fi
      if [[ ! -r "$real_f" ]]; then
        failures+=("Shared library is not readable: ${f}")
      fi
      execute --step "verify-stat" --capture --no-check --readonly -- stat -c '%a %s %y' "$real_f"
      local stat_info=""
      stat_info="$(trim_text "$CMD_STDOUT")"
      log_out "[ok] Shared library: ${f} (${stat_info:-present})"

      execute --step "verify-ldd" --capture --no-check --readonly -- ldd "$real_f"
      if [[ "$CMD_STDOUT" == *"not found"* || "$CMD_STDERR" == *"not found"* ]]; then
        failures+=("Unresolved shared library in ${f}: $(printf '%s' "$CMD_STDOUT" | grep 'not found' | tr '\n' '; ')")
      elif (( CMD_RC == 0 )); then
        log_out "[ok] Shared libraries resolved: ${f}"
      else
        log_out "[warn] ldd returned exit code ${CMD_RC} for ${f}"
      fi

      if [[ "$f" == */fcitx5-mozc.so ]] && rt_which nm >/dev/null 2>&1; then
        execute --step "verify-nm" --capture --no-check --readonly -- nm -D "$real_f"
        if (( CMD_RC == 0 )); then
          if [[ "$CMD_STDOUT" == *"fcitx_addon_factory_instance"* ]]; then
            log_out "[ok] Exported symbol present in fcitx5-mozc.so: fcitx_addon_factory_instance"
          else
            failures+=("Missing expected symbol 'fcitx_addon_factory_instance' in ${f}")
          fi
        else
          log_out "[warn] nm -D could not inspect symbols of ${f}"
        fi
      fi
    done
  fi

  if (( ${#config_files[@]} > 0 )); then
    for f in "${config_files[@]}"; do
      local real_f=""
      real_f="$(sys_path "$f")"
      if [[ ! -f "$real_f" ]]; then
        failures+=("Missing required file: ${f}")
        continue
      fi
      if [[ ! -r "$real_f" ]]; then
        failures+=("File is not readable: ${f}")
      fi
      execute --step "verify-stat" --capture --no-check --readonly -- stat -c '%a %s %y' "$real_f"
      local stat_info=""
      stat_info="$(trim_text "$CMD_STDOUT")"
      log_out "[ok] File: ${f} (${stat_info:-present})"
    done
  fi

  # 4. Fcitx5 addon config content & live registration check
  if [[ "$effective_target" == "fcitx5" || "$effective_target" == "package" ]]; then
    local addon_conf=""
    addon_conf="$(sys_path "/usr/share/fcitx5/addon/mozc.conf")"
    if [[ -f "$addon_conf" ]]; then
      if grep -qE '^Library=fcitx5-mozc[[:space:]]*$' "$addon_conf" 2>/dev/null; then
        log_out "[ok] Fcitx5 addon config valid: /usr/share/fcitx5/addon/mozc.conf (Library=fcitx5-mozc)"
      else
        failures+=("Fcitx5 addon config /usr/share/fcitx5/addon/mozc.conf is missing 'Library=fcitx5-mozc'")
      fi
    fi

    local im_conf=""
    im_conf="$(sys_path "/usr/share/fcitx5/inputmethod/mozc.conf")"
    if [[ -f "$im_conf" ]]; then
      if grep -qE '^Addon=mozc[[:space:]]*$' "$im_conf" 2>/dev/null; then
        log_out "[ok] Fcitx5 inputmethod config valid: /usr/share/fcitx5/inputmethod/mozc.conf (Addon=mozc)"
      else
        failures+=("Fcitx5 inputmethod config /usr/share/fcitx5/inputmethod/mozc.conf is missing 'Addon=mozc'")
      fi
    fi

    if rt_which fcitx5-remote >/dev/null 2>&1; then
      execute --step "verify-fcitx5" --capture --no-check --readonly -- fcitx5-remote --check
      if (( CMD_RC == 0 )); then
        execute --step "verify-fcitx5" --capture --no-check --readonly -- fcitx5-remote -m mozc
        local im_out=""
        im_out="$(trim_text "$CMD_STDOUT")"
        if (( CMD_RC == 0 )) && [[ "$im_out" == "mozc" ]]; then
          log_out "[ok] Fcitx5 recognizes input method: mozc"
        else
          failures+=("fcitx5-remote -m mozc did not return 'mozc' (rc=${CMD_RC}, stdout='${im_out}')")
        fi
      else
        local remote_err=""
        remote_err="$(trim_text "$CMD_STDERR")"
        local lower_remote="${remote_err,,}"
        if [[ -z "$remote_err" || "$lower_remote" == *"dbus"* || "$lower_remote" == *"std::runtime_error"* ]]; then
          remote_err="Fcitx5 daemon not running or D-Bus unavailable"
        else
          remote_err="${remote_err%%$'\n'*}"
        fi
        log_out "[warn] Skipping live Fcitx5 IM check: ${remote_err}"
      fi
    else
      log_out "[warn] fcitx5-remote not found; skipping live Fcitx5 IM check"
    fi

    if is_gnome_desktop_env; then
      local ext_dir=""
      ext_dir="$(gnome_preedit_ext_dest_dir)"
      if [[ -f "${ext_dir}/extension.js" ]]; then
        if rt_which gnome-extensions >/dev/null 2>&1; then
          execute --step "verify-gnome-ext" --capture --no-check --readonly -- \
            gnome-extensions info "$GNOME_PREEDIT_EXT_UUID"
          if (( CMD_RC == 0 )) && [[ "$CMD_STDOUT" == *"ENABLED"* || "$CMD_STDOUT" == *"ACTIVE"* ]]; then
            log_out "[ok] GNOME Shell floating preedit extension active: ${GNOME_PREEDIT_EXT_UUID}"
          else
            log_out "[info] GNOME Shell floating preedit extension installed at ${ext_dir} (not yet active; log out/in and run \`gnome-extensions enable ${GNOME_PREEDIT_EXT_UUID}\`)"
          fi
        else
          log_out "[ok] GNOME Shell floating preedit extension installed: ${ext_dir}"
        fi
      else
        log_out "[info] GNOME Shell floating preedit extension not installed (${ext_dir})"
      fi
    fi
  fi

  # 5. Process status (informational)
  local uid=""
  uid="$(rt_geteuid)"
  execute --step "verify-ps" --capture --no-check --readonly -- ps -u "$uid" -o pid=,comm=
  if (( CMD_RC == 0 )); then
    local -a fcitx5_pids=()
    local -a server_pids=()
    local ps_line=""
    while IFS= read -r ps_line; do
      ps_line="$(trim_text "$ps_line")"
      [[ -z "$ps_line" ]] && continue
      local pid="${ps_line%%[[:space:]]*}"
      local comm=""
      comm="$(trim_text "${ps_line#"$pid"}")"
      comm="${comm##*/}"
      if [[ "$comm" == "fcitx5" ]]; then
        fcitx5_pids+=("$pid")
      elif [[ "$comm" == "mozc_server" ]]; then
        server_pids+=("$pid")
      fi
    done <<< "$CMD_STDOUT"

    if (( ${#fcitx5_pids[@]} > 0 )); then
      log_out "[info] Running fcitx5 PID(s): $(join_by ', ' "${fcitx5_pids[@]}")"
    else
      log_out "[info] fcitx5 is not currently running"
    fi
    if (( ${#server_pids[@]} > 0 )); then
      log_out "[info] Running mozc_server PID(s): $(join_by ', ' "${server_pids[@]}")"
    else
      log_out "[info] mozc_server is not currently running (starts on demand when Mozc is activated)"
    fi
  fi

  if (( ${#failures[@]} > 0 )); then
    local -a bullet_lines=()
    local item=""
    for item in "${failures[@]}"; do
      bullet_lines+=("  - ${item}")
    done
    fail_step "verify" \
      "Installation verification failed:"$'\n'"$(join_by $'\n' "${bullet_lines[@]}")" \
      "" \
      "Inspect the failing items above or re-run \`install\`."
    return $?
  fi

  log_out "[ok] All Mozc Linux installation checks passed."
  if (( after_install )); then
    log_out "[info] Note: If Fcitx5 does not pick up the updated Mozc plugin immediately, run \`fcitx5 -r -d\` or log out and back in."
  fi
  return 0
}

# --- Subcommands ---

cmd_doctor() {
  check_common_guards || return $?

  reset_checks
  collect_common_environment_checks

  if [[ "$OPT_DOCTOR_MODE" == "all" || "$OPT_DOCTOR_MODE" == "build" ]]; then
    collect_build_prerequisites "all"
  fi
  if [[ "$OPT_DOCTOR_MODE" == "all" || "$OPT_DOCTOR_MODE" == "ci" ]]; then
    collect_ci_prerequisites
  fi

  local has_failure=0
  local i=0
  for (( i = 0; i < ${#CHECK_NAMES[@]}; i++ )); do
    local st="${CHECK_STATUSES[$i]}"
    if [[ "$st" == "NG" ]]; then
      has_failure=1
    fi
    log_out "[${st}] ${CHECK_NAMES[$i]}: ${CHECK_DETAILS[$i]}"
  done

  if (( has_failure )); then
    collect_remediation_lines
    if (( ${#REMEDIATION_LINES[@]} > 0 )); then
      log_out ""
      log_out "Remediation:"
      local line=""
      for line in "${REMEDIATION_LINES[@]}"; do
        log_out "  - ${line}"
      done
    fi
    return 1
  fi

  log_out ""
  log_out "All diagnostic checks passed."
  return 0
}

cmd_verify() {
  check_common_guards || return $?
  DRY_RUN="$OPT_DRY_RUN"
  local target_arg=""
  if (( OPT_TARGET_EXPLICIT )); then
    target_arg="$OPT_TARGET"
  fi
  verify_installation "$target_arg" 0
}

cmd_uninstall() {
  check_common_guards || return $?
  DRY_RUN="$OPT_DRY_RUN"
  YES="$OPT_YES"

  restore_or_remove_custom_install || return $?

  if (( ! OPT_NO_RESTART )); then
    if (( DRY_RUN || UNINSTALL_MODIFIED_SYSTEM )); then
      terminate_mozc_processes 1 || return $?
    fi
  else
    log_out "[skip] Skipping Mozc process termination (--no-restart)."
  fi

  if (( UNINSTALL_MODIFIED_SYSTEM && UNINSTALL_TOUCHED_FCITX5 )); then
    uninstall_gnome_preedit_extension_if_present
    restart_fcitx5_if_needed 1
  fi

  find_user_data_paths "$HOME_DIR"
  if (( ! OPT_PURGE_USER_DATA )); then
    log_out "[info] User data was preserved (pass --purge-user-data to remove):"
    if (( ${#FOUND_USER_DATA_PATHS[@]} > 0 )); then
      local p=""
      for p in "${FOUND_USER_DATA_PATHS[@]}"; do
        log_out "  - ${p}"
      done
    else
      log_out "  - ${HOME_DIR}/.config/mozc (not present)"
      log_out "  - ${HOME_DIR}/.mozc (not present)"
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
    remove_user_path "$p" || return $?
    log_out "[ok] Removed user data: ${p}"
  done
  return 0
}

do_install_body() {
  if (( OPT_FROM_CI )); then
    acquire_from_ci "$OPT_TARGET" "$OPT_BRANCH" "$OPT_RUN_ID" || return $?
  elif [[ -n "$OPT_ARCHIVE" ]]; then
    acquire_from_archive "$OPT_ARCHIVE" || return $?
  else
    acquire_local_build "$OPT_TARGET" "$OPT_NO_SFRAME" || return $?
  fi

  # Print deployment plan
  log_out "[info] Deployment plan (${#STAGED_DESTS[@]} files):"
  local i=0
  for (( i = 0; i < ${#STAGED_DESTS[@]}; i++ )); do
    log_out "  - ${STAGED_SRCS[$i]} -> ${STAGED_DESTS[$i]} (mode=${STAGED_MODES[$i]})"
  done

  if (( ! DRY_RUN && ! YES )); then
    rt_confirm "Install and replace the Mozc system files listed above?"
    local confirm_rc=$?
    if (( confirm_rc == 2 )); then
      return 1
    elif (( confirm_rc != 0 )); then
      log_out "[info] Installation cancelled by user."
      return 0
    fi
  fi

  deploy_staged_files || return $?

  local include_ibus=0
  if [[ "$OPT_TARGET" == "ibus" || "$OPT_TARGET" == "package" ]] || \
     staged_has_dest "/usr/lib/ibus-mozc/ibus-engine-mozc"; then
    include_ibus=1
  fi

  if (( ! OPT_NO_RESTART )); then
    terminate_mozc_processes "$include_ibus" || return $?
  else
    log_out "[skip] Skipping Mozc process termination (--no-restart)."
  fi

  local has_fcitx5=0
  if staged_includes_fcitx5; then
    has_fcitx5=1
  fi
  install_gnome_preedit_extension_if_applicable "$has_fcitx5"
  restart_fcitx5_if_needed "$has_fcitx5"

  verify_installation "${RESOLVED_VERIFY_TARGET:-$OPT_TARGET}" 1 || return $?
  return 0
}

cmd_install() {
  check_common_guards || return $?
  DRY_RUN="$OPT_DRY_RUN"
  YES="$OPT_YES"
  ACQUIRED_CLEANUP_DIR=""

  local rc=0
  do_install_body || rc=$?

  if [[ -n "$ACQUIRED_CLEANUP_DIR" ]]; then
    if (( DRY_RUN )); then
      log_out "[dry-run] rm -rf $(shell_quote "$ACQUIRED_CLEANUP_DIR")"
    elif [[ -e "$ACQUIRED_CLEANUP_DIR" ]]; then
      rm -rf -- "$ACQUIRED_CLEANUP_DIR"
      log_out "[ok] Cleaned up temporary directory: ${ACQUIRED_CLEANUP_DIR}"
    fi
  fi

  return "$rc"
}

# --- CLI argument parsing ---

print_usage() {
  local sub="${1:-}"
  case "$sub" in
    doctor)
      cat <<'EOF'
Usage: mozc_install.sh doctor [OPTIONS]

Check Linux desktop environment, Fcitx5 runtime, build dependencies, and CI prerequisites.

Options:
  --mode all|build|ci  Diagnostic scope (default: all)
  -h, --help           Show this help message
EOF
      ;;
    install)
      cat <<'EOF'
Usage: mozc_install.sh install [OPTIONS]

Build or acquire Linux Mozc binaries and install them with backup/atomic replacement.

Options:
  --target fcitx5|ibus|package  Target install set (default: fcitx5)
  --from-ci                     Download artifacts from GitHub Actions (linux.yaml)
  --branch <BRANCH>             Git branch for --from-ci (default: current Git branch)
  --run-id <ID>                 Specific GitHub Actions Run ID for --from-ci (numeric)
  --artifact <NAME>             Explicit CI artifact name (repeatable or comma-separated)
  --archive <PATH>              Install from an existing local .zip file or directory
  --no-sframe                   Pass --config no_sframe to Bazel (local build only)
  --no-restart                  Skip stopping Mozc processes and restarting Fcitx5
  --dry-run                     Print planned commands and steps without modifying the system
  -y, --yes                     Skip confirmation prompts
  -h, --help                    Show this help message
EOF
      ;;
    verify)
      cat <<'EOF'
Usage: mozc_install.sh verify [OPTIONS]

Verify installed Mozc binaries, shared libraries, Fcitx5 configuration, and manifest state.

Options:
  --target fcitx5|ibus|package  Target set to verify (default: manifest target, or fcitx5)
  -h, --help                    Show this help message
EOF
      ;;
    uninstall)
      cat <<'EOF'
Usage: mozc_install.sh uninstall [OPTIONS]

Restore original system files from backup and remove custom-installed Mozc files.

Options:
  --purge-user-data  Also delete Mozc user data (~/.config/mozc, $XDG_CONFIG_HOME/mozc, ~/.mozc)
  --no-restart       Skip stopping Mozc processes and restarting Fcitx5
  --dry-run          Print planned commands and steps without modifying the system
  -y, --yes          Skip confirmation prompts
  -h, --help         Show this help message
EOF
      ;;
    *)
      cat <<'EOF'
Usage: mozc_install.sh <SUBCOMMAND> [OPTIONS]

Linux installation and management CLI for mozc-custom-linux.

Subcommands:
  doctor     Diagnose Linux desktop, Fcitx5, build, and CI prerequisites
  install    Build or download Mozc and install with backup and atomic replacement
  verify     Verify installed Mozc binaries, Fcitx5 integration, and manifest
  uninstall  Restore backed-up system files and remove custom-installed Mozc files

Run `mozc_install.sh <SUBCOMMAND> --help` for subcommand options.
EOF
      ;;
  esac
}

add_artifact_option() {
  local raw="$1"
  local part=""
  local IFS=','
  local -a parts=()
  read -r -a parts <<< "$raw"
  for part in "${parts[@]}"; do
    part="$(trim_text "$part")"
    if [[ -n "$part" ]]; then
      if (( ${#OPT_ARTIFACTS[@]} == 0 )) || ! array_contains "$part" "${OPT_ARTIFACTS[@]}"; then
        OPT_ARTIFACTS+=("$part")
      fi
    fi
  done
}

parse_and_validate_args() {
  PARSED_SUBCOMMAND=""
  OPT_TARGET="fcitx5"
  OPT_TARGET_EXPLICIT=0
  OPT_FROM_CI=0
  OPT_BRANCH=""
  OPT_RUN_ID=""
  OPT_ARTIFACTS=()
  OPT_ARCHIVE=""
  OPT_NO_SFRAME=0
  OPT_NO_RESTART=0
  OPT_DRY_RUN=0
  OPT_YES=0
  OPT_PURGE_USER_DATA=0
  OPT_DOCTOR_MODE="all"
  OPT_SHOW_HELP=0

  if (( $# == 0 )); then
    fail_step "args" "Missing subcommand." "" "Run with --help to see available subcommands (doctor, install, verify, uninstall)."
    return 2
  fi

  case "$1" in
    -h|--help)
      OPT_SHOW_HELP=1
      return 0
      ;;
    doctor|install|verify|uninstall)
      PARSED_SUBCOMMAND="$1"
      shift
      ;;
    *)
      fail_step "args" "Unknown subcommand: '$1'." "" "Valid subcommands: doctor, install, verify, uninstall."
      return 2
      ;;
  esac

  while (( $# > 0 )); do
    local opt="$1"
    local has_val=0
    local val=""

    if [[ "$opt" == --*=* ]]; then
      val="${opt#*=}"
      opt="${opt%%=*}"
      has_val=1
    fi

    case "$opt" in
      -h|--help)
        OPT_SHOW_HELP=1
        return 0
        ;;
      --target)
        if [[ "$PARSED_SUBCOMMAND" != "install" && "$PARSED_SUBCOMMAND" != "verify" ]]; then
          fail_step "args" "Option --target is not valid for '${PARSED_SUBCOMMAND}'." "" "Run \`mozc_install.sh ${PARSED_SUBCOMMAND} --help\`."
          return 2
        fi
        if (( ! has_val )); then
          if (( $# < 2 )); then
            fail_step "args" "Option --target requires a value." "" "Choose one of: fcitx5, ibus, package."
            return 2
          fi
          val="$2"
          shift
        fi
        OPT_TARGET="$val"
        OPT_TARGET_EXPLICIT=1
        shift
        ;;
      --mode)
        if [[ "$PARSED_SUBCOMMAND" != "doctor" ]]; then
          fail_step "args" "Option --mode is only valid for 'doctor'." "" "Run \`mozc_install.sh ${PARSED_SUBCOMMAND} --help\`."
          return 2
        fi
        if (( ! has_val )); then
          if (( $# < 2 )); then
            fail_step "args" "Option --mode requires a value." "" "Choose one of: all, build, ci."
            return 2
          fi
          val="$2"
          shift
        fi
        OPT_DOCTOR_MODE="$val"
        shift
        ;;
      --from-ci)
        if [[ "$PARSED_SUBCOMMAND" != "install" ]]; then
          fail_step "args" "Option --from-ci is only valid for 'install'." "" "Run \`mozc_install.sh ${PARSED_SUBCOMMAND} --help\`."
          return 2
        fi
        if (( has_val )); then
          fail_step "args" "Option --from-ci does not take a value." "" "Use --from-ci without '='."
          return 2
        fi
        OPT_FROM_CI=1
        shift
        ;;
      --branch)
        if [[ "$PARSED_SUBCOMMAND" != "install" ]]; then
          fail_step "args" "Option --branch is only valid for 'install'." "" "Run \`mozc_install.sh ${PARSED_SUBCOMMAND} --help\`."
          return 2
        fi
        if (( ! has_val )); then
          if (( $# < 2 )); then
            fail_step "args" "Option --branch requires a value." "" "Pass --branch <BRANCH>."
            return 2
          fi
          val="$2"
          shift
        fi
        OPT_BRANCH="$val"
        shift
        ;;
      --run-id)
        if [[ "$PARSED_SUBCOMMAND" != "install" ]]; then
          fail_step "args" "Option --run-id is only valid for 'install'." "" "Run \`mozc_install.sh ${PARSED_SUBCOMMAND} --help\`."
          return 2
        fi
        if (( ! has_val )); then
          if (( $# < 2 )); then
            fail_step "args" "Option --run-id requires a value." "" "Pass --run-id <ID>."
            return 2
          fi
          val="$2"
          shift
        fi
        OPT_RUN_ID="$val"
        shift
        ;;
      --artifact)
        if [[ "$PARSED_SUBCOMMAND" != "install" ]]; then
          fail_step "args" "Option --artifact is only valid for 'install'." "" "Run \`mozc_install.sh ${PARSED_SUBCOMMAND} --help\`."
          return 2
        fi
        if (( ! has_val )); then
          if (( $# < 2 )); then
            fail_step "args" "Option --artifact requires a value." "" "Pass --artifact <NAME>."
            return 2
          fi
          val="$2"
          shift
        fi
        if [[ -z "$(trim_text "$val")" ]]; then
          fail_step "args" "Option --artifact cannot be empty." "" "Pass a valid artifact name."
          return 2
        fi
        add_artifact_option "$val"
        shift
        ;;
      --archive)
        if [[ "$PARSED_SUBCOMMAND" != "install" ]]; then
          fail_step "args" "Option --archive is only valid for 'install'." "" "Run \`mozc_install.sh ${PARSED_SUBCOMMAND} --help\`."
          return 2
        fi
        if (( ! has_val )); then
          if (( $# < 2 )); then
            fail_step "args" "Option --archive requires a value." "" "Pass --archive <PATH>."
            return 2
          fi
          val="$2"
          shift
        fi
        OPT_ARCHIVE="$val"
        shift
        ;;
      --no-sframe)
        if [[ "$PARSED_SUBCOMMAND" != "install" ]]; then
          fail_step "args" "Option --no-sframe is only valid for 'install'." "" "Run \`mozc_install.sh ${PARSED_SUBCOMMAND} --help\`."
          return 2
        fi
        if (( has_val )); then
          fail_step "args" "Option --no-sframe does not take a value." "" "Use --no-sframe without '='."
          return 2
        fi
        OPT_NO_SFRAME=1
        shift
        ;;
      --no-restart)
        if [[ "$PARSED_SUBCOMMAND" != "install" && "$PARSED_SUBCOMMAND" != "uninstall" ]]; then
          fail_step "args" "Option --no-restart is only valid for 'install' and 'uninstall'." "" "Run \`mozc_install.sh ${PARSED_SUBCOMMAND} --help\`."
          return 2
        fi
        if (( has_val )); then
          fail_step "args" "Option --no-restart does not take a value." "" "Use --no-restart without '='."
          return 2
        fi
        OPT_NO_RESTART=1
        shift
        ;;
      --dry-run)
        if [[ "$PARSED_SUBCOMMAND" != "install" && "$PARSED_SUBCOMMAND" != "uninstall" ]]; then
          fail_step "args" "Option --dry-run is only valid for 'install' and 'uninstall'." "" "Run \`mozc_install.sh ${PARSED_SUBCOMMAND} --help\`."
          return 2
        fi
        if (( has_val )); then
          fail_step "args" "Option --dry-run does not take a value." "" "Use --dry-run without '='."
          return 2
        fi
        OPT_DRY_RUN=1
        shift
        ;;
      -y|--yes)
        if [[ "$PARSED_SUBCOMMAND" != "install" && "$PARSED_SUBCOMMAND" != "uninstall" ]]; then
          fail_step "args" "Option ${opt} is only valid for 'install' and 'uninstall'." "" "Run \`mozc_install.sh ${PARSED_SUBCOMMAND} --help\`."
          return 2
        fi
        if (( has_val )); then
          fail_step "args" "Option ${opt} does not take a value." "" "Use ${opt} without '='."
          return 2
        fi
        OPT_YES=1
        shift
        ;;
      --purge-user-data)
        if [[ "$PARSED_SUBCOMMAND" != "uninstall" ]]; then
          fail_step "args" "Option --purge-user-data is only valid for 'uninstall'." "" "Run \`mozc_install.sh ${PARSED_SUBCOMMAND} --help\`."
          return 2
        fi
        if (( has_val )); then
          fail_step "args" "Option --purge-user-data does not take a value." "" "Use --purge-user-data without '='."
          return 2
        fi
        OPT_PURGE_USER_DATA=1
        shift
        ;;
      *)
        fail_step "args" "Unknown option for '${PARSED_SUBCOMMAND}': '$1'." "" "Run \`mozc_install.sh ${PARSED_SUBCOMMAND} --help\`."
        return 2
        ;;
    esac
  done

  # Cross-option validation
  case "$PARSED_SUBCOMMAND" in
    doctor)
      case "$OPT_DOCTOR_MODE" in
        all|build|ci) ;;
        *)
          fail_step "args" "Invalid --mode value: '${OPT_DOCTOR_MODE}'." "" "Choose one of: all, build, ci."
          return 2
          ;;
      esac
      ;;
    verify)
      case "$OPT_TARGET" in
        fcitx5|ibus|package) ;;
        *)
          fail_step "args" "Invalid --target value: '${OPT_TARGET}'." "" "Choose one of: fcitx5, ibus, package."
          return 2
          ;;
      esac
      ;;
    install)
      case "$OPT_TARGET" in
        fcitx5|ibus|package) ;;
        *)
          fail_step "args" "Invalid --target value: '${OPT_TARGET}'." "" "Choose one of: fcitx5, ibus, package."
          return 2
          ;;
      esac

      if (( OPT_FROM_CI )) && [[ -n "$OPT_ARCHIVE" ]]; then
        fail_step "args" "--from-ci and --archive cannot be used together." "" "Choose either --from-ci or --archive."
        return 2
      fi

      if (( ! OPT_FROM_CI )); then
        if [[ -n "$OPT_BRANCH" || -n "$OPT_RUN_ID" || ${#OPT_ARTIFACTS[@]} -gt 0 ]]; then
          fail_step "args" "--branch, --run-id, and --artifact require --from-ci." "" "Add --from-ci or remove CI-only options."
          return 2
        fi
      else
        if [[ -n "$OPT_BRANCH" && -n "$OPT_RUN_ID" ]]; then
          fail_step "args" "--branch and --run-id cannot be used together." "" "Specify either --branch or --run-id."
          return 2
        fi
        if [[ -n "$OPT_RUN_ID" && ! "$OPT_RUN_ID" =~ ^[0-9]+$ ]]; then
          fail_step "args" "Invalid --run-id value '${OPT_RUN_ID}': must be numeric." "" "Pass a numeric GitHub Actions Run ID."
          return 2
        fi
      fi

      if (( OPT_NO_SFRAME )) && (( OPT_FROM_CI || ${#OPT_ARCHIVE} > 0 )); then
        fail_step "args" "--no-sframe is only valid for local builds (cannot be combined with --from-ci or --archive)." "" "Remove --no-sframe when installing from CI or an archive."
        return 2
      fi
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
    doctor)
      cmd_doctor
      ;;
    install)
      cmd_install
      ;;
    verify)
      cmd_verify
      ;;
    uninstall)
      cmd_uninstall
      ;;
    *)
      fail_step "args" "Unhandled subcommand: '${PARSED_SUBCOMMAND}'."
      return 2
      ;;
  esac
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
  exit $?
fi
