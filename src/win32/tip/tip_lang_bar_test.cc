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

#include "win32/tip/tip_lang_bar.h"

#include <ctfutb.h>
#include <wil/com.h>
#include <windows.h>

#include <iterator>
#include <optional>
#include <string>

#include "absl/strings/string_view.h"
#include "base/win32/com.h"
#include "testing/gunit.h"
#include "win32/base/preedit_window_config.h"
#include "win32/tip/tip_dll_module.h"
#include "win32/tip/tip_lang_bar_callback.h"
#include "win32/tip/tip_lang_bar_menu.h"

namespace mozc {
namespace win32 {

template <>
bool IsIIDOf<tsf::TipLangBarCallback>(REFIID riid) {
  return false;
}

namespace tsf {
namespace {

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

  void set_allow_write(bool allow) { allow_write_ = allow; }
  void set_content(std::string content) { content_ = std::move(content); }

 private:
  std::optional<std::string> content_;
  bool allow_write_ = true;
};

class DummyLangBarCallback final
    : public TipComImplements<TipLangBarCallback> {
 public:
  STDMETHODIMP OnMenuSelect(ItemId menu_id) override { return S_OK; }
  STDMETHODIMP OnItemClick(const wchar_t* description) override { return S_OK; }
  void OnMenuOpen() override { ++open_count_; }

  int open_count() const { return open_count_; }

 private:
  int open_count_ = 0;
};

PreeditWindowMenuLabels EnglishLabels() {
  return {L"Auto Mode Target: ", L"Auto Mode Target (Unknown)"};
}

PreeditWindowMenuLabels JapaneseLabels() {
  return {L"自動モードの対象: ", L"自動モードの対象（アプリ未検出）"};
}

TEST(TipLangBarPreeditMenuTest, MenuStateInAutoModeForDefaultAndCustomApps) {
  PreeditWindowConfigData config;
  config.mode = PreeditWindowMode::kAuto;

  // Built-in default target (case-insensitive full path).
  const PreeditWindowMenuState wt_state = BuildPreeditWindowMenuState(
      config, "C:\\Apps\\WindowsTerminal.EXE", JapaneseLabels());
  EXPECT_EQ(wt_state.header_flags, kTipLangBarItemTypeGrayed);
  EXPECT_EQ(wt_state.auto_flags, kTipLangBarItemTypeRadioChecked);
  EXPECT_EQ(wt_state.always_flags, kTipLangBarItemTypeDefault);
  EXPECT_EQ(wt_state.off_flags, kTipLangBarItemTypeDefault);
  EXPECT_EQ(wt_state.toggle_app_flags, kTipLangBarItemTypeChecked);
  EXPECT_EQ(wt_state.toggle_app_text,
            L"自動モードの対象: windowsterminal.exe");

  // Non-target app is enabled for toggling in auto mode and unchecked.
  const PreeditWindowMenuState notepad_state = BuildPreeditWindowMenuState(
      config, "Notepad.exe", EnglishLabels());
  EXPECT_EQ(notepad_state.toggle_app_flags, kTipLangBarItemTypeDefault);
  EXPECT_EQ(notepad_state.toggle_app_text, L"Auto Mode Target: notepad.exe");

  // Excluded default app shows unchecked, still enabled in auto mode.
  config.excluded_processes.insert("windowsterminal.exe");
  const PreeditWindowMenuState excluded_state = BuildPreeditWindowMenuState(
      config, "windowsterminal.exe", EnglishLabels());
  EXPECT_EQ(excluded_state.toggle_app_flags, kTipLangBarItemTypeDefault);
  EXPECT_EQ(excluded_state.toggle_app_text,
            L"Auto Mode Target: windowsterminal.exe");

  // Added custom app shows checked and enabled in auto mode.
  config.additional_processes.insert("notepad.exe");
  const PreeditWindowMenuState added_state = BuildPreeditWindowMenuState(
      config, "notepad.exe", EnglishLabels());
  EXPECT_EQ(added_state.toggle_app_flags, kTipLangBarItemTypeChecked);
}

TEST(TipLangBarPreeditMenuTest, MenuStateInAlwaysAndOffModesDisablesToggle) {
  PreeditWindowConfigData config;
  config.mode = PreeditWindowMode::kAlways;

  const PreeditWindowMenuState always_wt = BuildPreeditWindowMenuState(
      config, "windowsterminal.exe", EnglishLabels());
  EXPECT_EQ(always_wt.auto_flags, kTipLangBarItemTypeDefault);
  EXPECT_EQ(always_wt.always_flags, kTipLangBarItemTypeRadioChecked);
  EXPECT_EQ(always_wt.off_flags, kTipLangBarItemTypeDefault);
  EXPECT_EQ(always_wt.toggle_app_flags,
            kTipLangBarItemTypeChecked | kTipLangBarItemTypeGrayed);
  EXPECT_EQ(always_wt.toggle_app_text,
            L"Auto Mode Target: windowsterminal.exe");

  const PreeditWindowMenuState always_notepad = BuildPreeditWindowMenuState(
      config, "notepad.exe", EnglishLabels());
  EXPECT_EQ(always_notepad.toggle_app_flags, kTipLangBarItemTypeGrayed);

  config.mode = PreeditWindowMode::kOff;
  const PreeditWindowMenuState off_wt = BuildPreeditWindowMenuState(
      config, "windowsterminal.exe", EnglishLabels());
  EXPECT_EQ(off_wt.auto_flags, kTipLangBarItemTypeDefault);
  EXPECT_EQ(off_wt.always_flags, kTipLangBarItemTypeDefault);
  EXPECT_EQ(off_wt.off_flags, kTipLangBarItemTypeRadioChecked);
  EXPECT_EQ(off_wt.toggle_app_flags,
            kTipLangBarItemTypeChecked | kTipLangBarItemTypeGrayed);
}

TEST(TipLangBarPreeditMenuTest, MenuStateWithUnknownProcessIsGrayed) {
  PreeditWindowConfigData config;
  config.mode = PreeditWindowMode::kAuto;

  const PreeditWindowMenuState empty_state =
      BuildPreeditWindowMenuState(config, "", JapaneseLabels());
  EXPECT_EQ(empty_state.toggle_app_flags, kTipLangBarItemTypeGrayed);
  EXPECT_EQ(empty_state.toggle_app_text,
            L"自動モードの対象（アプリ未検出）");

  const PreeditWindowMenuState ws_state =
      BuildPreeditWindowMenuState(config, "   ", EnglishLabels());
  EXPECT_EQ(ws_state.toggle_app_flags, kTipLangBarItemTypeGrayed);
  EXPECT_EQ(ws_state.toggle_app_text, L"Auto Mode Target (Unknown)");
}

TEST(TipLangBarPreeditMenuTest, HandleMenuSelectModeAndToggle) {
  InMemoryPreeditWindowConfigStorage storage;
  PreeditWindowConfig config(&storage);

  bool updated = false;
  // Switch modes.
  EXPECT_TRUE(HandlePreeditWindowMenuSelect(
      TipLangBarCallback::kPreeditWindowAlways, "notepad.exe", &config,
      &updated));
  EXPECT_TRUE(updated);
  EXPECT_EQ(config.LoadMode(), PreeditWindowMode::kAlways);

  // Toggle is ignored when not in kAuto mode.
  EXPECT_TRUE(HandlePreeditWindowMenuSelect(
      TipLangBarCallback::kPreeditWindowToggleApp, "notepad.exe", &config,
      &updated));
  EXPECT_FALSE(updated);
  EXPECT_FALSE(config.IsProcessEnabledInAutoMode("notepad.exe"));

  EXPECT_TRUE(HandlePreeditWindowMenuSelect(
      TipLangBarCallback::kPreeditWindowOff, "notepad.exe", &config, &updated));
  EXPECT_TRUE(updated);
  EXPECT_EQ(config.LoadMode(), PreeditWindowMode::kOff);

  EXPECT_TRUE(HandlePreeditWindowMenuSelect(
      TipLangBarCallback::kPreeditWindowToggleApp, "windowsterminal.exe",
      &config, &updated));
  EXPECT_FALSE(updated);
  EXPECT_TRUE(config.IsProcessEnabledInAutoMode("windowsterminal.exe"));

  // Switch back to kAuto and toggle both default and non-default apps.
  EXPECT_TRUE(HandlePreeditWindowMenuSelect(
      TipLangBarCallback::kPreeditWindowAuto, "notepad.exe", &config,
      &updated));
  EXPECT_TRUE(updated);
  EXPECT_EQ(config.LoadMode(), PreeditWindowMode::kAuto);

  EXPECT_TRUE(HandlePreeditWindowMenuSelect(
      TipLangBarCallback::kPreeditWindowToggleApp, "WindowsTerminal.exe",
      &config, &updated));
  EXPECT_TRUE(updated);
  EXPECT_FALSE(config.ShouldShowForProcess("windowsterminal.exe"));

  EXPECT_TRUE(HandlePreeditWindowMenuSelect(
      TipLangBarCallback::kPreeditWindowToggleApp, "windowsterminal.exe",
      &config, &updated));
  EXPECT_TRUE(updated);
  EXPECT_TRUE(config.ShouldShowForProcess("windowsterminal.exe"));

  EXPECT_TRUE(HandlePreeditWindowMenuSelect(
      TipLangBarCallback::kPreeditWindowToggleApp, "notepad.exe", &config,
      &updated));
  EXPECT_TRUE(updated);
  EXPECT_TRUE(config.ShouldShowForProcess("notepad.exe"));

  // Unknown process name cannot be toggled even in kAuto.
  EXPECT_TRUE(HandlePreeditWindowMenuSelect(
      TipLangBarCallback::kPreeditWindowToggleApp, "", &config, &updated));
  EXPECT_FALSE(updated);

  // Header item is handled as a no-op; unrelated item returns false.
  EXPECT_TRUE(HandlePreeditWindowMenuSelect(
      TipLangBarCallback::kPreeditWindowHeader, "notepad.exe", &config,
      &updated));
  EXPECT_FALSE(updated);

  EXPECT_FALSE(HandlePreeditWindowMenuSelect(
      TipLangBarCallback::kHiragana, "notepad.exe", &config, &updated));
  EXPECT_FALSE(updated);
}

TEST(TipLangBarPreeditMenuTest, FallbackPersistenceWhenDirectWriteDenied) {
  InMemoryPreeditWindowConfigStorage primary;
  primary.set_allow_write(false);  // Simulates AppContainer write denial.

  int fallback_calls = 0;
  FallbackPreeditWindowConfigStorage storage(
      &primary, [&](absl::string_view content) {
        ++fallback_calls;
        primary.set_content(std::string(content));
        return true;
      });
  PreeditWindowConfig config(&storage);

  bool updated = false;
  EXPECT_TRUE(HandlePreeditWindowMenuSelect(
      TipLangBarCallback::kPreeditWindowAlways, "windowsterminal.exe", &config,
      &updated));
  EXPECT_TRUE(updated);
  EXPECT_EQ(fallback_calls, 1);
  EXPECT_EQ(config.LoadMode(), PreeditWindowMode::kAlways);

  EXPECT_TRUE(HandlePreeditWindowMenuSelect(
      TipLangBarCallback::kPreeditWindowAuto, "windowsterminal.exe", &config,
      &updated));
  EXPECT_TRUE(updated);
  EXPECT_EQ(fallback_calls, 2);

  EXPECT_TRUE(HandlePreeditWindowMenuSelect(
      TipLangBarCallback::kPreeditWindowToggleApp, "windowsterminal.exe",
      &config, &updated));
  EXPECT_TRUE(updated);
  EXPECT_EQ(fallback_calls, 3);
  EXPECT_FALSE(config.ShouldShowForProcess("windowsterminal.exe"));
}

TEST(TipLangBarPreeditMenuTest,
     LangBarButtonPreservesPreeditMenuStateAcrossInputModeUpdates) {
  auto callback = MakeComPtr<DummyLangBarCallback>();
  auto button = MakeComPtr<TipLangBarButton>(callback);

  constexpr TipLangBarMenuItem kMenu[] = {
      {kTipLangBarItemTypeDefault, TipLangBarCallback::kHiragana, 0, 1},
      {kTipLangBarItemTypeDefault, TipLangBarCallback::kDirect, 0, 2},
      {kTipLangBarItemTypeSeparator, 0, 0, 0},
      {kTipLangBarItemTypeGrayed, TipLangBarCallback::kPreeditWindowHeader, 0,
       0},
      {kTipLangBarItemTypeDefault, TipLangBarCallback::kPreeditWindowAuto, 0,
       0},
      {kTipLangBarItemTypeDefault, TipLangBarCallback::kPreeditWindowAlways, 0,
       0},
      {kTipLangBarItemTypeDefault, TipLangBarCallback::kPreeditWindowOff, 0, 0},
      {kTipLangBarItemTypeGrayed, TipLangBarCallback::kPreeditWindowToggleApp,
       0, 0},
  };
  constexpr TipLangBarMenuItem kDisabled = {kTipLangBarItemTypeDefault, 0, 0,
                                            0};
  ASSERT_HRESULT_SUCCEEDED(
      button->Init(nullptr, 0, kMenu, std::size(kMenu), kDisabled));

  PreeditWindowConfigData config;
  config.mode = PreeditWindowMode::kAuto;
  const PreeditWindowMenuState state = BuildPreeditWindowMenuState(
      config, "code - insiders.exe", EnglishLabels());
  ApplyPreeditWindowMenuState(button.get(), state);

  // Verify dynamic text exceeding TF_LBI_DESC_MAXLEN (32 chars) is preserved.
  const TipLangBarMenuData* toggle_item =
      button->FindMenuItem(TipLangBarCallback::kPreeditWindowToggleApp);
  ASSERT_NE(toggle_item, nullptr);
  EXPECT_EQ(toggle_item->text_, L"Auto Mode Target: code - insiders.exe");
  EXPECT_GT(toggle_item->text_.size(), static_cast<size_t>(TF_LBI_DESC_MAXLEN));
  EXPECT_EQ(toggle_item->flags_, kTipLangBarItemTypeChecked);

  // Input mode updates must not clobber preedit window radio/check/grayed
  // flags or dynamic text.
  ASSERT_HRESULT_SUCCEEDED(
      button->SelectMenuItem(TipLangBarCallback::kHiragana));
  ASSERT_HRESULT_SUCCEEDED(button->SelectMenuItem(TipLangBarCallback::kDirect));

  const TipLangBarMenuData* hiragana_item =
      button->FindMenuItem(TipLangBarCallback::kHiragana);
  const TipLangBarMenuData* direct_item =
      button->FindMenuItem(TipLangBarCallback::kDirect);
  const TipLangBarMenuData* header_item =
      button->FindMenuItem(TipLangBarCallback::kPreeditWindowHeader);
  const TipLangBarMenuData* auto_item =
      button->FindMenuItem(TipLangBarCallback::kPreeditWindowAuto);
  const TipLangBarMenuData* always_item =
      button->FindMenuItem(TipLangBarCallback::kPreeditWindowAlways);
  const TipLangBarMenuData* off_item =
      button->FindMenuItem(TipLangBarCallback::kPreeditWindowOff);
  ASSERT_NE(hiragana_item, nullptr);
  ASSERT_NE(direct_item, nullptr);
  ASSERT_NE(header_item, nullptr);
  ASSERT_NE(auto_item, nullptr);
  ASSERT_NE(always_item, nullptr);
  ASSERT_NE(off_item, nullptr);

  EXPECT_EQ(hiragana_item->flags_, kTipLangBarItemTypeDefault);
  EXPECT_EQ(direct_item->flags_, kTipLangBarItemTypeRadioChecked);
  EXPECT_EQ(header_item->flags_, kTipLangBarItemTypeGrayed);
  EXPECT_EQ(auto_item->flags_, kTipLangBarItemTypeRadioChecked);
  EXPECT_EQ(always_item->flags_, kTipLangBarItemTypeDefault);
  EXPECT_EQ(off_item->flags_, kTipLangBarItemTypeDefault);
  EXPECT_EQ(toggle_item->flags_, kTipLangBarItemTypeChecked);
  EXPECT_EQ(toggle_item->text_, L"Auto Mode Target: code - insiders.exe");
}

}  // namespace
}  // namespace tsf
}  // namespace win32
}  // namespace mozc
