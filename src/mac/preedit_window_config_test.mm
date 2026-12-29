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

#import <Foundation/Foundation.h>

#include "testing/gunit.h"

namespace mozc {
namespace mac {
namespace {

class PreeditWindowConfigTest : public testing::Test {
 protected:
  void SetUp() override {
    suite_name_ = [NSString stringWithFormat:@"org.mozc.test.preedit.%@",
                                             [[NSUUID UUID] UUIDString]];
    defaults_ = [[NSUserDefaults alloc] initWithSuiteName:suite_name_];
    [defaults_ removePersistentDomainForName:suite_name_];
  }

  void TearDown() override {
    [defaults_ removePersistentDomainForName:suite_name_];
    defaults_ = nil;
    suite_name_ = nil;
  }

  NSString *suite_name_ = nil;
  NSUserDefaults *defaults_ = nil;
};

TEST_F(PreeditWindowConfigTest, ParseAndFormatMode) {
  EXPECT_EQ(ParsePreeditWindowMode("auto"), PreeditWindowMode::kAuto);
  EXPECT_EQ(ParsePreeditWindowMode("AUTO"), PreeditWindowMode::kAuto);
  EXPECT_EQ(ParsePreeditWindowMode("always"), PreeditWindowMode::kAlways);
  EXPECT_EQ(ParsePreeditWindowMode("Always"), PreeditWindowMode::kAlways);
  EXPECT_EQ(ParsePreeditWindowMode("off"), PreeditWindowMode::kOff);
  EXPECT_EQ(ParsePreeditWindowMode("OFF"), PreeditWindowMode::kOff);
  EXPECT_EQ(ParsePreeditWindowMode("unknown"), PreeditWindowMode::kAuto);
  EXPECT_EQ(ParsePreeditWindowMode(""), PreeditWindowMode::kAuto);

  EXPECT_EQ(PreeditWindowModeToString(PreeditWindowMode::kAuto), "auto");
  EXPECT_EQ(PreeditWindowModeToString(PreeditWindowMode::kAlways), "always");
  EXPECT_EQ(PreeditWindowModeToString(PreeditWindowMode::kOff), "off");
}

TEST_F(PreeditWindowConfigTest, DefaultTargetBundles) {
  EXPECT_TRUE(IsDefaultPreeditWindowTargetBundle("com.apple.Terminal"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetBundle("com.googlecode.iterm2"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetBundle("com.mitchellh.ghostty"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetBundle("com.github.wez.wezterm"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetBundle("org.alacritty"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetBundle("net.kovidgoyal.kitty"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetBundle("dev.warp.Warp-Stable"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetBundle("com.microsoft.VSCode"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetBundle("com.todesktop.230313mzl4w4u92"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetBundle("com.google.antigravity"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetBundle("com.google.android.studio"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetBundle("com.google.android.studio-EAP"));
  EXPECT_TRUE(IsDefaultPreeditWindowTargetBundle("dev.zed.Zed"));

  EXPECT_FALSE(IsDefaultPreeditWindowTargetBundle(""));
  EXPECT_FALSE(IsDefaultPreeditWindowTargetBundle("com.apple.Safari"));
  EXPECT_FALSE(IsDefaultPreeditWindowTargetBundle("com.apple.Notes"));
}

TEST_F(PreeditWindowConfigTest, ShouldShowPrecedence) {
  const BundleIdSet additional = {"com.example.CustomTerm", "com.example.Both"};
  const BundleIdSet excluded = {"com.apple.Terminal", "com.example.Both"};

  // kOff always hides.
  EXPECT_FALSE(ShouldShowPreeditWindow("com.googlecode.iterm2", PreeditWindowMode::kOff,
                                       additional, excluded));
  EXPECT_FALSE(ShouldShowPreeditWindow("com.example.CustomTerm", PreeditWindowMode::kOff,
                                       additional, excluded));

  // kAlways always shows (even for excluded or empty bundle ID).
  EXPECT_TRUE(ShouldShowPreeditWindow("com.apple.Safari", PreeditWindowMode::kAlways,
                                      additional, excluded));
  EXPECT_TRUE(ShouldShowPreeditWindow("com.apple.Terminal", PreeditWindowMode::kAlways,
                                      additional, excluded));
  EXPECT_TRUE(ShouldShowPreeditWindow("", PreeditWindowMode::kAlways, additional, excluded));

  // kAuto: excluded takes precedence over additional and defaults.
  EXPECT_FALSE(ShouldShowPreeditWindow("com.apple.Terminal", PreeditWindowMode::kAuto,
                                       additional, excluded));
  EXPECT_FALSE(ShouldShowPreeditWindow("com.example.Both", PreeditWindowMode::kAuto,
                                       additional, excluded));
  EXPECT_TRUE(ShouldShowPreeditWindow("com.example.CustomTerm", PreeditWindowMode::kAuto,
                                      additional, excluded));
  EXPECT_TRUE(ShouldShowPreeditWindow("com.mitchellh.ghostty", PreeditWindowMode::kAuto,
                                      additional, excluded));
  EXPECT_FALSE(ShouldShowPreeditWindow("com.apple.Safari", PreeditWindowMode::kAuto,
                                       additional, excluded));
  EXPECT_FALSE(ShouldShowPreeditWindow("", PreeditWindowMode::kAuto, additional, excluded));
}

TEST_F(PreeditWindowConfigTest, DefaultsPersistenceAndToggle) {
  // Default mode is kAuto.
  EXPECT_EQ(LoadPreeditWindowMode(defaults_), PreeditWindowMode::kAuto);
  EXPECT_TRUE(ShouldShowPreeditWindowForBundle("com.apple.Terminal", defaults_));
  EXPECT_FALSE(ShouldShowPreeditWindowForBundle("com.apple.Safari", defaults_));

  // Switch to kAlways and kOff.
  SavePreeditWindowMode(PreeditWindowMode::kAlways, defaults_);
  EXPECT_EQ(LoadPreeditWindowMode(defaults_), PreeditWindowMode::kAlways);
  EXPECT_TRUE(ShouldShowPreeditWindowForBundle("com.apple.Safari", defaults_));

  SavePreeditWindowMode(PreeditWindowMode::kOff, defaults_);
  EXPECT_EQ(LoadPreeditWindowMode(defaults_), PreeditWindowMode::kOff);
  EXPECT_FALSE(ShouldShowPreeditWindowForBundle("com.apple.Terminal", defaults_));

  // Back to kAuto and toggle a default app off then back on.
  SavePreeditWindowMode(PreeditWindowMode::kAuto, defaults_);
  TogglePreeditWindowForBundle("com.apple.Terminal", defaults_);
  EXPECT_FALSE(IsBundleEnabledInAutoMode("com.apple.Terminal", defaults_));
  EXPECT_FALSE(ShouldShowPreeditWindowForBundle("com.apple.Terminal", defaults_));
  EXPECT_EQ(LoadExcludedPreeditBundleIDs(defaults_).count("com.apple.Terminal"), 1);

  TogglePreeditWindowForBundle("com.apple.Terminal", defaults_);
  EXPECT_TRUE(IsBundleEnabledInAutoMode("com.apple.Terminal", defaults_));
  EXPECT_TRUE(ShouldShowPreeditWindowForBundle("com.apple.Terminal", defaults_));
  EXPECT_EQ(LoadExcludedPreeditBundleIDs(defaults_).count("com.apple.Terminal"), 0);
  EXPECT_EQ(LoadAdditionalPreeditBundleIDs(defaults_).count("com.apple.Terminal"), 0);

  // Toggle a non-default app on then back off.
  TogglePreeditWindowForBundle("com.example.MyCLI", defaults_);
  EXPECT_TRUE(IsBundleEnabledInAutoMode("com.example.MyCLI", defaults_));
  EXPECT_TRUE(ShouldShowPreeditWindowForBundle("com.example.MyCLI", defaults_));
  EXPECT_EQ(LoadAdditionalPreeditBundleIDs(defaults_).count("com.example.MyCLI"), 1);

  TogglePreeditWindowForBundle("com.example.MyCLI", defaults_);
  EXPECT_FALSE(IsBundleEnabledInAutoMode("com.example.MyCLI", defaults_));
  EXPECT_FALSE(ShouldShowPreeditWindowForBundle("com.example.MyCLI", defaults_));
  EXPECT_EQ(LoadAdditionalPreeditBundleIDs(defaults_).count("com.example.MyCLI"), 0);
}

}  // namespace
}  // namespace mac
}  // namespace mozc
