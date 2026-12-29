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

#import "mac/preedit_window_config.h"

#include <array>
#include <string>

#include "absl/strings/ascii.h"
#include "absl/strings/string_view.h"

namespace mozc {
namespace mac {

NSString *const kPreeditWindowModeKey = @"PreeditWindowMode";
NSString *const kPreeditWindowAdditionalBundleIDsKey = @"PreeditWindowAdditionalBundleIDs";
NSString *const kPreeditWindowExcludedBundleIDsKey = @"PreeditWindowExcludedBundleIDs";

namespace {

constexpr std::array<absl::string_view, 23> kDefaultTargetBundleIDs = {
    // Terminal emulators
    "com.apple.Terminal",
    "com.googlecode.iterm2",
    "com.mitchellh.ghostty",
    "com.github.wez.wezterm",
    "org.alacritty",
    "io.alacritty",
    "net.kovidgoyal.kitty",
    "dev.warp.Warp-Stable",
    "dev.warp.Warp-Preview",
    "co.zeit.hyper",
    "org.tabby",
    "com.raphaelamorim.rio",
    "com.cmuxterm.app",
    "dev.cmux.app",
    // IDEs / editors with integrated terminals
    "com.microsoft.VSCode",
    "com.microsoft.VSCodeInsiders",
    "com.todesktop.230313mzl4w4u92",  // Cursor
    "com.exafunction.windsurf",
    "com.google.antigravity",
    "com.google.android.studio",
    "com.google.android.studio-EAP",
    "dev.zed.Zed",
    "dev.zed.Zed-Preview",
};

NSUserDefaults *ResolveDefaults(NSUserDefaults *defaults) {
  return defaults != nil ? defaults : [NSUserDefaults standardUserDefaults];
}

BundleIdSet LoadBundleIdSet(NSUserDefaults *defaults, NSString *key) {
  BundleIdSet result;
  NSArray *raw_array = [ResolveDefaults(defaults) arrayForKey:key];
  if (![raw_array isKindOfClass:[NSArray class]]) {
    return result;
  }
  for (id item in raw_array) {
    if ([item isKindOfClass:[NSString class]]) {
      NSString *str = static_cast<NSString *>(item);
      if ([str length] > 0) {
        result.emplace([str UTF8String]);
      }
    }
  }
  return result;
}

void SaveBundleIdSet(const BundleIdSet &bundles, NSUserDefaults *defaults, NSString *key) {
  NSMutableArray<NSString *> *array = [NSMutableArray arrayWithCapacity:bundles.size()];
  for (const std::string &bundle : bundles) {
    [array addObject:[NSString stringWithUTF8String:bundle.c_str()]];
  }
  NSUserDefaults *resolved = ResolveDefaults(defaults);
  [resolved setObject:array forKey:key];
  [resolved synchronize];
}

}  // namespace

PreeditWindowMode ParsePreeditWindowMode(absl::string_view value) {
  const std::string lowered = absl::AsciiStrToLower(value);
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

bool IsDefaultPreeditWindowTargetBundle(absl::string_view bundle_id) {
  if (bundle_id.empty()) {
    return false;
  }
  for (absl::string_view candidate : kDefaultTargetBundleIDs) {
    if (bundle_id == candidate) {
      return true;
    }
  }
  return false;
}

bool ShouldShowPreeditWindow(absl::string_view bundle_id, PreeditWindowMode mode,
                             const BundleIdSet &additional_bundles,
                             const BundleIdSet &excluded_bundles) {
  switch (mode) {
    case PreeditWindowMode::kOff:
      return false;
    case PreeditWindowMode::kAlways:
      return true;
    case PreeditWindowMode::kAuto:
      break;
  }
  if (bundle_id.empty()) {
    return false;
  }
  if (excluded_bundles.find(bundle_id) != excluded_bundles.end()) {
    return false;
  }
  if (additional_bundles.find(bundle_id) != additional_bundles.end()) {
    return true;
  }
  return IsDefaultPreeditWindowTargetBundle(bundle_id);
}

PreeditWindowMode LoadPreeditWindowMode(NSUserDefaults *defaults) {
  NSString *raw = [ResolveDefaults(defaults) stringForKey:kPreeditWindowModeKey];
  if (raw == nil) {
    return PreeditWindowMode::kAuto;
  }
  return ParsePreeditWindowMode([raw UTF8String]);
}

void SavePreeditWindowMode(PreeditWindowMode mode, NSUserDefaults *defaults) {
  absl::string_view mode_str = PreeditWindowModeToString(mode);
  NSString *ns_str = [[NSString alloc] initWithBytes:mode_str.data()
                                              length:mode_str.size()
                                            encoding:NSUTF8StringEncoding];
  NSUserDefaults *resolved = ResolveDefaults(defaults);
  [resolved setObject:ns_str forKey:kPreeditWindowModeKey];
  [resolved synchronize];
}

BundleIdSet LoadAdditionalPreeditBundleIDs(NSUserDefaults *defaults) {
  return LoadBundleIdSet(defaults, kPreeditWindowAdditionalBundleIDsKey);
}

BundleIdSet LoadExcludedPreeditBundleIDs(NSUserDefaults *defaults) {
  return LoadBundleIdSet(defaults, kPreeditWindowExcludedBundleIDsKey);
}

bool ShouldShowPreeditWindowForBundle(absl::string_view bundle_id, NSUserDefaults *defaults) {
  const PreeditWindowMode mode = LoadPreeditWindowMode(defaults);
  if (mode == PreeditWindowMode::kOff) {
    return false;
  }
  if (mode == PreeditWindowMode::kAlways) {
    return true;
  }
  const BundleIdSet additional = LoadAdditionalPreeditBundleIDs(defaults);
  const BundleIdSet excluded = LoadExcludedPreeditBundleIDs(defaults);
  return ShouldShowPreeditWindow(bundle_id, mode, additional, excluded);
}

bool IsBundleEnabledInAutoMode(absl::string_view bundle_id, NSUserDefaults *defaults) {
  const BundleIdSet additional = LoadAdditionalPreeditBundleIDs(defaults);
  const BundleIdSet excluded = LoadExcludedPreeditBundleIDs(defaults);
  return ShouldShowPreeditWindow(bundle_id, PreeditWindowMode::kAuto, additional, excluded);
}

void TogglePreeditWindowForBundle(absl::string_view bundle_id, NSUserDefaults *defaults) {
  if (bundle_id.empty()) {
    return;
  }
  BundleIdSet additional = LoadAdditionalPreeditBundleIDs(defaults);
  BundleIdSet excluded = LoadExcludedPreeditBundleIDs(defaults);
  const bool currently_enabled =
      ShouldShowPreeditWindow(bundle_id, PreeditWindowMode::kAuto, additional, excluded);
  const std::string bundle_str(bundle_id);

  if (currently_enabled) {
    additional.erase(bundle_str);
    if (IsDefaultPreeditWindowTargetBundle(bundle_id)) {
      excluded.insert(bundle_str);
    }
  } else {
    excluded.erase(bundle_str);
    if (!IsDefaultPreeditWindowTargetBundle(bundle_id)) {
      additional.insert(bundle_str);
    }
  }

  SaveBundleIdSet(additional, defaults, kPreeditWindowAdditionalBundleIDsKey);
  SaveBundleIdSet(excluded, defaults, kPreeditWindowExcludedBundleIDsKey);
}

}  // namespace mac
}  // namespace mozc
