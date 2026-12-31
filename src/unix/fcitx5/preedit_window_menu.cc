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

#include "unix/fcitx5/preedit_window_menu.h"

#include <cstdlib>
#include <string>

#include "absl/strings/ascii.h"
#include "absl/strings/match.h"
#include "absl/strings/str_cat.h"
#include "absl/strings/str_split.h"
#include "absl/strings/string_view.h"
#include "unix/base/preedit_window_config.h"
#include "unix/fcitx5/i18nwrapper.h"
#include "unix/fcitx5/preedit_window_util.h"

namespace fcitx {
namespace {

using mozc::unix_base::PreeditWindowConfig;
using mozc::unix_base::PreeditWindowConfigData;
using mozc::unix_base::PreeditWindowMode;

absl::string_view GetEnvOrEmpty(const char* name) {
  const char* value = std::getenv(name);
  return value != nullptr ? absl::string_view(value) : absl::string_view();
}

bool IsPosixOrCLocale(absl::string_view locale) {
  return locale == "C" || locale == "POSIX" || absl::StartsWith(locale, "C.") ||
         absl::StartsWith(locale, "POSIX.");
}

bool IsJapaneseLocaleTag(absl::string_view raw_tag) {
  const std::string tag =
      absl::AsciiStrToLower(absl::StripAsciiWhitespace(raw_tag));
  return tag == "ja" || absl::StartsWith(tag, "ja_") ||
         absl::StartsWith(tag, "ja-") || absl::StartsWith(tag, "ja.") ||
         absl::StartsWith(tag, "ja@");
}

std::string ResolveSingleLabel(const char* english, absl::string_view japanese,
                               bool is_japanese) {
  const char* translated = translateDomain(FCITX_GETTEXT_DOMAIN, english);
  if (translated != nullptr && translated[0] != '\0' &&
      absl::string_view(translated) != english) {
    return std::string(translated);
  }
  return is_japanese ? std::string(japanese) : std::string(english);
}

}  // namespace

bool IsJapaneseLocale(absl::string_view language_env,
                      absl::string_view lc_all_env,
                      absl::string_view lc_messages_env,
                      absl::string_view lang_env) {
  absl::string_view effective_locale = absl::StripAsciiWhitespace(lc_all_env);
  if (effective_locale.empty()) {
    effective_locale = absl::StripAsciiWhitespace(lc_messages_env);
  }
  if (effective_locale.empty()) {
    effective_locale = absl::StripAsciiWhitespace(lang_env);
  }

  // Per GNU gettext rules, C/POSIX locale ignores LANGUAGE.
  if (IsPosixOrCLocale(effective_locale)) {
    return false;
  }

  for (absl::string_view entry : absl::StrSplit(language_env, ':')) {
    const absl::string_view trimmed = absl::StripAsciiWhitespace(entry);
    if (!trimmed.empty()) {
      return IsJapaneseLocaleTag(trimmed);
    }
  }

  return IsJapaneseLocaleTag(effective_locale);
}

bool IsCurrentLocaleJapanese() {
  return IsJapaneseLocale(GetEnvOrEmpty("LANGUAGE"), GetEnvOrEmpty("LC_ALL"),
                          GetEnvOrEmpty("LC_MESSAGES"), GetEnvOrEmpty("LANG"));
}

PreeditWindowMenuLabels BuildPreeditWindowMenuLabels(bool is_japanese) {
  if (is_japanese) {
    return PreeditWindowMenuLabels{
        .header = "フローティング変換表示",
        .mode_auto = "自動（ターミナル・IDE）",
        .mode_always = "常に表示",
        .mode_off = "オフ",
        .target_prefix = "自動モードの対象: ",
        .target_auto_only_suffix = "（自動モード時のみ）",
        .target_unknown = "自動モードの対象（アプリ未検出）",
    };
  }
  return PreeditWindowMenuLabels{
      .header = "Floating Preedit Window",
      .mode_auto = "Auto (Terminals & IDEs)",
      .mode_always = "Always Show",
      .mode_off = "Off",
      .target_prefix = "Auto Mode Target: ",
      .target_auto_only_suffix = " (Auto Mode Only)",
      .target_unknown = "Auto Mode Target (Unknown)",
  };
}

PreeditWindowMenuLabels ResolvePreeditWindowMenuLabels() {
  const bool is_japanese = IsCurrentLocaleJapanese();
  const PreeditWindowMenuLabels en = BuildPreeditWindowMenuLabels(false);
  const PreeditWindowMenuLabels ja = BuildPreeditWindowMenuLabels(true);
  return PreeditWindowMenuLabels{
      .header = ResolveSingleLabel(en.header.c_str(), ja.header, is_japanese),
      .mode_auto =
          ResolveSingleLabel(en.mode_auto.c_str(), ja.mode_auto, is_japanese),
      .mode_always = ResolveSingleLabel(en.mode_always.c_str(), ja.mode_always,
                                        is_japanese),
      .mode_off =
          ResolveSingleLabel(en.mode_off.c_str(), ja.mode_off, is_japanese),
      .target_prefix = ResolveSingleLabel(en.target_prefix.c_str(),
                                          ja.target_prefix, is_japanese),
      .target_auto_only_suffix = ResolveSingleLabel(
          en.target_auto_only_suffix.c_str(), ja.target_auto_only_suffix,
          is_japanese),
      .target_unknown = ResolveSingleLabel(en.target_unknown.c_str(),
                                           ja.target_unknown, is_japanese),
  };
}

PreeditWindowMenuState BuildPreeditWindowMenuState(
    const PreeditWindowConfigData& config, absl::string_view raw_program,
    const PreeditWindowMenuLabels& labels) {
  PreeditWindowMenuState state;
  state.header_text = labels.header;
  state.auto_text = labels.mode_auto;
  state.always_text = labels.mode_always;
  state.off_text = labels.mode_off;

  state.auto_checked = (config.mode == PreeditWindowMode::kAuto);
  state.always_checked = (config.mode == PreeditWindowMode::kAlways);
  state.off_checked = (config.mode == PreeditWindowMode::kOff);

  state.normalized_program = ResolveTargetProgramName(raw_program);
  if (!state.normalized_program.empty()) {
    state.program_enabled_in_auto = mozc::unix_base::ShouldShowPreeditWindow(
        state.normalized_program, PreeditWindowMode::kAuto,
        config.additional_programs, config.excluded_programs);
  }

  state.toggle_enabled = (config.mode == PreeditWindowMode::kAuto) &&
                         !state.normalized_program.empty();
  state.toggle_checked = state.toggle_enabled && state.program_enabled_in_auto;

  if (state.normalized_program.empty()) {
    state.toggle_app_text = labels.target_unknown;
  } else if (config.mode == PreeditWindowMode::kAuto) {
    state.toggle_app_text =
        absl::StrCat(labels.target_prefix, state.normalized_program);
  } else {
    state.toggle_app_text =
        absl::StrCat(labels.target_prefix, state.normalized_program,
                     labels.target_auto_only_suffix);
  }

  return state;
}

std::string GetPreeditWindowMenuItemText(PreeditWindowMenuItem item,
                                         const PreeditWindowMenuState& state) {
  switch (item) {
    case PreeditWindowMenuItem::kHeader:
      return state.header_text;
    case PreeditWindowMenuItem::kModeAuto:
      return state.auto_text;
    case PreeditWindowMenuItem::kModeAlways:
      return state.always_text;
    case PreeditWindowMenuItem::kModeOff:
      return state.off_text;
    case PreeditWindowMenuItem::kToggleApp:
      return state.toggle_app_text;
  }
  return std::string();
}

bool IsPreeditWindowMenuItemChecked(PreeditWindowMenuItem item,
                                    const PreeditWindowMenuState& state) {
  switch (item) {
    case PreeditWindowMenuItem::kHeader:
      return false;
    case PreeditWindowMenuItem::kModeAuto:
      return state.auto_checked;
    case PreeditWindowMenuItem::kModeAlways:
      return state.always_checked;
    case PreeditWindowMenuItem::kModeOff:
      return state.off_checked;
    case PreeditWindowMenuItem::kToggleApp:
      return state.toggle_checked;
  }
  return false;
}

bool IsPreeditWindowMenuItemCheckable(PreeditWindowMenuItem item,
                                      const PreeditWindowMenuState& state) {
  switch (item) {
    case PreeditWindowMenuItem::kHeader:
      return false;
    case PreeditWindowMenuItem::kModeAuto:
    case PreeditWindowMenuItem::kModeAlways:
    case PreeditWindowMenuItem::kModeOff:
      return true;
    case PreeditWindowMenuItem::kToggleApp:
      return state.toggle_enabled;
  }
  return false;
}

bool HandlePreeditWindowMenuSelect(PreeditWindowMenuItem item,
                                   absl::string_view raw_program,
                                   PreeditWindowConfig* config,
                                   bool* config_updated) {
  if (config_updated != nullptr) {
    *config_updated = false;
  }

  switch (item) {
    case PreeditWindowMenuItem::kHeader:
      return true;
    case PreeditWindowMenuItem::kModeAuto:
      if (config != nullptr && config->SaveMode(PreeditWindowMode::kAuto)) {
        if (config_updated != nullptr) {
          *config_updated = true;
        }
      }
      return true;
    case PreeditWindowMenuItem::kModeAlways:
      if (config != nullptr && config->SaveMode(PreeditWindowMode::kAlways)) {
        if (config_updated != nullptr) {
          *config_updated = true;
        }
      }
      return true;
    case PreeditWindowMenuItem::kModeOff:
      if (config != nullptr && config->SaveMode(PreeditWindowMode::kOff)) {
        if (config_updated != nullptr) {
          *config_updated = true;
        }
      }
      return true;
    case PreeditWindowMenuItem::kToggleApp: {
      if (config != nullptr) {
        const std::string program = ResolveTargetProgramName(raw_program);
        if (!program.empty() && config->LoadMode() == PreeditWindowMode::kAuto &&
            config->ToggleProgramInAutoMode(program)) {
          if (config_updated != nullptr) {
            *config_updated = true;
          }
        }
      }
      return true;
    }
  }
  return false;
}

}  // namespace fcitx
