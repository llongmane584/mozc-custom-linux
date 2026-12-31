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

#ifndef MOZC_UNIX_BASE_PREEDIT_WINDOW_CONFIG_H_
#define MOZC_UNIX_BASE_PREEDIT_WINDOW_CONFIG_H_

#include <functional>
#include <optional>
#include <set>
#include <string>

#include "absl/strings/string_view.h"

namespace mozc::unix_base {

// Default config file path under the Mozc user profile directory
// (typically ~/.config/mozc/preedit_window_config.txt).
inline constexpr absl::string_view kPreeditWindowConfigFileName =
    "user://preedit_window_config.txt";

enum class PreeditWindowMode {
  kAuto = 0,
  kAlways = 1,
  kOff = 2,
};

using ProgramNameSet = std::set<std::string, std::less<>>;

struct PreeditWindowConfigData {
  PreeditWindowMode mode = PreeditWindowMode::kAuto;
  ProgramNameSet additional_programs;
  ProgramNameSet excluded_programs;

  friend bool operator==(const PreeditWindowConfigData&,
                         const PreeditWindowConfigData&) = default;
};

// Converts between string representations ("auto", "always", "off") and enum.
// Parsing is ASCII case-insensitive and ignores leading/trailing ASCII
// whitespace; unknown or empty values fall back to kAuto.
PreeditWindowMode ParsePreeditWindowMode(absl::string_view value);
absl::string_view PreeditWindowModeToString(PreeditWindowMode mode);

// Normalizes a program name (e.g., from Fcitx5 InputContext::program()):
//   1. Rejects inputs containing CR/LF ('\r' or '\n').
//   2. Trims leading/trailing ASCII whitespace.
//   3. If '/' is present, extracts the basename after the last '/' and trims
//      leading/trailing ASCII whitespace again.
//   4. Converts ASCII characters to lowercase.
// Returns an empty string if the input is empty or invalid.
std::string NormalizeProgramName(absl::string_view program_name);

// Returns true if |program_name| is in the built-in default list of Linux
// terminals and IDEs where floating preedit display is enabled in kAuto mode.
bool IsDefaultPreeditWindowTargetProgram(absl::string_view program_name);

// Pure evaluation of whether the floating preedit window should be shown.
// Precedence:
//   - kOff: always false.
//   - kAlways: always true (even for empty or excluded program names).
//   - kAuto: false if |program_name| normalizes to empty or is in
//     |excluded_programs|; otherwise true if in |additional_programs| or
//     built-in defaults.
bool ShouldShowPreeditWindow(absl::string_view program_name,
                             PreeditWindowMode mode,
                             const ProgramNameSet& additional_programs,
                             const ProgramNameSet& excluded_programs);
bool ShouldShowPreeditWindow(absl::string_view program_name,
                             const PreeditWindowConfigData& config);

// Parses and serializes the key-value text format stored on disk:
//   mode=auto|always|off
//   additional=<program_name>
//   excluded=<program_name>
// Supports optional leading UTF-8 BOM and CRLF/LF line endings.
// Blank lines, lines starting with '#' or ';', malformed lines without '=',
// and unknown keys are ignored.
PreeditWindowConfigData ParsePreeditWindowConfig(absl::string_view content);
std::string SerializePreeditWindowConfig(const PreeditWindowConfigData& config);

// Storage interface for reading and persisting raw config text.
// Separated to enable deterministic in-memory unit tests.
class PreeditWindowConfigStorage {
 public:
  virtual ~PreeditWindowConfigStorage() = default;

  // Reads the raw config text, or returns std::nullopt if absent or unreadable.
  virtual std::optional<std::string> Read() const = 0;

  // Persists the raw config text atomically. Returns true on success.
  virtual bool Write(absl::string_view content) = 0;
};

// File-backed storage using the Mozc user profile directory or a custom path.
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

  ProgramNameSet LoadAdditionalPrograms() const;
  ProgramNameSet LoadExcludedPrograms() const;

  // Returns whether the floating preedit window should be shown for
  // |program_name| according to the persisted configuration.
  bool ShouldShowForProgram(absl::string_view program_name) const;

  // Returns whether |program_name| would show the floating preedit window
  // under kAuto mode (considering built-in defaults, additional, and excluded).
  bool IsProgramEnabledInAutoMode(absl::string_view program_name) const;

  // Toggles whether |program_name| is enabled in kAuto mode and persists the
  // updated configuration. Returns false if |program_name| normalizes to empty
  // or if persistence fails.
  bool ToggleProgramInAutoMode(absl::string_view program_name);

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

}  // namespace mozc::unix_base

#endif  // MOZC_UNIX_BASE_PREEDIT_WINDOW_CONFIG_H_
