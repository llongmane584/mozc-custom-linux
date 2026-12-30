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

#include "win32/tip/tip_preedit_window_util.h"

#include <windows.h>

#include <cctype>
#include <optional>
#include <string>

#include "absl/strings/string_view.h"
#include "protocol/commands.pb.h"
#include "protocol/renderer_command.pb.h"
#include "testing/gunit.h"
#include "win32/base/preedit_window_config.h"

namespace mozc {
namespace win32 {
namespace tsf {
namespace {

using ::mozc::commands::Output;
using ::mozc::commands::Preedit;
using ::mozc::commands::RendererCommand;

class InMemoryPreeditWindowConfigStorage final
    : public PreeditWindowConfigStorage {
 public:
  std::optional<std::string> Read() const override {
    ++read_count_;
    return content_;
  }

  bool Write(absl::string_view content) override {
    content_ = std::string(content);
    return true;
  }

  void SetContent(absl::string_view content) {
    content_ = std::string(content);
  }

  int read_count() const { return read_count_; }

 private:
  std::optional<std::string> content_;
  mutable int read_count_ = 0;
};

RendererCommand MakeCommandWithPreedit(absl::string_view value) {
  RendererCommand command;
  command.set_type(RendererCommand::UPDATE);
  command.set_visible(false);
  Preedit* preedit = command.mutable_output()->mutable_preedit();
  preedit->set_cursor(static_cast<uint32_t>(value.size()));
  Preedit::Segment* segment = preedit->add_segment();
  segment->set_annotation(Preedit::Segment::UNDERLINE);
  segment->set_value(std::string(value));
  segment->set_value_length(static_cast<uint32_t>(value.size()));
  return command;
}

TEST(TipPreeditWindowUtilTest, GetCurrentProcessExecutableName) {
  const std::string name =
      TipPreeditWindowUtil::GetCurrentProcessExecutableName();
  ASSERT_FALSE(name.empty());
  EXPECT_EQ(name.find('\\'), std::string::npos);
  EXPECT_EQ(name.find('/'), std::string::npos);
  for (const unsigned char ch : name) {
    EXPECT_EQ(ch, static_cast<unsigned char>(std::tolower(ch)));
  }
  EXPECT_EQ(TipPreeditWindowUtil::ResolveTargetProcessName(nullptr), name);
  EXPECT_TRUE(
      TipPreeditWindowUtil::GetWindowProcessExecutableName(nullptr).empty());
}

TEST(TipPreeditWindowUtilTest, HasNonEmptyPreedit) {
  Output output;
  EXPECT_FALSE(TipPreeditWindowUtil::HasNonEmptyPreedit(output));

  Preedit* preedit = output.mutable_preedit();
  EXPECT_FALSE(TipPreeditWindowUtil::HasNonEmptyPreedit(output));

  Preedit::Segment* empty_segment = preedit->add_segment();
  empty_segment->set_value("");
  EXPECT_FALSE(TipPreeditWindowUtil::HasNonEmptyPreedit(output));

  Preedit::Segment* non_empty_segment = preedit->add_segment();
  non_empty_segment->set_value("日本語");
  EXPECT_TRUE(TipPreeditWindowUtil::HasNonEmptyPreedit(output));
}

TEST(TipPreeditWindowUtilTest, AutoModeTargetAndNonTargetProcesses) {
  InMemoryPreeditWindowConfigStorage storage;
  PreeditWindowConfig config(&storage);
  const PreeditWindowDecisionContext active_ctx;

  // Built-in default target (case-insensitive & full path).
  RendererCommand wt_cmd = MakeCommandWithPreedit("にほんご");
  EXPECT_TRUE(TipPreeditWindowUtil::ApplyPreeditWindowVisibility(
      "C:\\Program Files\\WindowsApps\\WindowsTerminal.exe", config, active_ctx,
      &wt_cmd));
  EXPECT_TRUE(wt_cmd.show_preedit_window());
  EXPECT_TRUE(wt_cmd.visible());

  // Non-target application stays hidden in kAuto mode.
  RendererCommand notepad_cmd = MakeCommandWithPreedit("にほんご");
  EXPECT_FALSE(TipPreeditWindowUtil::ApplyPreeditWindowVisibility(
      "notepad.exe", config, active_ctx, &notepad_cmd));
  EXPECT_FALSE(notepad_cmd.show_preedit_window());
  EXPECT_FALSE(notepad_cmd.visible());

  // Additional process enables floating preedit in kAuto mode.
  storage.SetContent("mode=auto\nadditional=notepad.exe\n");
  RendererCommand added_cmd = MakeCommandWithPreedit("にほんご");
  EXPECT_TRUE(TipPreeditWindowUtil::ApplyPreeditWindowVisibility(
      "NOTEPAD.EXE", config, active_ctx, &added_cmd));
  EXPECT_TRUE(added_cmd.show_preedit_window());
  EXPECT_TRUE(added_cmd.visible());

  // Excluded process disables floating preedit even for built-in defaults.
  storage.SetContent("mode=auto\nexcluded=windowsterminal.exe\n");
  RendererCommand excluded_cmd = MakeCommandWithPreedit("にほんご");
  EXPECT_FALSE(TipPreeditWindowUtil::ApplyPreeditWindowVisibility(
      "WindowsTerminal.exe", config, active_ctx, &excluded_cmd));
  EXPECT_FALSE(excluded_cmd.show_preedit_window());
  EXPECT_FALSE(excluded_cmd.visible());
}

TEST(TipPreeditWindowUtilTest, ModeAlwaysAndOff) {
  InMemoryPreeditWindowConfigStorage storage;
  PreeditWindowConfig config(&storage);
  const PreeditWindowDecisionContext active_ctx;

  // Always mode enables floating preedit even for non-target or empty process.
  storage.SetContent("mode=always\n");
  RendererCommand always_cmd = MakeCommandWithPreedit("あ");
  EXPECT_TRUE(TipPreeditWindowUtil::ApplyPreeditWindowVisibility(
      "notepad.exe", config, active_ctx, &always_cmd));
  EXPECT_TRUE(always_cmd.show_preedit_window());
  EXPECT_TRUE(always_cmd.visible());

  RendererCommand always_empty_proc = MakeCommandWithPreedit("あ");
  EXPECT_TRUE(TipPreeditWindowUtil::ApplyPreeditWindowVisibility(
      "", config, active_ctx, &always_empty_proc));
  EXPECT_TRUE(always_empty_proc.show_preedit_window());
  EXPECT_TRUE(always_empty_proc.visible());

  // Off mode disables floating preedit even for built-in defaults.
  storage.SetContent("mode=off\n");
  RendererCommand off_cmd = MakeCommandWithPreedit("あ");
  EXPECT_FALSE(TipPreeditWindowUtil::ApplyPreeditWindowVisibility(
      "WindowsTerminal.exe", config, active_ctx, &off_cmd));
  EXPECT_FALSE(off_cmd.show_preedit_window());
  EXPECT_FALSE(off_cmd.visible());
}

TEST(TipPreeditWindowUtilTest, NoPreeditHidesAndSkipsConfigRead) {
  InMemoryPreeditWindowConfigStorage storage;
  storage.SetContent("mode=always\n");
  PreeditWindowConfig config(&storage);
  const PreeditWindowDecisionContext active_ctx;

  // Committed / canceled state: no preedit in output.
  RendererCommand command;
  command.set_type(RendererCommand::UPDATE);
  command.set_visible(false);
  command.set_show_preedit_window(true);

  EXPECT_FALSE(TipPreeditWindowUtil::ApplyPreeditWindowVisibility(
      "WindowsTerminal.exe", config, active_ctx, &command));
  EXPECT_FALSE(command.show_preedit_window());
  EXPECT_FALSE(command.visible());
  EXPECT_EQ(storage.read_count(), 0);
}

TEST(TipPreeditWindowUtilTest, PreservesCandidateAndIndicatorVisibility) {
  InMemoryPreeditWindowConfigStorage storage;
  storage.SetContent("mode=off\n");
  PreeditWindowConfig config(&storage);
  const PreeditWindowDecisionContext active_ctx;

  // Candidate window is already visible; disabling floating preedit must not
  // clear command.visible().
  RendererCommand candidate_cmd = MakeCommandWithPreedit("変換");
  candidate_cmd.set_visible(true);
  EXPECT_FALSE(TipPreeditWindowUtil::ApplyPreeditWindowVisibility(
      "WindowsTerminal.exe", config, active_ctx, &candidate_cmd));
  EXPECT_FALSE(candidate_cmd.show_preedit_window());
  EXPECT_TRUE(candidate_cmd.visible());

  // Mode indicator visible while IME is closed: keep visible(true) for the
  // indicator while keeping show_preedit_window(false).
  storage.SetContent("mode=always\n");
  PreeditWindowDecisionContext ime_closed_ctx;
  ime_closed_ctx.is_ime_open = false;
  RendererCommand indicator_cmd;
  indicator_cmd.set_type(RendererCommand::UPDATE);
  indicator_cmd.set_visible(true);
  EXPECT_FALSE(TipPreeditWindowUtil::ApplyPreeditWindowVisibility(
      "WindowsTerminal.exe", config, ime_closed_ctx, &indicator_cmd));
  EXPECT_FALSE(indicator_cmd.show_preedit_window());
  EXPECT_TRUE(indicator_cmd.visible());
}

TEST(TipPreeditWindowUtilTest, FocusLossAndDisabledImeHideFloatingPreedit) {
  InMemoryPreeditWindowConfigStorage storage;
  storage.SetContent("mode=always\n");
  PreeditWindowConfig config(&storage);

  // Thread focus lost forces both visible and show_preedit_window to false.
  PreeditWindowDecisionContext unfocused_ctx;
  unfocused_ctx.has_thread_focus = false;
  RendererCommand unfocused_cmd = MakeCommandWithPreedit("にほんご");
  unfocused_cmd.set_visible(true);
  unfocused_cmd.set_show_preedit_window(true);
  EXPECT_FALSE(TipPreeditWindowUtil::ApplyPreeditWindowVisibility(
      "WindowsTerminal.exe", config, unfocused_ctx, &unfocused_cmd));
  EXPECT_FALSE(unfocused_cmd.show_preedit_window());
  EXPECT_FALSE(unfocused_cmd.visible());

  // Disabled context suppresses floating preedit.
  PreeditWindowDecisionContext disabled_ctx;
  disabled_ctx.is_disabled_context = true;
  RendererCommand disabled_cmd = MakeCommandWithPreedit("にほんご");
  EXPECT_FALSE(TipPreeditWindowUtil::ApplyPreeditWindowVisibility(
      "WindowsTerminal.exe", config, disabled_ctx, &disabled_cmd));
  EXPECT_FALSE(disabled_cmd.show_preedit_window());
  EXPECT_FALSE(disabled_cmd.visible());

  // Closed IME suppresses floating preedit even if stale preedit remains.
  PreeditWindowDecisionContext closed_ctx;
  closed_ctx.is_ime_open = false;
  RendererCommand closed_cmd = MakeCommandWithPreedit("にほんご");
  EXPECT_FALSE(TipPreeditWindowUtil::ApplyPreeditWindowVisibility(
      "WindowsTerminal.exe", config, closed_ctx, &closed_cmd));
  EXPECT_FALSE(closed_cmd.show_preedit_window());
  EXPECT_FALSE(closed_cmd.visible());

  // Null command is handled safely.
  EXPECT_FALSE(TipPreeditWindowUtil::ApplyPreeditWindowVisibility(
      "WindowsTerminal.exe", config, PreeditWindowDecisionContext{}, nullptr));
}

TEST(TipPreeditWindowUtilTest, ShouldSendRendererCommandWithNoLayout) {
  RendererCommand hidden_cmd;
  hidden_cmd.set_visible(false);
  hidden_cmd.set_show_preedit_window(false);
  EXPECT_TRUE(
      TipPreeditWindowUtil::ShouldSendRendererCommand(hidden_cmd, false));
  EXPECT_TRUE(
      TipPreeditWindowUtil::ShouldSendRendererCommand(hidden_cmd, true));

  // Normal candidate window without floating preedit: skip on TF_E_NOLAYOUT
  // (existing behavior preserved).
  RendererCommand normal_visible_cmd;
  normal_visible_cmd.set_visible(true);
  normal_visible_cmd.set_show_preedit_window(false);
  EXPECT_TRUE(TipPreeditWindowUtil::ShouldSendRendererCommand(
      normal_visible_cmd, false));
  EXPECT_FALSE(TipPreeditWindowUtil::ShouldSendRendererCommand(
      normal_visible_cmd, true));

  // Floating preedit enabled: send even on TF_E_NOLAYOUT so renderer fallback
  // layout (target_window_handle / foreground window) can display it.
  RendererCommand floating_cmd;
  floating_cmd.set_visible(true);
  floating_cmd.set_show_preedit_window(true);
  EXPECT_TRUE(
      TipPreeditWindowUtil::ShouldSendRendererCommand(floating_cmd, false));
  EXPECT_TRUE(
      TipPreeditWindowUtil::ShouldSendRendererCommand(floating_cmd, true));
}

}  // namespace
}  // namespace tsf
}  // namespace win32
}  // namespace mozc
