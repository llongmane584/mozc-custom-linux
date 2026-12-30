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

#include <wil/resource.h>
#include <windows.h>

#include <algorithm>
#include <cstddef>
#include <string>
#include <string_view>

#include "absl/strings/string_view.h"
#include "protocol/commands.pb.h"
#include "protocol/renderer_command.pb.h"
#include "win32/base/preedit_window_config.h"

namespace mozc {
namespace win32 {
namespace tsf {
namespace {

constexpr size_t kMaxExecutablePathLength = 32768;

}  // namespace

std::string TipPreeditWindowUtil::GetCurrentProcessExecutableName() {
  std::wstring buffer(MAX_PATH, L'\0');
  while (buffer.size() <= kMaxExecutablePathLength) {
    const DWORD copied = ::GetModuleFileNameW(
        nullptr, buffer.data(), static_cast<DWORD>(buffer.size()));
    if (copied == 0) {
      return "";
    }
    if (copied < buffer.size()) {
      return NormalizeProcessName(std::wstring_view(buffer.data(), copied));
    }
    if (buffer.size() >= kMaxExecutablePathLength) {
      break;
    }
    buffer.resize(std::min(buffer.size() * 2, kMaxExecutablePathLength));
  }
  return "";
}

std::string TipPreeditWindowUtil::GetWindowProcessExecutableName(
    HWND window_handle) {
  if (window_handle == nullptr) {
    return "";
  }

  DWORD process_id = 0;
  ::GetWindowThreadProcessId(window_handle, &process_id);
  if (process_id == 0) {
    return "";
  }
  if (process_id == ::GetCurrentProcessId()) {
    return GetCurrentProcessExecutableName();
  }

  wil::unique_handle process(
      ::OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, process_id));
  if (!process) {
    return "";
  }

  std::wstring buffer(MAX_PATH, L'\0');
  while (buffer.size() <= kMaxExecutablePathLength) {
    DWORD size = static_cast<DWORD>(buffer.size());
    if (::QueryFullProcessImageNameW(process.get(), 0, buffer.data(), &size)) {
      return NormalizeProcessName(std::wstring_view(buffer.data(), size));
    }
    if (::GetLastError() != ERROR_INSUFFICIENT_BUFFER ||
        buffer.size() >= kMaxExecutablePathLength) {
      return "";
    }
    buffer.resize(std::min(buffer.size() * 2, kMaxExecutablePathLength));
  }
  return "";
}

std::string TipPreeditWindowUtil::ResolveTargetProcessName(
    HWND target_window_handle) {
  std::string process_name = GetCurrentProcessExecutableName();
  if (!process_name.empty()) {
    return process_name;
  }
  return GetWindowProcessExecutableName(target_window_handle);
}

bool TipPreeditWindowUtil::HasNonEmptyPreedit(const commands::Output& output) {
  if (!output.has_preedit() || output.preedit().segment_size() <= 0) {
    return false;
  }
  for (const commands::Preedit::Segment& segment : output.preedit().segment()) {
    if (!segment.value().empty()) {
      return true;
    }
  }
  return false;
}

bool TipPreeditWindowUtil::ApplyPreeditWindowVisibility(
    absl::string_view process_name, const PreeditWindowConfig& config,
    const PreeditWindowDecisionContext& decision_context,
    commands::RendererCommand* command) {
  if (command == nullptr) {
    return false;
  }

  if (!decision_context.has_thread_focus) {
    command->set_visible(false);
    command->set_show_preedit_window(false);
    return false;
  }

  const bool show_preedit = !decision_context.is_disabled_context &&
                            decision_context.is_ime_open &&
                            HasNonEmptyPreedit(command->output()) &&
                            config.ShouldShowForProcess(process_name);
  command->set_show_preedit_window(show_preedit);
  if (show_preedit) {
    command->set_visible(true);
  }
  return show_preedit;
}

bool TipPreeditWindowUtil::ShouldSendRendererCommand(
    const commands::RendererCommand& command, bool no_layout) {
  return !no_layout || !command.visible() || command.show_preedit_window();
}

}  // namespace tsf
}  // namespace win32
}  // namespace mozc
