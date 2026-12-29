// Copyright 2010-2026, Google Inc.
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

#ifndef MOZC_MAC_PREEDIT_WINDOW_CONFIG_H_
#define MOZC_MAC_PREEDIT_WINDOW_CONFIG_H_

#import <Foundation/Foundation.h>

#include <functional>
#include <set>
#include <string>

#include "absl/strings/string_view.h"

namespace mozc {
namespace mac {

enum class PreeditWindowMode {
  kAuto = 0,
  kAlways = 1,
  kOff = 2,
};

using BundleIdSet = std::set<std::string, std::less<>>;

// NSUserDefaults keys.
extern NSString *const kPreeditWindowModeKey;
extern NSString *const kPreeditWindowAdditionalBundleIDsKey;
extern NSString *const kPreeditWindowExcludedBundleIDsKey;

// Converts between string representations ("auto", "always", "off") and enum.
PreeditWindowMode ParsePreeditWindowMode(absl::string_view value);
absl::string_view PreeditWindowModeToString(PreeditWindowMode mode);

// Returns true if |bundle_id| is in the built-in default list of terminals
// and IDEs where floating preedit display is enabled in kAuto mode.
bool IsDefaultPreeditWindowTargetBundle(absl::string_view bundle_id);

// Pure evaluation of whether the floating preedit window should be shown.
bool ShouldShowPreeditWindow(absl::string_view bundle_id, PreeditWindowMode mode,
                             const BundleIdSet &additional_bundles,
                             const BundleIdSet &excluded_bundles);

// NSUserDefaults-backed helpers. Pass nil to use [NSUserDefaults standardUserDefaults].
PreeditWindowMode LoadPreeditWindowMode(NSUserDefaults *defaults);
void SavePreeditWindowMode(PreeditWindowMode mode, NSUserDefaults *defaults);

BundleIdSet LoadAdditionalPreeditBundleIDs(NSUserDefaults *defaults);
BundleIdSet LoadExcludedPreeditBundleIDs(NSUserDefaults *defaults);

// Returns whether the floating preedit window should be shown for |bundle_id|
// according to the stored preferences in |defaults|.
bool ShouldShowPreeditWindowForBundle(absl::string_view bundle_id, NSUserDefaults *defaults);

// Returns whether |bundle_id| would show the floating preedit window under kAuto
// mode (considering built-in defaults, additional, and excluded lists).
bool IsBundleEnabledInAutoMode(absl::string_view bundle_id, NSUserDefaults *defaults);

// Toggles whether |bundle_id| is enabled in kAuto mode and persists the change.
void TogglePreeditWindowForBundle(absl::string_view bundle_id, NSUserDefaults *defaults);

}  // namespace mac
}  // namespace mozc

#endif  // MOZC_MAC_PREEDIT_WINDOW_CONFIG_H_
