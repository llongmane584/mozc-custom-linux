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

#ifndef MOZC_UNIX_FCITX5_PREEDIT_WINDOW_MENU_H_
#define MOZC_UNIX_FCITX5_PREEDIT_WINDOW_MENU_H_

#include <string>

#include "absl/strings/string_view.h"
#include "unix/base/preedit_window_config.h"

namespace fcitx {

enum class PreeditWindowMenuItem {
  kHeader = 0,
  kModeAuto = 1,
  kModeAlways = 2,
  kModeOff = 3,
  kToggleApp = 4,
};

struct PreeditWindowMenuLabels {
  std::string header;
  std::string mode_auto;
  std::string mode_always;
  std::string mode_off;
  std::string target_prefix;
  std::string target_auto_only_suffix;
  std::string target_unknown;

  friend bool operator==(const PreeditWindowMenuLabels&,
                         const PreeditWindowMenuLabels&) = default;
};

struct PreeditWindowMenuState {
  std::string header_text;
  std::string auto_text;
  std::string always_text;
  std::string off_text;
  std::string toggle_app_text;

  bool auto_checked = false;
  bool always_checked = false;
  bool off_checked = false;

  // Normalized program name (empty if unavailable or invalid).
  std::string normalized_program;
  // Whether the program is enabled in kAuto mode (retained for reference even
  // when current mode is kAlways or kOff).
  bool program_enabled_in_auto = false;
  // Whether the toggle item is actionable (mode == kAuto &&
  // !normalized_program.empty()).
  bool toggle_enabled = false;
  // Whether the toggle item should be displayed as checked
  // (toggle_enabled && program_enabled_in_auto).
  bool toggle_checked = false;

  friend bool operator==(const PreeditWindowMenuState&,
                         const PreeditWindowMenuState&) = default;
};

// Pure helper that determines whether the locale is Japanese following
// POSIX / GNU gettext precedence (LC_ALL -> LC_MESSAGES -> LANG, and LANGUAGE
// when the effective locale is neither C nor POSIX).
bool IsJapaneseLocale(absl::string_view language_env,
                      absl::string_view lc_all_env,
                      absl::string_view lc_messages_env,
                      absl::string_view lang_env);

// Determines whether the current process environment uses a Japanese locale.
bool IsCurrentLocaleJapanese();

// Builds built-in Japanese or English menu labels (pure function).
PreeditWindowMenuLabels BuildPreeditWindowMenuLabels(bool is_japanese);

// Resolves menu labels by preferring fcitx5-mozc gettext translations and
// falling back to built-in Japanese/English labels based on current locale.
PreeditWindowMenuLabels ResolvePreeditWindowMenuLabels();

// Computes display text, check states, and actionability for all menu items.
PreeditWindowMenuState BuildPreeditWindowMenuState(
    const mozc::unix_base::PreeditWindowConfigData& config,
    absl::string_view raw_program,
    const PreeditWindowMenuLabels& labels);

// Accessors for individual menu item properties derived from |state|.
std::string GetPreeditWindowMenuItemText(PreeditWindowMenuItem item,
                                         const PreeditWindowMenuState& state);
bool IsPreeditWindowMenuItemChecked(PreeditWindowMenuItem item,
                                    const PreeditWindowMenuState& state);
bool IsPreeditWindowMenuItemCheckable(PreeditWindowMenuItem item,
                                      const PreeditWindowMenuState& state);

// Handles a menu item activation and persists configuration changes.
// Returns true if |item| is a recognized menu item.
// Sets |*config_updated| (if non-null) to true only when configuration was
// modified and saved successfully; otherwise false (no-op or write failure).
bool HandlePreeditWindowMenuSelect(
    PreeditWindowMenuItem item,
    absl::string_view raw_program,
    mozc::unix_base::PreeditWindowConfig* config,
    bool* config_updated = nullptr);

}  // namespace fcitx

#endif  // MOZC_UNIX_FCITX5_PREEDIT_WINDOW_MENU_H_
