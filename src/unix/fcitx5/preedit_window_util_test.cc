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

#include "unix/fcitx5/preedit_window_util.h"

#include <fcitx-utils/textformatflags.h>
#include <fcitx/text.h>

#include <cstdint>
#include <optional>
#include <string>

#include "absl/strings/string_view.h"
#include "protocol/commands.pb.h"
#include "testing/gunit.h"
#include "unix/base/preedit_window_config.h"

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
    content_ = std::string(content);
    return true;
  }

 private:
  std::optional<std::string> content_;
};

void AddSegment(mozc::commands::Preedit* preedit, absl::string_view value,
                mozc::commands::Preedit_Segment::Annotation annotation) {
  mozc::commands::Preedit_Segment* segment = preedit->add_segment();
  segment->set_value(std::string(value));
  segment->set_annotation(annotation);
}

TEST(PreeditWindowUtilTest, ResolveTargetProgramName) {
  EXPECT_EQ(ResolveTargetProgramName("alacritty"), "alacritty");
  EXPECT_EQ(ResolveTargetProgramName("gnome-terminal-server"),
            "gnome-terminal-server");
  EXPECT_EQ(ResolveTargetProgramName("ptyxis"), "ptyxis");
  EXPECT_EQ(ResolveTargetProgramName("WezTerm-GUI"), "wezterm-gui");
  EXPECT_EQ(ResolveTargetProgramName("  /usr/bin/Code  "), "code");

  EXPECT_EQ(ResolveTargetProgramName(""), "");
  EXPECT_EQ(ResolveTargetProgramName("/usr/bin/"), "");
  EXPECT_EQ(ResolveTargetProgramName("alacritty\nfoo"), "");
  EXPECT_EQ(ResolveTargetProgramName(static_cast<const InputContext*>(nullptr)),
            "");
}

TEST(PreeditWindowUtilTest, ShouldUseFloatingPreeditByModeAndTarget) {
  PreeditWindowConfigData config_data;
  config_data.mode = PreeditWindowMode::kAuto;

  // Built-in default targets in kAuto mode.
  EXPECT_TRUE(ShouldUseFloatingPreedit("alacritty", config_data));
  EXPECT_TRUE(ShouldUseFloatingPreedit("gnome-terminal-server", config_data));
  EXPECT_TRUE(ShouldUseFloatingPreedit("ptyxis", config_data));
  EXPECT_TRUE(ShouldUseFloatingPreedit("/usr/bin/Code", config_data));
  EXPECT_TRUE(ShouldUseFloatingPreedit("antigravity", config_data));

  // Non-targets in kAuto mode.
  EXPECT_FALSE(ShouldUseFloatingPreedit("firefox", config_data));
  EXPECT_FALSE(ShouldUseFloatingPreedit("gedit", config_data));
  EXPECT_FALSE(ShouldUseFloatingPreedit("", config_data));

  // Additional and excluded lists (excluded takes precedence over additional
  // and defaults).
  config_data.additional_programs.insert("myapp");
  config_data.additional_programs.insert("alacritty");
  config_data.excluded_programs.insert("alacritty");
  EXPECT_TRUE(ShouldUseFloatingPreedit("myapp", config_data));
  EXPECT_FALSE(ShouldUseFloatingPreedit("alacritty", config_data));

  // kAlways mode shows for non-targets, excluded, and empty names.
  config_data.mode = PreeditWindowMode::kAlways;
  EXPECT_TRUE(ShouldUseFloatingPreedit("firefox", config_data));
  EXPECT_TRUE(ShouldUseFloatingPreedit("alacritty", config_data));
  EXPECT_TRUE(ShouldUseFloatingPreedit("", config_data));

  // kOff mode suppresses floating preedit for default and additional targets.
  config_data.mode = PreeditWindowMode::kOff;
  EXPECT_FALSE(ShouldUseFloatingPreedit("ptyxis", config_data));
  EXPECT_FALSE(ShouldUseFloatingPreedit("myapp", config_data));

  // Integration with PreeditWindowConfig backed by in-memory storage.
  InMemoryPreeditWindowConfigStorage storage;
  PreeditWindowConfig config(&storage);

  EXPECT_TRUE(ShouldUseFloatingPreedit("ptyxis", config));
  EXPECT_FALSE(ShouldUseFloatingPreedit("firefox", config));
  EXPECT_FALSE(ShouldUseFloatingPreedit(
      static_cast<const InputContext*>(nullptr), config));

  ASSERT_TRUE(config.ToggleProgramInAutoMode("firefox"));
  EXPECT_TRUE(ShouldUseFloatingPreedit("firefox", config));

  ASSERT_TRUE(config.ToggleProgramInAutoMode("ptyxis"));
  EXPECT_FALSE(ShouldUseFloatingPreedit("ptyxis", config));

  ASSERT_TRUE(config.SaveMode(PreeditWindowMode::kAlways));
  EXPECT_TRUE(ShouldUseFloatingPreedit("ptyxis", config));
  EXPECT_TRUE(ShouldUseFloatingPreedit(
      static_cast<const InputContext*>(nullptr), config));

  ASSERT_TRUE(config.SaveMode(PreeditWindowMode::kOff));
  EXPECT_FALSE(ShouldUseFloatingPreedit("firefox", config));
  EXPECT_FALSE(ShouldUseFloatingPreedit(
      static_cast<const InputContext*>(nullptr), config));
}

TEST(PreeditWindowUtilTest, BuildFloatingPreeditTextEmptyAndInvalid) {
  {
    mozc::commands::Preedit preedit;
    const Text text = BuildFloatingPreeditText(preedit);
    EXPECT_TRUE(text.empty());
    EXPECT_EQ(text.cursor(), -1);
    EXPECT_FALSE(HasNonEmptyPreeditText(text));
  }

  {
    mozc::commands::Preedit preedit;
    AddSegment(&preedit, "", mozc::commands::Preedit_Segment::UNDERLINE);
    AddSegment(&preedit, "", mozc::commands::Preedit_Segment::HIGHLIGHT);
    const Text text = BuildFloatingPreeditText(preedit);
    EXPECT_TRUE(text.empty());
    EXPECT_EQ(text.cursor(), -1);
    EXPECT_FALSE(HasNonEmptyPreeditText(text));
  }

  {
    mozc::commands::Preedit preedit;
    AddSegment(&preedit, "\xFF\xFE",
               mozc::commands::Preedit_Segment::UNDERLINE);
    const Text text = BuildFloatingPreeditText(preedit);
    EXPECT_TRUE(text.empty());
    EXPECT_EQ(text.cursor(), -1);
    EXPECT_FALSE(HasNonEmptyPreeditText(text));
  }

  // Empty Text containing an empty piece should still report false for
  // HasNonEmptyPreeditText.
  {
    Text empty_piece_text;
    empty_piece_text.append("");
    EXPECT_FALSE(empty_piece_text.empty());
    EXPECT_FALSE(HasNonEmptyPreeditText(empty_piece_text));
  }

  // Valid segment mixed with empty and invalid UTF-8 segments should not get
  // spurious separators.
  {
    mozc::commands::Preedit preedit;
    AddSegment(&preedit, "", mozc::commands::Preedit_Segment::UNDERLINE);
    AddSegment(&preedit, "変換", mozc::commands::Preedit_Segment::HIGHLIGHT);
    AddSegment(&preedit, "\xFF\xFE",
               mozc::commands::Preedit_Segment::UNDERLINE);
    const Text text = BuildFloatingPreeditText(preedit);
    EXPECT_TRUE(HasNonEmptyPreeditText(text));
    ASSERT_EQ(text.size(), 1);
    EXPECT_EQ(text.stringAt(0), "変換");
    EXPECT_EQ(text.formatAt(0), TextFormatFlags(TextFormatFlag::HighLight));
    EXPECT_EQ(text.toString(), "変換");
    EXPECT_EQ(text.cursor(), -1);
  }
}

TEST(PreeditWindowUtilTest, BuildFloatingPreeditTextPreConversionAndCaret) {
  // Single UNDERLINE segment with multibyte Japanese characters ("あいう").
  const std::string japanese = "あいう";
  const struct {
    uint32_t cursor_chars;
    int expected_bytes;
  } kJapaneseCases[] = {
      {0, 0},
      {1, 3},
      {2, 6},
      {3, 9},
      {99, 9},  // Out-of-range cursor clamped to end byte.
  };

  for (const auto& tc : kJapaneseCases) {
    mozc::commands::Preedit preedit;
    preedit.set_cursor(tc.cursor_chars);
    AddSegment(&preedit, japanese, mozc::commands::Preedit_Segment::UNDERLINE);
    const Text text = BuildFloatingPreeditText(preedit);
    EXPECT_TRUE(HasNonEmptyPreeditText(text));
    ASSERT_EQ(text.size(), 1);
    EXPECT_EQ(text.stringAt(0), japanese);
    EXPECT_EQ(text.formatAt(0), TextFormatFlags(TextFormatFlag::Underline));
    EXPECT_EQ(text.cursor(), tc.expected_bytes);
  }

  // Mixed ASCII and multibyte ("aあbい": byte lengths 1, 3, 1, 3).
  const std::string mixed = "aあbい";
  const struct {
    uint32_t cursor_chars;
    int expected_bytes;
  } kMixedCases[] = {
      {0, 0}, {1, 1}, {2, 4}, {3, 5}, {4, 8},
  };
  for (const auto& tc : kMixedCases) {
    mozc::commands::Preedit preedit;
    preedit.set_cursor(tc.cursor_chars);
    AddSegment(&preedit, mixed, mozc::commands::Preedit_Segment::UNDERLINE);
    const Text text = BuildFloatingPreeditText(preedit);
    EXPECT_EQ(text.toString(), mixed);
    EXPECT_EQ(text.cursor(), tc.expected_bytes);
  }

  // Multiple pre-conversion segments (no HIGHLIGHT): no separator inserted,
  // cursor computed across concatenated characters.
  {
    mozc::commands::Preedit preedit;
    // After "あい" (6 bytes) + "u" (1 byte) = 7 bytes.
    preedit.set_cursor(3);
    AddSegment(&preedit, "あい", mozc::commands::Preedit_Segment::UNDERLINE);
    AddSegment(&preedit, "uえ", mozc::commands::Preedit_Segment::NONE);
    const Text text = BuildFloatingPreeditText(preedit);
    ASSERT_EQ(text.size(), 2);
    EXPECT_EQ(text.stringAt(0), "あい");
    EXPECT_EQ(text.formatAt(0), TextFormatFlags(TextFormatFlag::Underline));
    EXPECT_EQ(text.stringAt(1), "uえ");
    EXPECT_EQ(text.formatAt(1), TextFormatFlags(TextFormatFlag::NoFlag));
    EXPECT_EQ(text.toString(), "あいuえ");
    EXPECT_EQ(text.cursor(), 7);
  }
}

TEST(PreeditWindowUtilTest,
     BuildFloatingPreeditTextConversionSegmentsAndHighlightSwitch) {
  // Single conversion segment: no separator, HighLight, cursor == -1.
  {
    mozc::commands::Preedit preedit;
    preedit.set_cursor(2);
    AddSegment(&preedit, "変換", mozc::commands::Preedit_Segment::HIGHLIGHT);
    const Text text = BuildFloatingPreeditText(preedit);
    ASSERT_EQ(text.size(), 1);
    EXPECT_EQ(text.stringAt(0), "変換");
    EXPECT_EQ(text.formatAt(0), TextFormatFlags(TextFormatFlag::HighLight));
    EXPECT_EQ(text.toString(), "変換");
    EXPECT_EQ(text.toStringForCommit(), "変換");
    EXPECT_EQ(text.cursor(), -1);
  }

  // Multiple conversion segments: DontCommit space separators between segments.
  {
    mozc::commands::Preedit preedit;
    preedit.set_cursor(0);
    AddSegment(&preedit, "今日", mozc::commands::Preedit_Segment::HIGHLIGHT);
    AddSegment(&preedit, "は", mozc::commands::Preedit_Segment::UNDERLINE);
    AddSegment(&preedit, "いい", mozc::commands::Preedit_Segment::UNDERLINE);
    AddSegment(&preedit, "天気です",
               mozc::commands::Preedit_Segment::UNDERLINE);
    const Text text = BuildFloatingPreeditText(preedit);

    ASSERT_EQ(text.size(), 7);
    EXPECT_EQ(text.stringAt(0), "今日");
    EXPECT_EQ(text.formatAt(0), TextFormatFlags(TextFormatFlag::HighLight));
    EXPECT_EQ(text.stringAt(1), kFloatingPreeditSegmentSeparator);
    EXPECT_EQ(text.formatAt(1), TextFormatFlags(TextFormatFlag::DontCommit));
    EXPECT_EQ(text.stringAt(2), "は");
    EXPECT_EQ(text.formatAt(2), TextFormatFlags(TextFormatFlag::Underline));
    EXPECT_EQ(text.stringAt(3), kFloatingPreeditSegmentSeparator);
    EXPECT_EQ(text.formatAt(3), TextFormatFlags(TextFormatFlag::DontCommit));
    EXPECT_EQ(text.stringAt(4), "いい");
    EXPECT_EQ(text.formatAt(4), TextFormatFlags(TextFormatFlag::Underline));
    EXPECT_EQ(text.stringAt(5), kFloatingPreeditSegmentSeparator);
    EXPECT_EQ(text.formatAt(5), TextFormatFlags(TextFormatFlag::DontCommit));
    EXPECT_EQ(text.stringAt(6), "天気です");
    EXPECT_EQ(text.formatAt(6), TextFormatFlags(TextFormatFlag::Underline));

    EXPECT_EQ(text.toString(), "今日 は いい 天気です");
    EXPECT_EQ(text.toStringForCommit(), "今日はいい天気です");
    EXPECT_EQ(text.cursor(), -1);
  }

  // Highlight switching from segment 0 -> 1 -> 2.
  const std::string kSegments[3] = {"今日", "は", "晴れ"};
  for (int highlighted = 0; highlighted < 3; ++highlighted) {
    mozc::commands::Preedit preedit;
    for (int i = 0; i < 3; ++i) {
      AddSegment(&preedit, kSegments[i],
                 i == highlighted
                     ? mozc::commands::Preedit_Segment::HIGHLIGHT
                     : mozc::commands::Preedit_Segment::UNDERLINE);
    }
    const Text text = BuildFloatingPreeditText(preedit);
    ASSERT_EQ(text.size(), 5);
    for (int i = 0; i < 3; ++i) {
      const int piece_idx = i * 2;
      EXPECT_EQ(text.stringAt(piece_idx), kSegments[i]);
      EXPECT_EQ(text.formatAt(piece_idx),
                TextFormatFlags(i == highlighted ? TextFormatFlag::HighLight
                                                 : TextFormatFlag::Underline));
    }
    EXPECT_EQ(text.cursor(), -1);
  }

  // NONE annotation segment maps to TextFormatFlag::NoFlag.
  {
    mozc::commands::Preedit preedit;
    AddSegment(&preedit, "変換", mozc::commands::Preedit_Segment::HIGHLIGHT);
    AddSegment(&preedit, "済み", mozc::commands::Preedit_Segment::NONE);
    const Text text = BuildFloatingPreeditText(preedit);
    ASSERT_EQ(text.size(), 3);
    EXPECT_EQ(text.formatAt(0), TextFormatFlags(TextFormatFlag::HighLight));
    EXPECT_EQ(text.formatAt(1), TextFormatFlags(TextFormatFlag::DontCommit));
    EXPECT_EQ(text.formatAt(2), TextFormatFlags(TextFormatFlag::NoFlag));
  }
}

TEST(PreeditWindowUtilTest, BuildClientPreeditTextLegacyParity) {
  mozc::commands::Preedit preedit;
  AddSegment(&preedit, "今日", mozc::commands::Preedit_Segment::HIGHLIGHT);
  AddSegment(&preedit, "\xFF\xFE", mozc::commands::Preedit_Segment::UNDERLINE);
  AddSegment(&preedit, "は", mozc::commands::Preedit_Segment::UNDERLINE);
  AddSegment(&preedit, "!", mozc::commands::Preedit_Segment::NONE);

  // Valid position: byte offset for 2 UTF-8 chars ("今日") = 6.
  {
    const Text text = BuildClientPreeditText(preedit, /*position=*/2);
    ASSERT_EQ(text.size(), 3);
    EXPECT_EQ(text.stringAt(0), "今日");
    EXPECT_EQ(text.formatAt(0), TextFormatFlags(TextFormatFlag::HighLight));
    EXPECT_EQ(text.stringAt(1), "は");
    EXPECT_EQ(text.formatAt(1), TextFormatFlags(TextFormatFlag::Underline));
    EXPECT_EQ(text.stringAt(2), "!");
    EXPECT_EQ(text.formatAt(2), TextFormatFlags(TextFormatFlag::NoFlag));
    EXPECT_EQ(text.toString(), "今日は!");
    EXPECT_EQ(text.cursor(), 6);
  }

  // Position beyond char_length yields -1 (legacy behavior).
  {
    const Text text = BuildClientPreeditText(preedit, /*position=*/10);
    EXPECT_EQ(text.toString(), "今日は!");
    EXPECT_EQ(text.cursor(), -1);
  }
}

TEST(PreeditWindowUtilTest, BuildInputPanelPreeditPlanRouting) {
  mozc::commands::Preedit preedit;
  preedit.set_cursor(2);
  AddSegment(&preedit, "あいう", mozc::commands::Preedit_Segment::UNDERLINE);
  const Text client_text = BuildClientPreeditText(preedit, /*position=*/2);
  const Text floating_text = BuildFloatingPreeditText(preedit);

  // 1. Target app (use_floating_preedit = true) with preedit & aux:
  //    preserves inline clientPreedit (auxiliary overlay mode) while showing
  //    the floating panel preedit and aux_down.
  {
    InputPanelPreeditInput input;
    input.use_floating_preedit = true;
    input.client_supports_preedit = true;
    input.cursor_at_beginning = true;  // Applies to client_preedit, not panel.
    input.client_preedit = client_text;
    input.floating_preedit = floating_text;
    input.aux_text = "1/9";

    const InputPanelPreeditPlan plan = BuildInputPanelPreeditPlan(input);
    EXPECT_EQ(plan.client_preedit.toString(), "あいう");
    EXPECT_EQ(plan.client_preedit.cursor(), 0);
    EXPECT_EQ(plan.panel_preedit.toString(), "あいう");
    EXPECT_EQ(plan.panel_preedit.cursor(), 6);
    EXPECT_TRUE(plan.aux_up.empty());
    EXPECT_EQ(plan.aux_down.toString(), "[1/9]");
  }

  // 2. Target app (use_floating_preedit = true) with preedit & no aux.
  {
    InputPanelPreeditInput input;
    input.use_floating_preedit = true;
    input.client_supports_preedit = true;
    input.client_preedit = client_text;
    input.floating_preedit = floating_text;

    const InputPanelPreeditPlan plan = BuildInputPanelPreeditPlan(input);
    EXPECT_EQ(plan.client_preedit.toString(), "あいう");
    EXPECT_EQ(plan.client_preedit.cursor(), 6);
    EXPECT_EQ(plan.panel_preedit.toString(), "あいう");
    EXPECT_TRUE(plan.aux_up.empty());
    EXPECT_TRUE(plan.aux_down.empty());
  }

  // 2b. Target app (use_floating_preedit = true) when client does NOT support
  //     inline preedit: client_preedit stays empty while panel_preedit shows.
  {
    InputPanelPreeditInput input;
    input.use_floating_preedit = true;
    input.client_supports_preedit = false;
    input.client_preedit = client_text;
    input.floating_preedit = floating_text;
    input.aux_text = "1/9";

    const InputPanelPreeditPlan plan = BuildInputPanelPreeditPlan(input);
    EXPECT_TRUE(plan.client_preedit.empty());
    EXPECT_EQ(plan.panel_preedit.toString(), "あいう");
    EXPECT_EQ(plan.panel_preedit.cursor(), 6);
    EXPECT_TRUE(plan.aux_up.empty());
    EXPECT_EQ(plan.aux_down.toString(), "[1/9]");
  }

  // 3. Commit / cancel / clear (empty preedit), both floating and non-floating.
  for (bool use_floating : {true, false}) {
    for (bool client_supports : {true, false}) {
      InputPanelPreeditInput input;
      input.use_floating_preedit = use_floating;
      input.client_supports_preedit = client_supports;

      const InputPanelPreeditPlan empty_plan =
          BuildInputPanelPreeditPlan(input);
      EXPECT_TRUE(empty_plan.client_preedit.empty());
      EXPECT_TRUE(empty_plan.panel_preedit.empty());
      EXPECT_TRUE(empty_plan.aux_up.empty());
      EXPECT_TRUE(empty_plan.aux_down.empty());

      input.aux_text = "No result";
      const InputPanelPreeditPlan aux_only_plan =
          BuildInputPanelPreeditPlan(input);
      EXPECT_TRUE(aux_only_plan.client_preedit.empty());
      EXPECT_TRUE(aux_only_plan.panel_preedit.empty());
      EXPECT_EQ(aux_only_plan.aux_up.toString(), "[No result]");
      EXPECT_TRUE(aux_only_plan.aux_down.empty());
    }
  }

  // 4. Non-target app / kOff mode with client_supports_preedit = true.
  {
    InputPanelPreeditInput input;
    input.use_floating_preedit = false;
    input.client_supports_preedit = true;
    input.cursor_at_beginning = true;
    input.client_preedit = client_text;
    input.floating_preedit = floating_text;
    input.aux_text = "1/9";

    const InputPanelPreeditPlan plan = BuildInputPanelPreeditPlan(input);
    EXPECT_EQ(plan.client_preedit.toString(), "あいう");
    EXPECT_EQ(plan.client_preedit.cursor(), 0);
    EXPECT_TRUE(plan.panel_preedit.empty());
    EXPECT_EQ(plan.aux_up.toString(), "[1/9]");
    EXPECT_TRUE(plan.aux_down.empty());
  }

  // 5. Non-target app / kOff mode with client_supports_preedit = false
  //    (legacy fallback).
  {
    InputPanelPreeditInput input;
    input.use_floating_preedit = false;
    input.client_supports_preedit = false;
    input.client_preedit = client_text;
    input.floating_preedit = floating_text;

    const InputPanelPreeditPlan no_aux_plan = BuildInputPanelPreeditPlan(input);
    EXPECT_TRUE(no_aux_plan.client_preedit.empty());
    EXPECT_EQ(no_aux_plan.panel_preedit.toString(), "あいう");
    EXPECT_TRUE(no_aux_plan.aux_up.empty());
    EXPECT_TRUE(no_aux_plan.aux_down.empty());

    input.aux_text = "1/9";
    const InputPanelPreeditPlan with_aux_plan =
        BuildInputPanelPreeditPlan(input);
    EXPECT_TRUE(with_aux_plan.client_preedit.empty());
    EXPECT_EQ(with_aux_plan.panel_preedit.toString(), "あいう [1/9]");
    EXPECT_TRUE(with_aux_plan.aux_up.empty());
    EXPECT_TRUE(with_aux_plan.aux_down.empty());
  }

  // 6. Live mode toggle mid-composition (true -> false -> true): all 4 slots
  //    remain consistent on every switch, preserving inline clientPreedit.
  {
    InputPanelPreeditInput input;
    input.client_supports_preedit = true;
    input.client_preedit = client_text;
    input.floating_preedit = floating_text;
    input.aux_text = "2/5";

    input.use_floating_preedit = true;
    const InputPanelPreeditPlan plan1 = BuildInputPanelPreeditPlan(input);
    EXPECT_EQ(plan1.client_preedit.toString(), "あいう");
    EXPECT_EQ(plan1.panel_preedit.toString(), "あいう");
    EXPECT_TRUE(plan1.aux_up.empty());
    EXPECT_EQ(plan1.aux_down.toString(), "[2/5]");

    input.use_floating_preedit = false;
    const InputPanelPreeditPlan plan2 = BuildInputPanelPreeditPlan(input);
    EXPECT_EQ(plan2.client_preedit.toString(), "あいう");
    EXPECT_TRUE(plan2.panel_preedit.empty());
    EXPECT_EQ(plan2.aux_up.toString(), "[2/5]");
    EXPECT_TRUE(plan2.aux_down.empty());

    input.use_floating_preedit = true;
    const InputPanelPreeditPlan plan3 = BuildInputPanelPreeditPlan(input);
    EXPECT_EQ(plan3.client_preedit.toString(), "あいう");
    EXPECT_EQ(plan3.panel_preedit.toString(), "あいう");
    EXPECT_TRUE(plan3.aux_up.empty());
    EXPECT_EQ(plan3.aux_down.toString(), "[2/5]");
  }

  // 7. Target app with dedicated GNOME Shell overlay active:
  //    preserves inline client_preedit, suppresses duplicate panel_preedit,
  //    aux, and panel candidates so Kimpanel does not overlap inline text.
  {
    InputPanelPreeditInput input;
    input.use_floating_preedit = true;
    input.overlay_active = true;
    input.client_supports_preedit = true;
    input.cursor_at_beginning = false;
    input.client_preedit = client_text;
    input.floating_preedit = floating_text;
    input.aux_text = "1/9";

    const InputPanelPreeditPlan plan = BuildInputPanelPreeditPlan(input);
    EXPECT_EQ(plan.client_preedit.toString(), "あいう");
    EXPECT_EQ(plan.client_preedit.cursor(), 6);
    EXPECT_TRUE(plan.panel_preedit.empty());
    EXPECT_TRUE(plan.aux_up.empty());
    EXPECT_TRUE(plan.aux_down.empty());
    EXPECT_TRUE(plan.suppress_panel_candidates);
  }
}

TEST(PreeditWindowUtilTest, BuildPreeditOverlayStateConversionAndPreConversion) {
  // Conversion mode: segments preserve exact annotations, cursor_char == -1,
  // candidates and aux_text preserved cleanly.
  {
    mozc::commands::Preedit preedit;
    preedit.set_cursor(2);
    AddSegment(&preedit, "祇園", mozc::commands::Preedit_Segment::HIGHLIGHT);
    AddSegment(&preedit, "", mozc::commands::Preedit_Segment::UNDERLINE);
    AddSegment(&preedit, "\xFF\xFE",
               mozc::commands::Preedit_Segment::UNDERLINE);
    AddSegment(&preedit, "精舎の", mozc::commands::Preedit_Segment::UNDERLINE);
    AddSegment(&preedit, "鐘の", mozc::commands::Preedit_Segment::UNDERLINE);
    AddSegment(&preedit, "声", mozc::commands::Preedit_Segment::NONE);

    std::vector<PreeditOverlayCandidate> candidates = {
        {10, "1. ", "祇園", "[地名]"},
        {11, "2. ", "義音", ""},
    };
    const PreeditOverlayState state = BuildPreeditOverlayState(
        preedit, 100, 200, 12, 24, /*relative=*/true, /*scale=*/1.25,
        candidates, /*focused_candidate_index=*/0, "1/9");
    ASSERT_EQ(state.segments.size(), 4);
    EXPECT_EQ(state.segments[0].text, "祇園");
    EXPECT_EQ(state.segments[0].annotation, kPreeditOverlayAnnotationHighlight);
    EXPECT_EQ(state.segments[1].text, "精舎の");
    EXPECT_EQ(state.segments[1].annotation, kPreeditOverlayAnnotationUnderline);
    EXPECT_EQ(state.segments[2].text, "鐘の");
    EXPECT_EQ(state.segments[2].annotation, kPreeditOverlayAnnotationUnderline);
    EXPECT_EQ(state.segments[3].text, "声");
    EXPECT_EQ(state.segments[3].annotation, kPreeditOverlayAnnotationNone);
    EXPECT_EQ(state.cursor_char, -1);
    ASSERT_EQ(state.candidates.size(), 2);
    EXPECT_EQ(state.candidates[0].id, 10);
    EXPECT_EQ(state.candidates[0].label, "1. ");
    EXPECT_EQ(state.candidates[0].value, "祇園");
    EXPECT_EQ(state.candidates[0].comment, "[地名]");
    EXPECT_EQ(state.focused_candidate_index, 0);
    EXPECT_EQ(state.aux_text, "[1/9]");
    EXPECT_EQ(state.rect_x, 100);
    EXPECT_EQ(state.rect_y, 200);
    EXPECT_EQ(state.rect_w, 12);
    EXPECT_EQ(state.rect_h, 24);
    EXPECT_TRUE(state.relative);
    EXPECT_DOUBLE_EQ(state.scale, 1.25);
  }

  // Pre-conversion mode: cursor_char clamped to UTF-8 char length, non-positive
  // scale sanitized to 1.0, out-of-range focused index sanitized to -1.
  {
    mozc::commands::Preedit preedit;
    preedit.set_cursor(99);
    AddSegment(&preedit, "あいう", mozc::commands::Preedit_Segment::UNDERLINE);
    const PreeditOverlayState state = BuildPreeditOverlayState(
        preedit, 10, 20, 0, 0, /*relative=*/false, /*scale=*/0.0, {},
        /*focused_candidate_index=*/5, "");
    ASSERT_EQ(state.segments.size(), 1);
    EXPECT_EQ(state.segments[0].text, "あいう");
    EXPECT_EQ(state.segments[0].annotation, kPreeditOverlayAnnotationUnderline);
    EXPECT_EQ(state.cursor_char, 3);
    EXPECT_DOUBLE_EQ(state.scale, 1.0);
    EXPECT_TRUE(state.candidates.empty());
    EXPECT_EQ(state.focused_candidate_index, -1);
    EXPECT_TRUE(state.aux_text.empty());
  }

  // Empty preedit produces empty segments and cursor_char == -1.
  {
    mozc::commands::Preedit preedit;
    const PreeditOverlayState state =
        BuildPreeditOverlayState(preedit, 0, 0, 0, 0, false, 1.0);
    EXPECT_TRUE(state.segments.empty());
    EXPECT_EQ(state.cursor_char, -1);
  }
}

TEST(PreeditWindowUtilTest, ShouldDeferPreeditAfterCommit) {
  EXPECT_TRUE(ShouldDeferPreeditAfterCommit(/*committed_non_empty_result=*/true,
                                            /*has_new_preedit=*/true));
  EXPECT_FALSE(
      ShouldDeferPreeditAfterCommit(/*committed_non_empty_result=*/true,
                                    /*has_new_preedit=*/false));
  EXPECT_FALSE(
      ShouldDeferPreeditAfterCommit(/*committed_non_empty_result=*/false,
                                    /*has_new_preedit=*/true));
  EXPECT_FALSE(
      ShouldDeferPreeditAfterCommit(/*committed_non_empty_result=*/false,
                                    /*has_new_preedit=*/false));
}

TEST(PreeditWindowUtilTest, ShouldKeepWaitingForPostCommitCursorRect) {
  EXPECT_TRUE(ShouldKeepWaitingForPostCommitCursorRect(
      /*waiting=*/true, /*rect_changed=*/false, /*has_new_preedit=*/true));
  EXPECT_FALSE(ShouldKeepWaitingForPostCommitCursorRect(
      /*waiting=*/true, /*rect_changed=*/true, /*has_new_preedit=*/true));
  EXPECT_FALSE(ShouldKeepWaitingForPostCommitCursorRect(
      /*waiting=*/true, /*rect_changed=*/false, /*has_new_preedit=*/false));
  EXPECT_FALSE(ShouldKeepWaitingForPostCommitCursorRect(
      /*waiting=*/false, /*rect_changed=*/false, /*has_new_preedit=*/true));
}

}  // namespace
}  // namespace fcitx
