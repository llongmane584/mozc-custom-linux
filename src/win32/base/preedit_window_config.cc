// Copyright 2026, Mozc Custom Contributors.
// All rights reserved.
//
// Redistribution and use in source and binary forms, with or without
// modification, are permitted provided that the following conditions are
// met:
//
//     * Redistributions of source code must retain the above copyright
// notice, this list of conditions and the following disclaimer.
//     * Redistributions in binary form must reproduce the above
// copyright notice, this list of conditions and the following disclaimer
// in the documentation and/or other materials provided with the
// distribution.
//     * Neither the name of the copyright holder nor the names of its
// contributors may be used to endorse or promote products derived from
// this software without specific prior written permission.
//
// THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
// "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
// LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
// A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
// OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
// SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
// LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
// DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
// THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
// (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
// OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

#include "win32/base/preedit_window_config.h"

#include <windows.h>

#include <array>
#include <cstddef>
#include <optional>
#include <string>
#include <string_view>
#include <utility>

#include "absl/log/log.h"
#include "absl/status/status.h"
#include "absl/status/statusor.h"
#include "absl/strings/ascii.h"
#include "absl/strings/match.h"
#include "absl/strings/str_cat.h"
#include "absl/strings/str_split.h"
#include "absl/strings/string_view.h"
#include "base/config_file_stream.h"
#include "base/file_util.h"
#include "base/win32/wide_char.h"
#include "base/win32/win_sandbox.h"

namespace mozc {
namespace win32 {
namespace {

constexpr std::array<absl::string_view, 21> kDefaultTargetProcessNames = {
    // Terminal emulators / consoles
    "windowsterminal.exe",
    "wezterm-gui.exe",
    "wezterm.exe",
    "alacritty.exe",
    "ghostty.exe",
    "pwsh.exe",
    "powershell.exe",
    "cmd.exe",
    "conhost.exe",
    "mintty.exe",
    "hyper.exe",
    "tabby.exe",
    "rio.exe",
    "warp.exe",
    // IDEs / editors with integrated terminals
    "code.exe",
    "code - insiders.exe",
    "cursor.exe",
    "windsurf.exe",
    "antigravity.exe",
    "studio64.exe",
    "zed.exe",
};

constexpr absl::string_view kUtf8Bom = "\xEF\xBB\xBF";

bool ContainsProcessName(const ProcessNameSet& processes,
                         absl::string_view normalized_name) {
  if (processes.find(normalized_name) != processes.end()) {
    return true;
  }
  for (const std::string& entry : processes) {
    if (NormalizeProcessName(entry) == normalized_name) {
      return true;
    }
  }
  return false;
}

ProcessNameSet NormalizeProcessNameSet(const ProcessNameSet& processes) {
  ProcessNameSet normalized;
  for (const std::string& entry : processes) {
    std::string name = NormalizeProcessName(entry);
    if (!name.empty()) {
      normalized.insert(std::move(name));
    }
  }
  return normalized;
}

bool HasStreamPrefix(absl::string_view path) {
  return absl::StartsWith(path, "user://") ||
         absl::StartsWith(path, "file://") ||
         absl::StartsWith(path, "system://") ||
         absl::StartsWith(path, "memory://");
}

}  // namespace

PreeditWindowMode ParsePreeditWindowMode(absl::string_view value) {
  const std::string lowered =
      absl::AsciiStrToLower(absl::StripAsciiWhitespace(value));
  if (lowered == "always") {
    return PreeditWindowMode::kAlways;
  }
  if (lowered == "off") {
    return PreeditWindowMode::kOff;
  }
  return PreeditWindowMode::kAuto;
}

absl::string_view PreeditWindowModeToString(PreeditWindowMode mode) {
  switch (mode) {
    case PreeditWindowMode::kAlways:
      return "always";
    case PreeditWindowMode::kOff:
      return "off";
    case PreeditWindowMode::kAuto:
    default:
      return "auto";
  }
}

std::string NormalizeProcessName(absl::string_view process_name) {
  absl::string_view trimmed = absl::StripAsciiWhitespace(process_name);
  if (trimmed.empty()) {
    return "";
  }
  const size_t sep_pos = trimmed.find_last_of("\\/");
  if (sep_pos != absl::string_view::npos) {
    trimmed.remove_prefix(sep_pos + 1);
  }
  trimmed = absl::StripAsciiWhitespace(trimmed);
  if (trimmed.empty()) {
    return "";
  }
  return absl::AsciiStrToLower(trimmed);
}

std::string NormalizeProcessName(std::wstring_view process_name) {
  return NormalizeProcessName(WideToUtf8(process_name));
}

bool IsDefaultPreeditWindowTargetProcess(absl::string_view process_name) {
  const std::string normalized = NormalizeProcessName(process_name);
  if (normalized.empty()) {
    return false;
  }
  for (absl::string_view candidate : kDefaultTargetProcessNames) {
    if (normalized == candidate) {
      return true;
    }
  }
  return false;
}

bool ShouldShowPreeditWindow(absl::string_view process_name,
                             PreeditWindowMode mode,
                             const ProcessNameSet& additional_processes,
                             const ProcessNameSet& excluded_processes) {
  switch (mode) {
    case PreeditWindowMode::kOff:
      return false;
    case PreeditWindowMode::kAlways:
      return true;
    case PreeditWindowMode::kAuto:
      break;
  }
  const std::string normalized = NormalizeProcessName(process_name);
  if (normalized.empty()) {
    return false;
  }
  if (ContainsProcessName(excluded_processes, normalized)) {
    return false;
  }
  if (ContainsProcessName(additional_processes, normalized)) {
    return true;
  }
  return IsDefaultPreeditWindowTargetProcess(normalized);
}

bool ShouldShowPreeditWindow(absl::string_view process_name,
                             const PreeditWindowConfigData& config) {
  return ShouldShowPreeditWindow(process_name, config.mode,
                                 config.additional_processes,
                                 config.excluded_processes);
}

PreeditWindowConfigData ParsePreeditWindowConfig(absl::string_view content) {
  PreeditWindowConfigData data;
  if (absl::StartsWith(content, kUtf8Bom)) {
    content.remove_prefix(kUtf8Bom.size());
  }
  for (absl::string_view raw_line : absl::StrSplit(content, '\n')) {
    const absl::string_view line = absl::StripAsciiWhitespace(raw_line);
    if (line.empty() || line.front() == '#' || line.front() == ';') {
      continue;
    }
    const size_t eq_pos = line.find('=');
    if (eq_pos == absl::string_view::npos) {
      continue;
    }
    const std::string key = absl::AsciiStrToLower(
        absl::StripAsciiWhitespace(line.substr(0, eq_pos)));
    const absl::string_view value =
        absl::StripAsciiWhitespace(line.substr(eq_pos + 1));

    if (key == "mode") {
      data.mode = ParsePreeditWindowMode(value);
    } else if (key == "additional") {
      std::string normalized = NormalizeProcessName(value);
      if (!normalized.empty()) {
        data.additional_processes.insert(std::move(normalized));
      }
    } else if (key == "excluded") {
      std::string normalized = NormalizeProcessName(value);
      if (!normalized.empty()) {
        data.excluded_processes.insert(std::move(normalized));
      }
    }
  }
  return data;
}

std::string SerializePreeditWindowConfig(
    const PreeditWindowConfigData& config) {
  std::string out;
  absl::StrAppend(&out, "mode=", PreeditWindowModeToString(config.mode), "\n");
  for (const std::string& process :
       NormalizeProcessNameSet(config.additional_processes)) {
    absl::StrAppend(&out, "additional=", process, "\n");
  }
  for (const std::string& process :
       NormalizeProcessNameSet(config.excluded_processes)) {
    absl::StrAppend(&out, "excluded=", process, "\n");
  }
  return out;
}

FilePreeditWindowConfigStorage::FilePreeditWindowConfigStorage(
    absl::string_view config_filename)
    : config_filename_(config_filename) {}

std::string FilePreeditWindowConfigStorage::ResolvePath() const {
  if (config_filename_.empty()) {
    return "";
  }
  if (HasStreamPrefix(config_filename_)) {
    return ConfigFileStream::GetFileName(config_filename_);
  }
  return config_filename_;
}

std::optional<std::string> FilePreeditWindowConfigStorage::Read() const {
  const std::string path = ResolvePath();
  if (path.empty()) {
    return std::nullopt;
  }
  const absl::StatusOr<std::string> contents = FileUtil::GetContents(path);
  if (!contents.ok()) {
    return std::nullopt;
  }
  return *contents;
}

bool FilePreeditWindowConfigStorage::Write(absl::string_view content) {
  const std::string path = ResolvePath();
  if (path.empty()) {
    return false;
  }

  const std::string parent_dir = FileUtil::Dirname(path);
  if (!parent_dir.empty() && !FileUtil::DirectoryExists(parent_dir).ok()) {
    const absl::Status dir_status = FileUtil::CreateDirectory(parent_dir);
    if (!dir_status.ok() && !absl::IsAlreadyExists(dir_status)) {
      LOG(WARNING) << "Failed to create config directory " << parent_dir << ": "
                   << dir_status;
      return false;
    }
  }

  const std::string tmp_path = absl::StrCat(
      path, ".", ::GetCurrentProcessId(), ".", ::GetCurrentThreadId(), ".tmp");
  if (const absl::Status status = FileUtil::SetContents(tmp_path, content);
      !status.ok()) {
    LOG(WARNING) << "Failed to write temporary preedit config " << tmp_path
                 << ": " << status;
    FileUtil::UnlinkIfExists(tmp_path).IgnoreError();
    return false;
  }

  // Grant read access to ALL APPLICATION PACKAGES before atomically replacing
  // the target file so AppContainer processes (e.g., Windows Terminal) never
  // observe an unreadable window.
  if (!WinSandbox::EnsureAllApplicationPackagesPermisssion(
          Utf8ToWide(tmp_path),
          WinSandbox::AppContainerVisibilityType::kConfigFile)) {
    LOG(WARNING) << "Failed to set AppContainer read permission on "
                 << tmp_path;
  }

  if (const absl::Status status = FileUtil::AtomicRename(tmp_path, path);
      !status.ok()) {
    LOG(WARNING) << "Failed to atomically replace preedit config " << path
                 << ": " << status;
    FileUtil::UnlinkIfExists(tmp_path).IgnoreError();
    return false;
  }

  if (!WinSandbox::EnsureAllApplicationPackagesPermisssion(
          Utf8ToWide(path),
          WinSandbox::AppContainerVisibilityType::kConfigFile)) {
    LOG(WARNING) << "Failed to verify AppContainer read permission on " << path;
  }

  return true;
}

FallbackPreeditWindowConfigStorage::FallbackPreeditWindowConfigStorage(
    PreeditWindowConfigStorage* primary_storage,
    FallbackWriter fallback_writer)
    : primary_storage_(primary_storage),
      fallback_writer_(std::move(fallback_writer)) {}

std::optional<std::string> FallbackPreeditWindowConfigStorage::Read() const {
  if (primary_storage_ == nullptr) {
    return std::nullopt;
  }
  return primary_storage_->Read();
}

bool FallbackPreeditWindowConfigStorage::Write(absl::string_view content) {
  if (primary_storage_ != nullptr && primary_storage_->Write(content)) {
    return true;
  }
  if (fallback_writer_) {
    return fallback_writer_(content);
  }
  return false;
}

PreeditWindowConfig::PreeditWindowConfig(PreeditWindowConfigStorage* storage)
    : custom_storage_(storage) {}

PreeditWindowConfigData PreeditWindowConfig::Load() const {
  const std::optional<std::string> raw = storage()->Read();
  if (!raw.has_value()) {
    return PreeditWindowConfigData{};
  }
  return ParsePreeditWindowConfig(*raw);
}

bool PreeditWindowConfig::Save(const PreeditWindowConfigData& config) {
  return storage()->Write(SerializePreeditWindowConfig(config));
}

PreeditWindowMode PreeditWindowConfig::LoadMode() const {
  return Load().mode;
}

bool PreeditWindowConfig::SaveMode(PreeditWindowMode mode) {
  PreeditWindowConfigData data = Load();
  data.mode = mode;
  return Save(data);
}

ProcessNameSet PreeditWindowConfig::LoadAdditionalProcesses() const {
  return Load().additional_processes;
}

ProcessNameSet PreeditWindowConfig::LoadExcludedProcesses() const {
  return Load().excluded_processes;
}

bool PreeditWindowConfig::ShouldShowForProcess(
    absl::string_view process_name) const {
  return ShouldShowPreeditWindow(process_name, Load());
}

bool PreeditWindowConfig::ShouldShowForProcess(
    std::wstring_view process_name) const {
  return ShouldShowForProcess(WideToUtf8(process_name));
}

bool PreeditWindowConfig::IsProcessEnabledInAutoMode(
    absl::string_view process_name) const {
  const PreeditWindowConfigData data = Load();
  return ShouldShowPreeditWindow(process_name, PreeditWindowMode::kAuto,
                                 data.additional_processes,
                                 data.excluded_processes);
}

bool PreeditWindowConfig::IsProcessEnabledInAutoMode(
    std::wstring_view process_name) const {
  return IsProcessEnabledInAutoMode(WideToUtf8(process_name));
}

bool PreeditWindowConfig::ToggleProcessInAutoMode(
    absl::string_view process_name) {
  const std::string normalized = NormalizeProcessName(process_name);
  if (normalized.empty()) {
    return false;
  }

  PreeditWindowConfigData data = Load();
  const bool currently_enabled = ShouldShowPreeditWindow(
      normalized, PreeditWindowMode::kAuto, data.additional_processes,
      data.excluded_processes);

  if (currently_enabled) {
    data.additional_processes.erase(normalized);
    if (IsDefaultPreeditWindowTargetProcess(normalized)) {
      data.excluded_processes.insert(normalized);
    }
  } else {
    data.excluded_processes.erase(normalized);
    if (!IsDefaultPreeditWindowTargetProcess(normalized)) {
      data.additional_processes.insert(normalized);
    }
  }

  return Save(data);
}

bool PreeditWindowConfig::ToggleProcessInAutoMode(
    std::wstring_view process_name) {
  return ToggleProcessInAutoMode(WideToUtf8(process_name));
}

}  // namespace win32
}  // namespace mozc
