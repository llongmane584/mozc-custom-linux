// Copyright 2010-2021, Google Inc.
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
//     * Neither the name of Google Inc. nor the names of its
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

#include <cstdint>
#include <iterator>
#include <string>
#include <utility>

#include "absl/log/log.h"
#include "absl/strings/string_view.h"
#include "base/win32/com.h"
#include "base/win32/wide_char.h"
#include "protocol/commands.pb.h"
#include "win32/base/preedit_window_config.h"
#include "win32/tip/tip_dll_module.h"
#include "win32/tip/tip_lang_bar_callback.h"
#include "win32/tip/tip_lang_bar_menu.h"
#include "win32/tip/tip_resource.h"

namespace mozc {
namespace win32 {
namespace tsf {
namespace {

std::wstring LoadMenuLabelOrFallback(HINSTANCE instance, UINT string_id,
                                     const wchar_t* fallback) {
  if (instance != nullptr && string_id != 0) {
    wchar_t buffer[256] = {};
    const int length = ::LoadStringW(instance, string_id, buffer,
                                     static_cast<int>(std::size(buffer)));
    if (length > 0) {
      return std::wstring(buffer, static_cast<size_t>(length));
    }
  }
  return fallback;
}

TipLangBarCallback::ItemId GetItemId(DWORD composition_mode) {
  switch (composition_mode) {
    case commands::DIRECT:
      return TipLangBarCallback::kDirect;
    case commands::HIRAGANA:
      return TipLangBarCallback::kHiragana;
    case commands::FULL_KATAKANA:
      return TipLangBarCallback::kFullKatakana;
    case commands::HALF_ASCII:
      return TipLangBarCallback::kHalfAlphanumeric;
    case commands::FULL_ASCII:
      return TipLangBarCallback::kFullAlphanumeric;
    case commands::HALF_KATAKANA:
      return TipLangBarCallback::kHalfKatakana;
    default:
      LOG(ERROR) << "Unknown composition mode: " << composition_mode;
      return TipLangBarCallback::kDirect;
  }
}

}  // namespace

PreeditWindowMenuState BuildPreeditWindowMenuState(
    const PreeditWindowConfigData& config, absl::string_view process_name,
    const PreeditWindowMenuLabels& labels) {
  PreeditWindowMenuState state;
  state.header_flags = kTipLangBarItemTypeGrayed;
  state.auto_flags = (config.mode == PreeditWindowMode::kAuto)
                         ? kTipLangBarItemTypeRadioChecked
                         : kTipLangBarItemTypeDefault;
  state.always_flags = (config.mode == PreeditWindowMode::kAlways)
                           ? kTipLangBarItemTypeRadioChecked
                           : kTipLangBarItemTypeDefault;
  state.off_flags = (config.mode == PreeditWindowMode::kOff)
                        ? kTipLangBarItemTypeRadioChecked
                        : kTipLangBarItemTypeDefault;

  const std::string normalized_process = NormalizeProcessName(process_name);
  if (normalized_process.empty()) {
    state.toggle_app_flags = kTipLangBarItemTypeGrayed;
    state.toggle_app_text = labels.target_unknown;
    return state;
  }

  const bool enabled_in_auto = ShouldShowPreeditWindow(
      normalized_process, PreeditWindowMode::kAuto, config.additional_processes,
      config.excluded_processes);
  const bool can_toggle = (config.mode == PreeditWindowMode::kAuto);
  int toggle_flags = kTipLangBarItemTypeDefault;
  if (enabled_in_auto) {
    toggle_flags |= kTipLangBarItemTypeChecked;
  }
  if (!can_toggle) {
    toggle_flags |= kTipLangBarItemTypeGrayed;
  }
  state.toggle_app_flags = toggle_flags;
  state.toggle_app_text = labels.target_prefix + Utf8ToWide(normalized_process);
  return state;
}

void ApplyPreeditWindowMenuState(TipLangBarButton* button,
                                 const PreeditWindowMenuState& state) {
  if (button == nullptr) {
    return;
  }
  button->UpdateMenuItem(TipLangBarCallback::kPreeditWindowHeader,
                         state.header_flags);
  button->UpdateMenuItem(TipLangBarCallback::kPreeditWindowAuto,
                         state.auto_flags);
  button->UpdateMenuItem(TipLangBarCallback::kPreeditWindowAlways,
                         state.always_flags);
  button->UpdateMenuItem(TipLangBarCallback::kPreeditWindowOff,
                         state.off_flags);
  button->UpdateMenuItem(TipLangBarCallback::kPreeditWindowToggleApp,
                         state.toggle_app_flags, state.toggle_app_text);
}

bool HandlePreeditWindowMenuSelect(TipLangBarCallback::ItemId menu_id,
                                   absl::string_view process_name,
                                   PreeditWindowConfig* config,
                                   bool* config_updated) {
  if (config_updated != nullptr) {
    *config_updated = false;
  }
  switch (menu_id) {
    case TipLangBarCallback::kPreeditWindowHeader:
      return true;
    case TipLangBarCallback::kPreeditWindowAuto: {
      const bool saved =
          config != nullptr && config->SaveMode(PreeditWindowMode::kAuto);
      if (config_updated != nullptr) {
        *config_updated = saved;
      }
      return true;
    }
    case TipLangBarCallback::kPreeditWindowAlways: {
      const bool saved =
          config != nullptr && config->SaveMode(PreeditWindowMode::kAlways);
      if (config_updated != nullptr) {
        *config_updated = saved;
      }
      return true;
    }
    case TipLangBarCallback::kPreeditWindowOff: {
      const bool saved =
          config != nullptr && config->SaveMode(PreeditWindowMode::kOff);
      if (config_updated != nullptr) {
        *config_updated = saved;
      }
      return true;
    }
    case TipLangBarCallback::kPreeditWindowToggleApp: {
      if (config == nullptr) {
        return true;
      }
      if (config->LoadMode() != PreeditWindowMode::kAuto) {
        return true;
      }
      const std::string normalized_process = NormalizeProcessName(process_name);
      if (normalized_process.empty()) {
        return true;
      }
      const bool saved = config->ToggleProcessInAutoMode(normalized_process);
      if (config_updated != nullptr) {
        *config_updated = saved;
      }
      return true;
    }
    default:
      return false;
  }
}

// Initializes the input mode button, which is shown in the taskbar.
HRESULT TipLangBar::InitLangBar(TipLangBarCallback* text_service) {
  HRESULT result = S_OK;

  // TODO(yukawa): Optimize this method. We do not need to obtain an instance of
  // ITfLangBarItemMgr unless there remains something to be initialized for
  // LangBar.

  // A workaround to satisfy both b/6106437 and b/6641460.
  // Keep the instance in |lang_bar_item_mgr_|.
  if (!lang_bar_item_mgr_) {
    result = TF_CreateLangBarItemMgr(lang_bar_item_mgr_.put());
    if (FAILED(result)) {
      return result;
    }
    if (!lang_bar_item_mgr_) {
      return E_FAIL;
    }
  }

  const TipLangBarMenuItem kInputMenuDisabled = {kTipLangBarItemTypeDefault, 0,
                                                 IDS_DISABLED, IDI_DISABLED};

  if (!input_mode_button_for_win8_) {
    // Add the "Input Mode" button.
    constexpr TipLangBarMenuItem kInputMenu[] = {
        {kTipLangBarItemTypeDefault, TipLangBarCallback::kHiragana,
         IDS_HIRAGANA, IDI_HIRAGANA},
        {kTipLangBarItemTypeDefault, TipLangBarCallback::kFullKatakana,
         IDS_FULL_KATAKANA, IDI_FULL_KATAKANA},
        {kTipLangBarItemTypeDefault, TipLangBarCallback::kFullAlphanumeric,
         IDS_FULL_ALPHANUMERIC, IDI_FULL_ALPHANUMERIC},
        {kTipLangBarItemTypeDefault, TipLangBarCallback::kHalfKatakana,
         IDS_HALF_KATAKANA, IDI_HALF_KATAKANA},
        {kTipLangBarItemTypeDefault, TipLangBarCallback::kHalfAlphanumeric,
         IDS_HALF_ALPHANUMERIC, IDI_HALF_ALPHANUMERIC},
        {kTipLangBarItemTypeDefault, TipLangBarCallback::kDirect, IDS_DIRECT,
         IDI_DIRECT},
        {kTipLangBarItemTypeSeparator, 0, 0, 0},
        {kTipLangBarItemTypeDefault, TipLangBarCallback::kDictionary,
         IDS_DICTIONARY, 0},
        {kTipLangBarItemTypeDefault, TipLangBarCallback::kWordRegister,
         IDS_WORD_REGISTER, 0},
        {kTipLangBarItemTypeDefault, TipLangBarCallback::kProperty,
         IDS_PROPERTY, 0},
        {kTipLangBarItemTypeSeparator, 0, 0, 0},
        {kTipLangBarItemTypeDefault, TipLangBarCallback::kAbout, IDS_ABOUT, 0},
        {kTipLangBarItemTypeDefault, TipLangBarCallback::kHelp, IDS_HELP, 0},
        {kTipLangBarItemTypeSeparator, 0, 0, 0},
        {kTipLangBarItemTypeGrayed, TipLangBarCallback::kPreeditWindowHeader,
         IDS_PREEDIT_WINDOW_HEADER, 0},
        {kTipLangBarItemTypeDefault, TipLangBarCallback::kPreeditWindowAuto,
         IDS_PREEDIT_WINDOW_AUTO, 0},
        {kTipLangBarItemTypeDefault, TipLangBarCallback::kPreeditWindowAlways,
         IDS_PREEDIT_WINDOW_ALWAYS, 0},
        {kTipLangBarItemTypeDefault, TipLangBarCallback::kPreeditWindowOff,
         IDS_PREEDIT_WINDOW_OFF, 0},
        {kTipLangBarItemTypeGrayed, TipLangBarCallback::kPreeditWindowToggleApp,
         IDS_PREEDIT_WINDOW_TARGET_UNKNOWN, 0},
    };

    auto input_mode_menu = MakeComPtr<TipLangBarButton>(text_service);
    if (input_mode_menu == nullptr) {
      return E_OUTOFMEMORY;
    }

    preedit_menu_labels_.target_prefix = LoadMenuLabelOrFallback(
        TipDllModule::module_handle(), IDS_PREEDIT_WINDOW_TARGET_PREFIX,
        L"Auto Mode Target: ");
    preedit_menu_labels_.target_unknown = LoadMenuLabelOrFallback(
        TipDllModule::module_handle(), IDS_PREEDIT_WINDOW_TARGET_UNKNOWN,
        L"Auto Mode Target (Unknown)");

    result = input_mode_menu->Init(TipDllModule::module_handle(),
                                   IDS_WIN8_TRAY_ITEM, kInputMenu,
                                   std::size(kInputMenu), kInputMenuDisabled);
    if (FAILED(result)) {
      return result;
    }
    ApplyPreeditWindowMenuState(
        input_mode_menu.get(),
        BuildPreeditWindowMenuState(PreeditWindowConfigData{}, "",
                                    preedit_menu_labels_));
    result = lang_bar_item_mgr_->AddItem(input_mode_menu.get());
    input_mode_button_for_win8_ = std::move(input_mode_menu);
  }

  return result;
}

// IMPORTANT: See b/6106437 and b/6641460 before you change this method.
HRESULT TipLangBar::UninitLangBar() {
  HRESULT result = S_OK;

  // A workaround to satisfy both b/6106437 and b/6641460.
  // Retrieve the instance from |lang_bar_item_mgr_|.
  wil::com_ptr_nothrow<ITfLangBarItemMgr> item = std::move(lang_bar_item_mgr_);
  if (!item) {
    return E_FAIL;
  }

  if (input_mode_button_for_win8_) {
    item->RemoveItem(input_mode_button_for_win8_.get());
    input_mode_button_for_win8_.reset();
  }
  return result;
}

HRESULT TipLangBar::UpdateMenu(bool enabled, uint32_t composition_mode) {
  const UINT menu_id = GetItemId(composition_mode);
  input_mode_button_for_win8_->SelectMenuItem(menu_id);
  input_mode_button_for_win8_->SetEnabled(enabled);
  return S_OK;
}

HRESULT TipLangBar::UpdatePreeditWindowMenu(
    const PreeditWindowConfigData& config, absl::string_view process_name) {
  if (!input_mode_button_for_win8_) {
    return E_FAIL;
  }
  ApplyPreeditWindowMenuState(
      input_mode_button_for_win8_.get(),
      BuildPreeditWindowMenuState(config, process_name, preedit_menu_labels_));
  return S_OK;
}

bool TipLangBar::IsInitialized() const {
  return input_mode_button_for_win8_ != nullptr;
}

}  // namespace tsf
}  // namespace win32
}  // namespace mozc
