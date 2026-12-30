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

#include "config/boundary_symbol_config.h"

#include <memory>
#include <string>

#include "base/config_file_stream.h"
#include "base/file_util.h"
#include "testing/gmock.h"
#include "testing/gunit.h"
#include "testing/mozctest.h"

namespace mozc::config {
namespace {

class BoundarySymbolConfigTest : public testing::TestWithTempUserProfile {};

TEST_F(BoundarySymbolConfigTest, DefaultSetBehavior) {
  const BoundarySymbolSet set = BoundarySymbolSet::Default();
  EXPECT_TRUE(set.IsBoundarySymbolOnly("「"));
  EXPECT_TRUE(set.IsBoundarySymbolOnly("」"));
  EXPECT_TRUE(set.IsBoundarySymbolOnly("「」"));
  EXPECT_TRUE(set.IsBoundarySymbolOnly("、。"));
  EXPECT_TRUE(set.IsBoundarySymbolOnly("()[]"));
  EXPECT_FALSE(set.IsBoundarySymbolOnly(""));
  EXPECT_FALSE(set.IsBoundarySymbolOnly("操作"));
  EXPECT_FALSE(set.IsBoundarySymbolOnly("「操作」"));
  EXPECT_FALSE(set.IsBoundarySymbolOnly("ー"));  // Katakana prolonged mark.

  const auto split = set.SplitBoundarySymbols("「そうさ」");
  EXPECT_EQ(split.leading, "「");
  EXPECT_EQ(split.core, "そうさ");
  EXPECT_EQ(split.trailing, "」");

  const auto split_multi = set.SplitBoundarySymbols("『（そう・さ）』。");
  EXPECT_EQ(split_multi.leading, "『（");
  EXPECT_EQ(split_multi.core, "そう・さ");
  EXPECT_EQ(split_multi.trailing, "）』。");

  const auto split_all = set.SplitBoundarySymbols("「」");
  EXPECT_EQ(split_all.leading, "「」");
  EXPECT_EQ(split_all.core, "");
  EXPECT_EQ(split_all.trailing, "");

  const auto split_none = set.SplitBoundarySymbols("そうさ");
  EXPECT_EQ(split_none.leading, "");
  EXPECT_EQ(split_none.core, "そうさ");
  EXPECT_EQ(split_none.trailing, "");
}

TEST_F(BoundarySymbolConfigTest, ParseCustomFormatAndEscapes) {
  const BoundarySymbolSet set = BoundarySymbolSet::Parse(
      "# Comment line\n"
      "  # Indented comment\n"
      "\n"
      "「 」\r\n"
      "\\# \\\\ \\s ★\n");
  EXPECT_TRUE(set.IsBoundarySymbolOnly("「"));
  EXPECT_TRUE(set.IsBoundarySymbolOnly("」"));
  EXPECT_TRUE(set.IsBoundarySymbolOnly("#"));
  EXPECT_TRUE(set.IsBoundarySymbolOnly("\\"));
  EXPECT_TRUE(set.IsBoundarySymbolOnly(" "));
  EXPECT_TRUE(set.IsBoundarySymbolOnly("★"));
  EXPECT_FALSE(set.IsBoundarySymbolOnly("（"));
  EXPECT_FALSE(set.IsBoundarySymbolOnly("。"));
}

TEST_F(BoundarySymbolConfigTest, FileReloadAndDisableAndDeleteFallback) {
  BoundarySymbolConfig config;
  const std::string path =
      ConfigFileStream::GetFileName(BoundarySymbolConfig::kConfigFileName);

  // Without file, falls back to default.
  {
    auto snap = config.GetSnapshot();
    EXPECT_TRUE(snap->IsBoundarySymbolOnly("「"));
    EXPECT_FALSE(snap->IsBoundarySymbolOnly("★"));
  }

  // Creating file overrides default set.
  ASSERT_OK(FileUtil::SetContents(path, "★☆\n"));
  {
    auto snap = config.GetSnapshot();
    EXPECT_FALSE(snap->IsBoundarySymbolOnly("「"));
    EXPECT_TRUE(snap->IsBoundarySymbolOnly("★"));
    EXPECT_TRUE(snap->IsBoundarySymbolOnly("☆"));
  }

  // Empty/comment-only file disables boundary symbol normalization.
  ASSERT_OK(FileUtil::SetContents(path, "# disabled\n"));
  config.Reload();
  {
    auto snap = config.GetSnapshot();
    EXPECT_TRUE(snap->empty());
    EXPECT_FALSE(snap->IsBoundarySymbolOnly("「"));
    EXPECT_FALSE(snap->IsBoundarySymbolOnly("★"));
  }

  // Removing file falls back to default again.
  ASSERT_OK(FileUtil::Unlink(path));
  {
    auto snap = config.GetSnapshot();
    EXPECT_TRUE(snap->IsBoundarySymbolOnly("「"));
    EXPECT_FALSE(snap->IsBoundarySymbolOnly("★"));
  }
}

}  // namespace
}  // namespace mozc::config
