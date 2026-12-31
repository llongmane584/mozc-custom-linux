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

#ifndef MOZC_UNIX_FCITX5_PREEDIT_WINDOW_UTIL_H_
#define MOZC_UNIX_FCITX5_PREEDIT_WINDOW_UTIL_H_

#include <fcitx/text.h>

#include <cstdint>
#include <string>
#include <vector>

#include "absl/strings/string_view.h"
#include "protocol/commands.pb.h"
#include "unix/base/preedit_window_config.h"

namespace fcitx {

class InputContext;

// Visual separator inserted between adjacent segments during conversion
// (annotated with TextFormatFlag::DontCommit so it is excluded from commit
// text).
inline constexpr absl::string_view kFloatingPreeditSegmentSeparator = " ";

// Resolves and normalizes a target program name (lowercase basename; returns
// "" if unavailable, invalid, or nullptr).
std::string ResolveTargetProgramName(absl::string_view raw_program);
std::string ResolveTargetProgramName(const InputContext* ic);

// Determines whether floating preedit rendering should be enabled.
bool ShouldUseFloatingPreedit(
    absl::string_view raw_program,
    const mozc::unix_base::PreeditWindowConfigData& config_data);
bool ShouldUseFloatingPreedit(
    absl::string_view raw_program,
    const mozc::unix_base::PreeditWindowConfig& config);
bool ShouldUseFloatingPreedit(
    const InputContext* ic,
    const mozc::unix_base::PreeditWindowConfig& config);

// Returns true if |text| contains at least one non-empty text byte (ignoring
// Texts composed solely of empty pieces).
bool HasNonEmptyPreeditText(const Text& text);

// Builds a Text for legacy inline clientPreedit rendering (compatible with
// the original MozcResponseParser::ParsePreedit behavior).
Text BuildClientPreeditText(const mozc::commands::Preedit& preedit,
                            uint32_t position);

// Builds a Text for floating InputPanel::setPreedit rendering.
Text BuildFloatingPreeditText(const mozc::commands::Preedit& preedit);

// Wire annotation constants shared with the GNOME Shell PreeditOverlay D-Bus
// service (org.mozc.CustomLinux.PreeditOverlay).
inline constexpr int32_t kPreeditOverlayAnnotationNone = 0;
inline constexpr int32_t kPreeditOverlayAnnotationUnderline = 1;
inline constexpr int32_t kPreeditOverlayAnnotationHighlight = 2;

struct PreeditOverlaySegment {
  std::string text;
  int32_t annotation = kPreeditOverlayAnnotationNone;
};

struct PreeditOverlayCandidate {
  int32_t id = -1;
  std::string label;
  std::string value;
  std::string comment;
};

struct PreeditOverlayState {
  std::vector<PreeditOverlaySegment> segments;
  // UTF-8 character index for the pre-conversion caret, or -1 during
  // conversion (when any segment is highlighted).
  int32_t cursor_char = -1;
  std::vector<PreeditOverlayCandidate> candidates;
  int32_t focused_candidate_index = -1;
  std::string aux_text;
  int32_t rect_x = 0;
  int32_t rect_y = 0;
  int32_t rect_w = 0;
  int32_t rect_h = 0;
  bool relative = false;
  double scale = 1.0;
};

// Builds structured overlay state for the dedicated floating preedit overlay
// (e.g. GNOME Shell extension via D-Bus).
PreeditOverlayState BuildPreeditOverlayState(
    const mozc::commands::Preedit& preedit, int32_t rect_x, int32_t rect_y,
    int32_t rect_w, int32_t rect_h, bool relative, double scale,
    std::vector<PreeditOverlayCandidate> candidates = {},
    int32_t focused_candidate_index = -1, absl::string_view aux_text = {});

// Input parameters for computing InputPanel text slot assignments in
// MozcState::DrawAll().
struct InputPanelPreeditInput {
  bool use_floating_preedit = false;
  // True when an external dedicated overlay (such as the GNOME Shell preedit
  // extension) is rendering the floating card, so panel_preedit should remain
  // empty to avoid duplicate plain-text Kimpanel output.
  bool overlay_active = false;
  bool client_supports_preedit = true;
  bool cursor_at_beginning = false;
  Text client_preedit;
  Text floating_preedit;
  std::string aux_text;
};

// Output plan specifying the contents of all four InputPanel text slots.
struct InputPanelPreeditPlan {
  Text client_preedit;
  Text panel_preedit;
  Text aux_up;
  Text aux_down;
  // True when the external overlay renders candidates itself, so the Fcitx5
  // InputPanel candidateList should be suppressed to prevent Kimpanel overlap.
  bool suppress_panel_candidates = false;
};

// Computes the 4-slot InputPanel routing plan as a pure function.
InputPanelPreeditPlan BuildInputPanelPreeditPlan(
    const InputPanelPreeditInput& input);

// Fallback wait duration (microseconds) for the client to report an updated
// cursor rectangle after committing text and immediately starting a new
// preedit (e.g. typing the next character without pressing Enter).
inline constexpr uint64_t kPostCommitOverlayCursorWaitUsec = 50000;

// Returns true when a single Mozc response both commits a non-empty string and
// starts a new non-empty preedit, requiring the client preedit update to be
// split after the commit so clients cleanly transition through an empty
// preedit (preedit-end -> commit -> preedit-start).
bool ShouldDeferPreeditAfterCommit(bool committed_non_empty_result,
                                   bool has_new_preedit);

// Returns true if the overlay should remain deferred while waiting for the
// client's post-commit cursor rectangle update.
bool ShouldKeepWaitingForPostCommitCursorRect(bool waiting, bool rect_changed,
                                              bool has_new_preedit);

}  // namespace fcitx

#endif  // MOZC_UNIX_FCITX5_PREEDIT_WINDOW_UTIL_H_
