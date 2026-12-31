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

// Input parameters for computing InputPanel text slot assignments in
// MozcState::DrawAll().
struct InputPanelPreeditInput {
  bool use_floating_preedit = false;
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
};

// Computes the 4-slot InputPanel routing plan as a pure function.
InputPanelPreeditPlan BuildInputPanelPreeditPlan(
    const InputPanelPreeditInput& input);

}  // namespace fcitx

#endif  // MOZC_UNIX_FCITX5_PREEDIT_WINDOW_UTIL_H_
