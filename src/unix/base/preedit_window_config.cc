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

#include "unix/base/preedit_window_config.h"

#include <unistd.h>

#include <array>
#include <atomic>
#include <cstddef>
#include <cstdint>
#include <filesystem>
#include <optional>
#include <string>
#include <system_error>
#include <utility>

#include "absl/log/log.h"
#include "absl/status/status.h"
#include "absl/status/statusor.h"
#include "absl/strings/ascii.h"
#include "absl/strings/match.h"
#include "absl/strings/str_cat.h"
#include "absl/strings/str_split.h"
#include "absl/strings/string_view.h"
#include "absl/strings/strip.h"
#include "base/config_file_stream.h"
#include "base/file_util.h"

namespace mozc::unix_base {
namespace {

constexpr std::array<absl::string_view, 41> kDefaultTargetProgramNames = {
    // Terminal emulators (24)
    "gnome-terminal",
    "gnome-terminal-server",
    "kgx",
    "ptyxis",
    "alacritty",
    "wezterm",
    "wezterm-gui",
    "ghostty",
    "kitty",
    "foot",
    "footclient",
    "konsole",
    "tilix",
    "terminator",
    "xterm",
    "urxvt",
    "rxvt-unicode",
    "st",
    "rio",
    "warp-terminal",
    "tabby",
    "hyper",
    "xfce4-terminal",
    "mate-terminal",
    // IDEs / editors with integrated terminals (17)
    "code",
    "code-insiders",
    "cursor",
    "windsurf",
    "antigravity",
    "studio",
    "studio.sh",
    "zed",
    "zed-editor",
    "idea",
    "idea.sh",
    "pycharm",
    "pycharm.sh",
    "clion",
    "clion.sh",
    "goland",
    "goland.sh",
};

constexpr absl::string_view kUtf8Bom = "\xEF\xBB\xBF";

bool ContainsProgramName(const ProgramNameSet& programs,
                         absl::string_view normalized_name) {
  if (programs.find(normalized_name) != programs.end()) {
    return true;
  }
  for (const std::string& entry : programs) {
    if (NormalizeProgramName(entry) == normalized_name) {
      return true;
    }
  }
  return false;
}

ProgramNameSet NormalizeProgramNameSet(const ProgramNameSet& programs) {
  ProgramNameSet normalized;
  for (const std::string& entry : programs) {
    std::string name = NormalizeProgramName(entry);
    if (!name.empty()) {
      normalized.insert(std::move(name));
    }
  }
  return normalized;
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

std::string NormalizeProgramName(absl::string_view program_name) {
  if (program_name.find_first_of("\r\n") != absl::string_view::npos) {
    return "";
  }
  absl::string_view trimmed = absl::StripAsciiWhitespace(program_name);
  if (trimmed.empty()) {
    return "";
  }
  const size_t sep_pos = trimmed.find_last_of('/');
  if (sep_pos != absl::string_view::npos) {
    trimmed.remove_prefix(sep_pos + 1);
  }
  trimmed = absl::StripAsciiWhitespace(trimmed);
  if (trimmed.empty()) {
    return "";
  }
  return absl::AsciiStrToLower(trimmed);
}

bool IsDefaultPreeditWindowTargetProgram(absl::string_view program_name) {
  const std::string normalized = NormalizeProgramName(program_name);
  if (normalized.empty()) {
    return false;
  }
  for (absl::string_view candidate : kDefaultTargetProgramNames) {
    if (normalized == candidate) {
      return true;
    }
  }
  return false;
}

bool ShouldShowPreeditWindow(absl::string_view program_name,
                             PreeditWindowMode mode,
                             const ProgramNameSet& additional_programs,
                             const ProgramNameSet& excluded_programs) {
  switch (mode) {
    case PreeditWindowMode::kOff:
      return false;
    case PreeditWindowMode::kAlways:
      return true;
    case PreeditWindowMode::kAuto:
      break;
  }
  const std::string normalized = NormalizeProgramName(program_name);
  if (normalized.empty()) {
    return false;
  }
  if (ContainsProgramName(excluded_programs, normalized)) {
    return false;
  }
  if (ContainsProgramName(additional_programs, normalized)) {
    return true;
  }
  return IsDefaultPreeditWindowTargetProgram(normalized);
}

bool ShouldShowPreeditWindow(absl::string_view program_name,
                             const PreeditWindowConfigData& config) {
  return ShouldShowPreeditWindow(program_name, config.mode,
                                 config.additional_programs,
                                 config.excluded_programs);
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
      std::string normalized = NormalizeProgramName(value);
      if (!normalized.empty()) {
        data.additional_programs.insert(std::move(normalized));
      }
    } else if (key == "excluded") {
      std::string normalized = NormalizeProgramName(value);
      if (!normalized.empty()) {
        data.excluded_programs.insert(std::move(normalized));
      }
    }
  }
  return data;
}

std::string SerializePreeditWindowConfig(
    const PreeditWindowConfigData& config) {
  std::string out;
  absl::StrAppend(&out, "mode=", PreeditWindowModeToString(config.mode), "\n");
  for (const std::string& program :
       NormalizeProgramNameSet(config.additional_programs)) {
    absl::StrAppend(&out, "additional=", program, "\n");
  }
  for (const std::string& program :
       NormalizeProgramNameSet(config.excluded_programs)) {
    absl::StrAppend(&out, "excluded=", program, "\n");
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
  if (absl::StartsWith(config_filename_, "system://") ||
      absl::StartsWith(config_filename_, "memory://")) {
    return "";
  }
  if (absl::StartsWith(config_filename_, "user://")) {
    return ConfigFileStream::GetFileName(config_filename_);
  }
  if (absl::StartsWith(config_filename_, "file://")) {
    return std::string(absl::StripPrefix(config_filename_, "file://"));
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
    std::error_code ec;
    std::filesystem::create_directories(std::filesystem::path(parent_dir), ec);
    if (ec || !FileUtil::DirectoryExists(parent_dir).ok()) {
      LOG(WARNING) << "Failed to create config directory " << parent_dir << ": "
                   << ec.message();
      return false;
    }
  }

  static std::atomic<uint64_t> tmp_counter{0};
  const uint64_t next_id = tmp_counter.fetch_add(1, std::memory_order_relaxed);
  const std::string tmp_path =
      absl::StrCat(path, ".", ::getpid(), ".", next_id, ".tmp");
  if (const absl::Status status = FileUtil::SetContents(tmp_path, content);
      !status.ok()) {
    LOG(WARNING) << "Failed to write temporary preedit config " << tmp_path
                 << ": " << status;
    FileUtil::UnlinkIfExists(tmp_path).IgnoreError();
    return false;
  }

  if (const absl::Status status = FileUtil::AtomicRename(tmp_path, path);
      !status.ok()) {
    LOG(WARNING) << "Failed to atomically replace preedit config " << path
                 << ": " << status;
    FileUtil::UnlinkIfExists(tmp_path).IgnoreError();
    return false;
  }

  return true;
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

ProgramNameSet PreeditWindowConfig::LoadAdditionalPrograms() const {
  return Load().additional_programs;
}

ProgramNameSet PreeditWindowConfig::LoadExcludedPrograms() const {
  return Load().excluded_programs;
}

bool PreeditWindowConfig::ShouldShowForProgram(
    absl::string_view program_name) const {
  return ShouldShowPreeditWindow(program_name, Load());
}

bool PreeditWindowConfig::IsProgramEnabledInAutoMode(
    absl::string_view program_name) const {
  const PreeditWindowConfigData data = Load();
  return ShouldShowPreeditWindow(program_name, PreeditWindowMode::kAuto,
                                 data.additional_programs,
                                 data.excluded_programs);
}

bool PreeditWindowConfig::ToggleProgramInAutoMode(
    absl::string_view program_name) {
  const std::string normalized = NormalizeProgramName(program_name);
  if (normalized.empty()) {
    return false;
  }

  PreeditWindowConfigData data = Load();
  const bool currently_enabled = ShouldShowPreeditWindow(
      normalized, PreeditWindowMode::kAuto, data.additional_programs,
      data.excluded_programs);

  if (currently_enabled) {
    data.additional_programs.erase(normalized);
    if (IsDefaultPreeditWindowTargetProgram(normalized)) {
      data.excluded_programs.insert(normalized);
    }
  } else {
    data.excluded_programs.erase(normalized);
    if (!IsDefaultPreeditWindowTargetProgram(normalized)) {
      data.additional_programs.insert(normalized);
    }
  }

  return Save(data);
}

}  // namespace mozc::unix_base
