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

#ifndef MOZC_WIN32_BASE_PREEDIT_WINDOW_CONFIG_H_
#define MOZC_WIN32_BASE_PREEDIT_WINDOW_CONFIG_H_

#include <functional>
#include <optional>
#include <set>
#include <string>
#include <string_view>

#include "absl/strings/string_view.h"

namespace mozc {
namespace win32 {

// Default config file path under the Mozc user profile directory:
//   %USERPROFILE%\AppData\LocalLow\Mozc\preedit_window_config.txt
inline constexpr absl::string_view kPreeditWindowConfigFileName =
    "user://preedit_window_config.txt";

enum class PreeditWindowMode {
  kAuto = 0,
  kAlways = 1,
  kOff = 2,
};

using ProcessNameSet = std::set<std::string, std::less<>>;

struct PreeditWindowConfigData {
  PreeditWindowMode mode = PreeditWindowMode::kAuto;
  ProcessNameSet additional_processes;
  ProcessNameSet excluded_processes;

  friend bool operator==(const PreeditWindowConfigData&,
                         const PreeditWindowConfigData&) = default;
};

// Converts between string representations ("auto", "always", "off") and enum.
// Parsing is ASCII case-insensitive and ignores leading/trailing ASCII
// whitespace; unknown values fall back to kAuto.
PreeditWindowMode ParsePreeditWindowMode(absl::string_view value);
absl::string_view PreeditWindowModeToString(PreeditWindowMode mode);

// Extracts the executable filename from |process_name| (if a path is given),
// trims leading/trailing ASCII whitespace, and converts ASCII characters to
// lowercase. Returns an empty string if no filename can be extracted.
std::string NormalizeProcessName(absl::string_view process_name);
std::string NormalizeProcessName(std::wstring_view process_name);

// Returns true if |process_name| is in the built-in default list of terminals
// and IDEs where floating preedit display is enabled in kAuto mode.
// Matching is case-insensitive on the executable filename.
bool IsDefaultPreeditWindowTargetProcess(absl::string_view process_name);

// Pure evaluation of whether the floating preedit window should be shown.
// Precedence:
//   - kOff: always false.
//   - kAlways: always true.
//   - kAuto: false if |process_name| is empty or in |excluded_processes|;
//     otherwise true if in |additional_processes| or built-in defaults.
bool ShouldShowPreeditWindow(absl::string_view process_name,
                             PreeditWindowMode mode,
                             const ProcessNameSet& additional_processes,
                             const ProcessNameSet& excluded_processes);
bool ShouldShowPreeditWindow(absl::string_view process_name,
                             const PreeditWindowConfigData& config);

// Parses and serializes the key-value text format stored on disk:
//   mode=auto|always|off
//   additional=<process_name>
//   excluded=<process_name>
// Blank lines and lines starting with '#' or ';' are ignored.
PreeditWindowConfigData ParsePreeditWindowConfig(absl::string_view content);
std::string SerializePreeditWindowConfig(const PreeditWindowConfigData& config);

// Storage interface for reading and persisting raw config text.
// Separated to enable deterministic in-memory unit tests and alternative write
// backends (such as broker-mediated writes from AppContainer processes).
class PreeditWindowConfigStorage {
 public:
  virtual ~PreeditWindowConfigStorage() = default;

  // Reads the raw config text, or returns std::nullopt if absent or unreadable.
  virtual std::optional<std::string> Read() const = 0;

  // Persists the raw config text atomically. Returns true on success.
  virtual bool Write(absl::string_view content) = 0;
};

// File-backed storage using the Mozc user profile directory.
//
// Windows Sandbox / AppContainer / Low-IL design:
//   - Read path: When configured with "user://..." (the default), the path is
//     resolved via SystemUtil::GetUserProfileDirectory(), which points to
//     %USERPROFILE%\AppData\LocalLow\Mozc even inside AppContainer processes
//     (such as Windows Terminal).
//   - Read permissions: On every successful write, Write() ensures the file has
//     an "ALL APPLICATION PACKAGES" read ACE via
//     WinSandbox::EnsureAllApplicationPackagesPermisssion(..., kConfigFile),
//     matching how Mozc exposes config1.db to AppContainer processes.
//   - Write constraints: Medium-IL and Low-IL processes can write directly to
//     LocalLow\Mozc. AppContainer processes are denied write access by the OS
//     sandbox and will receive false from Write(); UI surfaces hosted inside
//     AppContainer (Issue #7) must relay writes through a non-AppContainer
//     helper such as mozc_broker.
class FilePreeditWindowConfigStorage final : public PreeditWindowConfigStorage {
 public:
  explicit FilePreeditWindowConfigStorage(
      absl::string_view config_filename = kPreeditWindowConfigFileName);

  std::optional<std::string> Read() const override;
  bool Write(absl::string_view content) override;

  // Resolves the underlying filesystem path for this storage.
  std::string ResolvePath() const;

 private:
  std::string config_filename_;
};

// Storage wrapper that attempts writes via |primary_storage| first and falls
// back to |fallback_writer| if direct writing fails (e.g., when running inside
// an AppContainer sandbox such as Windows Terminal or UWP apps).
class FallbackPreeditWindowConfigStorage final
    : public PreeditWindowConfigStorage {
 public:
  using FallbackWriter = std::function<bool(absl::string_view)>;

  FallbackPreeditWindowConfigStorage(
      PreeditWindowConfigStorage* primary_storage,
      FallbackWriter fallback_writer);

  std::optional<std::string> Read() const override;
  bool Write(absl::string_view content) override;

 private:
  PreeditWindowConfigStorage* primary_storage_ = nullptr;
  FallbackWriter fallback_writer_;
};

// High-level configuration manager backed by PreeditWindowConfigStorage.
class PreeditWindowConfig {
 public:
  // If |storage| is nullptr, uses a default FilePreeditWindowConfigStorage
  // backed by kPreeditWindowConfigFileName. Otherwise |storage| must outlive
  // this PreeditWindowConfig instance.
  explicit PreeditWindowConfig(PreeditWindowConfigStorage* storage = nullptr);

  PreeditWindowConfigData Load() const;
  bool Save(const PreeditWindowConfigData& config);

  PreeditWindowMode LoadMode() const;
  bool SaveMode(PreeditWindowMode mode);

  ProcessNameSet LoadAdditionalProcesses() const;
  ProcessNameSet LoadExcludedProcesses() const;

  // Returns whether the floating preedit window should be shown for
  // |process_name| according to the persisted configuration.
  bool ShouldShowForProcess(absl::string_view process_name) const;
  bool ShouldShowForProcess(std::wstring_view process_name) const;

  // Returns whether |process_name| would show the floating preedit window
  // under kAuto mode (considering built-in defaults, additional, and excluded).
  bool IsProcessEnabledInAutoMode(absl::string_view process_name) const;
  bool IsProcessEnabledInAutoMode(std::wstring_view process_name) const;

  // Toggles whether |process_name| is enabled in kAuto mode and persists the
  // updated configuration. Returns false if |process_name| is empty or if
  // persistence fails.
  bool ToggleProcessInAutoMode(absl::string_view process_name);
  bool ToggleProcessInAutoMode(std::wstring_view process_name);

 private:
  PreeditWindowConfigStorage* storage() {
    return custom_storage_ != nullptr ? custom_storage_ : &default_storage_;
  }
  const PreeditWindowConfigStorage* storage() const {
    return custom_storage_ != nullptr ? custom_storage_ : &default_storage_;
  }

  FilePreeditWindowConfigStorage default_storage_;
  PreeditWindowConfigStorage* custom_storage_ = nullptr;
};

}  // namespace win32
}  // namespace mozc

#endif  // MOZC_WIN32_BASE_PREEDIT_WINDOW_CONFIG_H_
