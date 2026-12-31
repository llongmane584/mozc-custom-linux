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

#include <optional>
#include <string>

#include "absl/strings/string_view.h"
#include "testing/gunit.h"
#include "unix/base/preedit_window_config.h"
#include "unix/fcitx5/preedit_window_util.h"

namespace fcitx {
namespace {

using mozc::unix_base::PreeditWindowConfig;
using mozc::unix_base::PreeditWindowConfigData;
using mozc::unix_base::PreeditWindowConfigStorage;
using mozc::unix_base::PreeditWindowMode;

class InMemoryPreeditWindowConfigStorage final
    : public PreeditWindowConfigStorage {
 public:
  std::optional<std::string> Read() const override { return content_; }

  bool Write(absl::string_view content) override {
    if (!allow_write_) {
      return false;
    }
    content_ = std::string(content);
    return true;
  }

  void set_allow_write(bool allow_write) { allow_write_ = allow_write; }

 private:
  std::optional<std::string> content_;
  bool allow_write_ = true;
};

TEST(PreeditWindowMenuTest, IsJapaneseLocalePrecedenceAndTags) {
  // Basic LANG tags.
  EXPECT_TRUE(IsJapaneseLocale("", "", "", "ja_JP.UTF-8"));
  EXPECT_TRUE(IsJapaneseLocale("", "", "", "ja"));
  EXPECT_TRUE(IsJapaneseLocale("", "", "", "ja-JP"));
  EXPECT_TRUE(IsJapaneseLocale("", "", "", "JA_JP.utf8"));
  EXPECT_TRUE(IsJapaneseLocale("", "", "", "ja@euro"));
  EXPECT_TRUE(IsJapaneseLocale("", "", "", "  ja.UTF-8  "));

  // Non-Japanese and prefix-collision tags.
  EXPECT_FALSE(IsJapaneseLocale("", "", "", "en_US.UTF-8"));
  EXPECT_FALSE(IsJapaneseLocale("", "", "", "jav_ID.UTF-8"));
  EXPECT_FALSE(IsJapaneseLocale("", "", "", ""));

  // LANGUAGE precedence when effective locale is neither C nor POSIX.
  EXPECT_TRUE(IsJapaneseLocale("ja:en", "", "", "en_US.UTF-8"));
  EXPECT_FALSE(IsJapaneseLocale("en:ja", "", "", "ja_JP.UTF-8"));
  EXPECT_TRUE(IsJapaneseLocale(":ja:en", "", "", "en_US.UTF-8"));
  EXPECT_TRUE(IsJapaneseLocale("  :  ja_JP : en", "", "", "en_US.UTF-8"));

  // LC_ALL / LC_MESSAGES precedence and C/POSIX override of LANGUAGE.
  EXPECT_FALSE(IsJapaneseLocale("ja:en", "C", "", "ja_JP.UTF-8"));
  EXPECT_FALSE(IsJapaneseLocale("ja:en", "POSIX", "", "ja_JP.UTF-8"));
  EXPECT_FALSE(IsJapaneseLocale("ja:en", "C.UTF-8", "", "ja_JP.UTF-8"));
  EXPECT_FALSE(IsJapaneseLocale("ja:en", "POSIX.UTF-8", "", "ja_JP.UTF-8"));
  EXPECT_FALSE(IsJapaneseLocale("ja:en", "", "C", "ja_JP.UTF-8"));
  EXPECT_FALSE(IsJapaneseLocale("ja:en", "", "", "C.UTF-8"));

  EXPECT_TRUE(IsJapaneseLocale("", "", "ja_JP.UTF-8", "en_US.UTF-8"));
  EXPECT_FALSE(IsJapaneseLocale("", "en_US.UTF-8", "ja_JP.UTF-8", "ja_JP.UTF-8"));
  EXPECT_TRUE(IsJapaneseLocale("", "ja_JP.UTF-8", "en_US.UTF-8", "en_US.UTF-8"));
}

TEST(PreeditWindowMenuTest, BuildPreeditWindowMenuLabelsJapaneseAndEnglish) {
  const PreeditWindowMenuLabels ja = BuildPreeditWindowMenuLabels(true);
  EXPECT_EQ(ja.header, "フローティング変換表示");
  EXPECT_EQ(ja.mode_auto, "自動（ターミナル・IDE）");
  EXPECT_EQ(ja.mode_always, "常に表示");
  EXPECT_EQ(ja.mode_off, "オフ");
  EXPECT_EQ(ja.target_prefix, "自動モードの対象: ");
  EXPECT_EQ(ja.target_auto_only_suffix, "（自動モード時のみ）");
  EXPECT_EQ(ja.target_unknown, "自動モードの対象（アプリ未検出）");

  const PreeditWindowMenuLabels en = BuildPreeditWindowMenuLabels(false);
  EXPECT_EQ(en.header, "Floating Preedit Window");
  EXPECT_EQ(en.mode_auto, "Auto (Terminals & IDEs)");
  EXPECT_EQ(en.mode_always, "Always Show");
  EXPECT_EQ(en.mode_off, "Off");
  EXPECT_EQ(en.target_prefix, "Auto Mode Target: ");
  EXPECT_EQ(en.target_auto_only_suffix, " (Auto Mode Only)");
  EXPECT_EQ(en.target_unknown, "Auto Mode Target (Unknown)");
}

TEST(PreeditWindowMenuTest, MenuStateInAutoModeForDefaultAndCustomApps) {
  const PreeditWindowMenuLabels ja = BuildPreeditWindowMenuLabels(true);
  const PreeditWindowMenuLabels en = BuildPreeditWindowMenuLabels(false);

  PreeditWindowConfigData config;
  config.mode = PreeditWindowMode::kAuto;

  // Built-in default target with full path and mixed case.
  {
    const PreeditWindowMenuState state_ja =
        BuildPreeditWindowMenuState(config, "/usr/bin/Alacritty", ja);
    EXPECT_TRUE(state_ja.auto_checked);
    EXPECT_FALSE(state_ja.always_checked);
    EXPECT_FALSE(state_ja.off_checked);
    EXPECT_EQ(state_ja.normalized_program, "alacritty");
    EXPECT_TRUE(state_ja.program_enabled_in_auto);
    EXPECT_TRUE(state_ja.toggle_enabled);
    EXPECT_TRUE(state_ja.toggle_checked);
    EXPECT_EQ(state_ja.toggle_app_text, "自動モードの対象: alacritty");

    EXPECT_EQ(
        GetPreeditWindowMenuItemText(PreeditWindowMenuItem::kHeader, state_ja),
        "フローティング変換表示");
    EXPECT_EQ(GetPreeditWindowMenuItemText(PreeditWindowMenuItem::kModeAuto,
                                           state_ja),
              "自動（ターミナル・IDE）");
    EXPECT_EQ(GetPreeditWindowMenuItemText(PreeditWindowMenuItem::kModeAlways,
                                           state_ja),
              "常に表示");
    EXPECT_EQ(
        GetPreeditWindowMenuItemText(PreeditWindowMenuItem::kModeOff, state_ja),
        "オフ");
    EXPECT_EQ(GetPreeditWindowMenuItemText(PreeditWindowMenuItem::kToggleApp,
                                           state_ja),
              "自動モードの対象: alacritty");

    EXPECT_FALSE(IsPreeditWindowMenuItemCheckable(
        PreeditWindowMenuItem::kHeader, state_ja));
    EXPECT_TRUE(IsPreeditWindowMenuItemCheckable(
        PreeditWindowMenuItem::kModeAuto, state_ja));
    EXPECT_TRUE(IsPreeditWindowMenuItemCheckable(
        PreeditWindowMenuItem::kModeAlways, state_ja));
    EXPECT_TRUE(IsPreeditWindowMenuItemCheckable(
        PreeditWindowMenuItem::kModeOff, state_ja));
    EXPECT_TRUE(IsPreeditWindowMenuItemCheckable(
        PreeditWindowMenuItem::kToggleApp, state_ja));

    EXPECT_FALSE(IsPreeditWindowMenuItemChecked(PreeditWindowMenuItem::kHeader,
                                                state_ja));
    EXPECT_TRUE(IsPreeditWindowMenuItemChecked(PreeditWindowMenuItem::kModeAuto,
                                               state_ja));
    EXPECT_FALSE(IsPreeditWindowMenuItemChecked(
        PreeditWindowMenuItem::kModeAlways, state_ja));
    EXPECT_FALSE(IsPreeditWindowMenuItemChecked(PreeditWindowMenuItem::kModeOff,
                                                state_ja));
    EXPECT_TRUE(IsPreeditWindowMenuItemChecked(
        PreeditWindowMenuItem::kToggleApp, state_ja));

    const PreeditWindowMenuState state_en =
        BuildPreeditWindowMenuState(config, "/usr/bin/Alacritty", en);
    EXPECT_EQ(state_en.toggle_app_text, "Auto Mode Target: alacritty");
  }

  // Non-target application.
  {
    const PreeditWindowMenuState state =
        BuildPreeditWindowMenuState(config, "firefox", ja);
    EXPECT_EQ(state.normalized_program, "firefox");
    EXPECT_FALSE(state.program_enabled_in_auto);
    EXPECT_TRUE(state.toggle_enabled);
    EXPECT_FALSE(state.toggle_checked);
    EXPECT_EQ(state.toggle_app_text, "自動モードの対象: firefox");
  }

  // Built-in default excluded via excluded_programs.
  {
    PreeditWindowConfigData custom = config;
    custom.excluded_programs.insert("alacritty");
    const PreeditWindowMenuState state =
        BuildPreeditWindowMenuState(custom, "alacritty", ja);
    EXPECT_FALSE(state.program_enabled_in_auto);
    EXPECT_TRUE(state.toggle_enabled);
    EXPECT_FALSE(state.toggle_checked);
    EXPECT_EQ(state.toggle_app_text, "自動モードの対象: alacritty");
  }

  // Non-target enabled via additional_programs.
  {
    PreeditWindowConfigData custom = config;
    custom.additional_programs.insert("firefox");
    const PreeditWindowMenuState state =
        BuildPreeditWindowMenuState(custom, "firefox", ja);
    EXPECT_TRUE(state.program_enabled_in_auto);
    EXPECT_TRUE(state.toggle_enabled);
    EXPECT_TRUE(state.toggle_checked);
    EXPECT_EQ(state.toggle_app_text, "自動モードの対象: firefox");
  }
}

TEST(PreeditWindowMenuTest, MenuStateInAlwaysAndOffModesDisablesToggle) {
  const PreeditWindowMenuLabels ja = BuildPreeditWindowMenuLabels(true);
  const PreeditWindowMenuLabels en = BuildPreeditWindowMenuLabels(false);

  // kAlways mode.
  {
    PreeditWindowConfigData config;
    config.mode = PreeditWindowMode::kAlways;

    const PreeditWindowMenuState state_ja =
        BuildPreeditWindowMenuState(config, "alacritty", ja);
    EXPECT_FALSE(state_ja.auto_checked);
    EXPECT_TRUE(state_ja.always_checked);
    EXPECT_FALSE(state_ja.off_checked);
    EXPECT_TRUE(state_ja.program_enabled_in_auto);
    EXPECT_FALSE(state_ja.toggle_enabled);
    EXPECT_FALSE(state_ja.toggle_checked);
    EXPECT_EQ(state_ja.toggle_app_text,
              "自動モードの対象: alacritty（自動モード時のみ）");
    EXPECT_FALSE(IsPreeditWindowMenuItemCheckable(
        PreeditWindowMenuItem::kToggleApp, state_ja));
    EXPECT_FALSE(IsPreeditWindowMenuItemChecked(
        PreeditWindowMenuItem::kToggleApp, state_ja));

    const PreeditWindowMenuState state_en =
        BuildPreeditWindowMenuState(config, "alacritty", en);
    EXPECT_EQ(state_en.toggle_app_text,
              "Auto Mode Target: alacritty (Auto Mode Only)");
  }

  // kOff mode.
  {
    PreeditWindowConfigData config;
    config.mode = PreeditWindowMode::kOff;

    const PreeditWindowMenuState state =
        BuildPreeditWindowMenuState(config, "alacritty", ja);
    EXPECT_FALSE(state.auto_checked);
    EXPECT_FALSE(state.always_checked);
    EXPECT_TRUE(state.off_checked);
    EXPECT_TRUE(state.program_enabled_in_auto);
    EXPECT_FALSE(state.toggle_enabled);
    EXPECT_FALSE(state.toggle_checked);
    EXPECT_EQ(state.toggle_app_text,
              "自動モードの対象: alacritty（自動モード時のみ）");
    EXPECT_FALSE(IsPreeditWindowMenuItemCheckable(
        PreeditWindowMenuItem::kToggleApp, state));
    EXPECT_FALSE(IsPreeditWindowMenuItemChecked(
        PreeditWindowMenuItem::kToggleApp, state));
  }
}

TEST(PreeditWindowMenuTest, MenuStateWithUnknownOrInvalidProgram) {
  const PreeditWindowMenuLabels ja = BuildPreeditWindowMenuLabels(true);
  const PreeditWindowMenuLabels en = BuildPreeditWindowMenuLabels(false);

  const absl::string_view kInvalidPrograms[] = {
      "",
      "   ",
      "/usr/bin/",
      "alacritty\nfoo",
  };
  const PreeditWindowMode kModes[] = {
      PreeditWindowMode::kAuto,
      PreeditWindowMode::kAlways,
      PreeditWindowMode::kOff,
  };

  for (PreeditWindowMode mode : kModes) {
    PreeditWindowConfigData config;
    config.mode = mode;
    for (absl::string_view raw_program : kInvalidPrograms) {
      const PreeditWindowMenuState state_ja =
          BuildPreeditWindowMenuState(config, raw_program, ja);
      EXPECT_TRUE(state_ja.normalized_program.empty());
      EXPECT_FALSE(state_ja.program_enabled_in_auto);
      EXPECT_FALSE(state_ja.toggle_enabled);
      EXPECT_FALSE(state_ja.toggle_checked);
      EXPECT_EQ(state_ja.toggle_app_text, "自動モードの対象（アプリ未検出）");
      EXPECT_FALSE(IsPreeditWindowMenuItemCheckable(
          PreeditWindowMenuItem::kToggleApp, state_ja));
      EXPECT_FALSE(IsPreeditWindowMenuItemChecked(
          PreeditWindowMenuItem::kToggleApp, state_ja));

      const PreeditWindowMenuState state_en =
          BuildPreeditWindowMenuState(config, raw_program, en);
      EXPECT_EQ(state_en.toggle_app_text, "Auto Mode Target (Unknown)");
    }
  }
}

TEST(PreeditWindowMenuTest, HandleMenuSelectModeAndTogglePersistence) {
  InMemoryPreeditWindowConfigStorage storage;
  PreeditWindowConfig config(&storage);
  bool updated = false;

  // Switch to kAlways.
  EXPECT_TRUE(HandlePreeditWindowMenuSelect(PreeditWindowMenuItem::kModeAlways,
                                            "firefox", &config, &updated));
  EXPECT_TRUE(updated);
  EXPECT_EQ(config.LoadMode(), PreeditWindowMode::kAlways);

  // Toggle while in kAlways is a safe no-op.
  EXPECT_TRUE(HandlePreeditWindowMenuSelect(PreeditWindowMenuItem::kToggleApp,
                                            "firefox", &config, &updated));
  EXPECT_FALSE(updated);
  EXPECT_FALSE(config.IsProgramEnabledInAutoMode("firefox"));

  // Switch to kOff.
  EXPECT_TRUE(HandlePreeditWindowMenuSelect(PreeditWindowMenuItem::kModeOff,
                                            "alacritty", &config, &updated));
  EXPECT_TRUE(updated);
  EXPECT_EQ(config.LoadMode(), PreeditWindowMode::kOff);

  // Toggle while in kOff is a safe no-op.
  EXPECT_TRUE(HandlePreeditWindowMenuSelect(PreeditWindowMenuItem::kToggleApp,
                                            "alacritty", &config, &updated));
  EXPECT_FALSE(updated);
  EXPECT_TRUE(config.IsProgramEnabledInAutoMode("alacritty"));

  // Switch back to kAuto.
  EXPECT_TRUE(HandlePreeditWindowMenuSelect(PreeditWindowMenuItem::kModeAuto,
                                            "ptyxis", &config, &updated));
  EXPECT_TRUE(updated);
  EXPECT_EQ(config.LoadMode(), PreeditWindowMode::kAuto);

  // Toggle built-in default program twice (/usr/bin/Ptyxis -> excluded ->
  // restored).
  EXPECT_TRUE(ShouldUseFloatingPreedit("ptyxis", config));
  EXPECT_TRUE(HandlePreeditWindowMenuSelect(PreeditWindowMenuItem::kToggleApp,
                                            "/usr/bin/Ptyxis", &config,
                                            &updated));
  EXPECT_TRUE(updated);
  EXPECT_FALSE(ShouldUseFloatingPreedit("ptyxis", config));

  EXPECT_TRUE(HandlePreeditWindowMenuSelect(PreeditWindowMenuItem::kToggleApp,
                                            "/usr/bin/Ptyxis", &config,
                                            &updated));
  EXPECT_TRUE(updated);
  EXPECT_TRUE(ShouldUseFloatingPreedit("ptyxis", config));

  // Toggle non-target program twice (firefox -> additional -> removed).
  EXPECT_FALSE(ShouldUseFloatingPreedit("firefox", config));
  EXPECT_TRUE(HandlePreeditWindowMenuSelect(PreeditWindowMenuItem::kToggleApp,
                                            "firefox", &config, &updated));
  EXPECT_TRUE(updated);
  EXPECT_TRUE(ShouldUseFloatingPreedit("firefox", config));

  EXPECT_TRUE(HandlePreeditWindowMenuSelect(PreeditWindowMenuItem::kToggleApp,
                                            "firefox", &config, &updated));
  EXPECT_TRUE(updated);
  EXPECT_FALSE(ShouldUseFloatingPreedit("firefox", config));

  // Toggle with unknown/invalid program in kAuto is a safe no-op.
  EXPECT_TRUE(HandlePreeditWindowMenuSelect(PreeditWindowMenuItem::kToggleApp,
                                            "", &config, &updated));
  EXPECT_FALSE(updated);
  EXPECT_TRUE(HandlePreeditWindowMenuSelect(PreeditWindowMenuItem::kToggleApp,
                                            "/usr/bin/", &config, &updated));
  EXPECT_FALSE(updated);

  // Header click is a safe no-op.
  EXPECT_TRUE(HandlePreeditWindowMenuSelect(PreeditWindowMenuItem::kHeader,
                                            "alacritty", &config, &updated));
  EXPECT_FALSE(updated);

  // Null config pointer does not crash and reports config_updated == false.
  updated = true;
  EXPECT_TRUE(HandlePreeditWindowMenuSelect(PreeditWindowMenuItem::kModeAlways,
                                            "alacritty", nullptr, &updated));
  EXPECT_FALSE(updated);

  // Write failure reports config_updated == false.
  storage.set_allow_write(false);
  updated = true;
  EXPECT_TRUE(HandlePreeditWindowMenuSelect(PreeditWindowMenuItem::kModeAlways,
                                            "alacritty", &config, &updated));
  EXPECT_FALSE(updated);
  EXPECT_EQ(config.LoadMode(), PreeditWindowMode::kAuto);
  storage.set_allow_write(true);

  // Persistence verification via a fresh PreeditWindowConfig instance backed
  // by the same storage.
  EXPECT_TRUE(HandlePreeditWindowMenuSelect(PreeditWindowMenuItem::kToggleApp,
                                            "firefox", &config, &updated));
  EXPECT_TRUE(updated);

  PreeditWindowConfig reloaded_config(&storage);
  const PreeditWindowMenuLabels ja = BuildPreeditWindowMenuLabels(true);
  const PreeditWindowMenuState state =
      BuildPreeditWindowMenuState(reloaded_config.Load(), "firefox", ja);
  EXPECT_TRUE(state.auto_checked);
  EXPECT_TRUE(state.toggle_enabled);
  EXPECT_TRUE(state.toggle_checked);
  EXPECT_EQ(state.toggle_app_text, "自動モードの対象: firefox");
}

}  // namespace
}  // namespace fcitx
