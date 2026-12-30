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

#ifndef MOZC_WIN32_TIP_TIP_PREEDIT_WINDOW_UTIL_H_
#define MOZC_WIN32_TIP_TIP_PREEDIT_WINDOW_UTIL_H_

#include <windows.h>

#include <string>

#include "absl/strings/string_view.h"
#include "protocol/commands.pb.h"
#include "protocol/renderer_command.pb.h"
#include "win32/base/preedit_window_config.h"

namespace mozc {
namespace win32 {
namespace tsf {

struct PreeditWindowDecisionContext {
  bool has_thread_focus = true;
  bool is_disabled_context = false;
  bool is_ime_open = true;
};

class TipPreeditWindowUtil {
 public:
  TipPreeditWindowUtil() = delete;
  TipPreeditWindowUtil(const TipPreeditWindowUtil&) = delete;
  TipPreeditWindowUtil& operator=(const TipPreeditWindowUtil&) = delete;

  // Returns the normalized lowercase executable filename of the current
  // process (e.g. "windowsterminal.exe"), or empty string on failure.
  // Preferred in TSF TIP because the DLL is loaded in-process inside the
  // client application and does not require cross-process permissions.
  static std::string GetCurrentProcessExecutableName();

  // Returns the normalized lowercase executable filename of the process that
  // owns |window_handle|, or empty string if unavailable or inaccessible.
  static std::string GetWindowProcessExecutableName(HWND window_handle);

  // Resolves the target application's normalized executable filename,
  // prioritizing the current process and falling back to |target_window_handle|
  // only when the current process filename cannot be determined.
  static std::string ResolveTargetProcessName(HWND target_window_handle);

  // Returns true if |output| contains a preedit with at least one non-empty
  // segment.
  static bool HasNonEmptyPreedit(const commands::Output& output);

  // Updates |command->show_preedit_window| (and |command->visible| when
  // showing the floating preedit window or when thread focus is lost) based on
  // |process_name|, |config|, |decision_context|, and |command->output()|.
  // Returns true if floating preedit window display was enabled on |command|.
  static bool ApplyPreeditWindowVisibility(
      absl::string_view process_name, const PreeditWindowConfig& config,
      const PreeditWindowDecisionContext& decision_context,
      commands::RendererCommand* command);

  // Returns whether |command| should be sent to mozc_renderer given whether
  // TSF layout retrieval returned TF_E_NOLAYOUT (|no_layout|).
  // When floating preedit display is requested, sends the command even if
  // |no_layout| is true so the renderer can fall back to target window /
  // foreground window positioning.
  static bool ShouldSendRendererCommand(
      const commands::RendererCommand& command, bool no_layout);
};

}  // namespace tsf
}  // namespace win32
}  // namespace mozc

#endif  // MOZC_WIN32_TIP_TIP_PREEDIT_WINDOW_UTIL_H_
