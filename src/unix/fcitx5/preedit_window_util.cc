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
#include <fcitx-utils/utf8.h>
#include <fcitx/inputcontext.h>
#include <fcitx/text.h>

#include <algorithm>
#include <cstddef>
#include <cstdint>
#include <string>
#include <vector>

#include "absl/strings/str_cat.h"
#include "absl/strings/string_view.h"
#include "protocol/commands.pb.h"
#include "unix/base/preedit_window_config.h"

namespace fcitx {
namespace {

TextFormatFlags FormatFlagForAnnotation(
    mozc::commands::Preedit_Segment::Annotation annotation) {
  switch (annotation) {
    case mozc::commands::Preedit_Segment::NONE:
      return TextFormatFlag::NoFlag;
    case mozc::commands::Preedit_Segment::UNDERLINE:
      return TextFormatFlag::Underline;
    case mozc::commands::Preedit_Segment::HIGHLIGHT:
      return TextFormatFlag::HighLight;
  }
  return TextFormatFlag::NoFlag;
}

}  // namespace

std::string ResolveTargetProgramName(absl::string_view raw_program) {
  return mozc::unix_base::NormalizeProgramName(raw_program);
}

std::string ResolveTargetProgramName(const InputContext* ic) {
  if (ic == nullptr) {
    return std::string();
  }
  return ResolveTargetProgramName(ic->program());
}

bool ShouldUseFloatingPreedit(
    absl::string_view raw_program,
    const mozc::unix_base::PreeditWindowConfigData& config_data) {
  return mozc::unix_base::ShouldShowPreeditWindow(
      ResolveTargetProgramName(raw_program), config_data);
}

bool ShouldUseFloatingPreedit(
    absl::string_view raw_program,
    const mozc::unix_base::PreeditWindowConfig& config) {
  return config.ShouldShowForProgram(ResolveTargetProgramName(raw_program));
}

bool ShouldUseFloatingPreedit(
    const InputContext* ic,
    const mozc::unix_base::PreeditWindowConfig& config) {
  return ShouldUseFloatingPreedit(ResolveTargetProgramName(ic), config);
}

bool HasNonEmptyPreeditText(const Text& text) {
  return !text.empty() && text.textLength() > 0;
}

Text BuildClientPreeditText(const mozc::commands::Preedit& preedit,
                            uint32_t position) {
  Text preedit_text;
  std::string concatenated;

  for (int i = 0; i < preedit.segment_size(); ++i) {
    const mozc::commands::Preedit_Segment& segment = preedit.segment(i);
    const std::string& str = segment.value();
    if (!utf8::validate(str)) {
      continue;
    }
    concatenated += str;
    preedit_text.append(str, FormatFlagForAnnotation(segment.annotation()));
  }

  int cursor = -1;
  const size_t char_length =
      concatenated.empty() ? 0 : utf8::length(concatenated);
  if (position == 0) {
    cursor = 0;
  } else if (char_length >= position) {
    cursor = static_cast<int>(
        utf8::ncharByteLength(concatenated.begin(), position));
  }
  preedit_text.setCursor(cursor);
  return preedit_text;
}

Text BuildFloatingPreeditText(const mozc::commands::Preedit& preedit) {
  struct ValidSegment {
    const std::string* value;
    TextFormatFlags format;
  };

  std::vector<ValidSegment> valid_segments;
  valid_segments.reserve(preedit.segment_size());
  bool has_highlight = false;

  for (int i = 0; i < preedit.segment_size(); ++i) {
    const mozc::commands::Preedit_Segment& segment = preedit.segment(i);
    const std::string& str = segment.value();
    if (str.empty() || !utf8::validate(str)) {
      continue;
    }
    if (segment.annotation() == mozc::commands::Preedit_Segment::HIGHLIGHT) {
      has_highlight = true;
    }
    valid_segments.push_back(
        ValidSegment{&str, FormatFlagForAnnotation(segment.annotation())});
  }

  Text floating_text;
  if (valid_segments.empty()) {
    return floating_text;
  }

  const bool insert_separator = has_highlight && valid_segments.size() >= 2;
  std::string concatenated;
  for (size_t i = 0; i < valid_segments.size(); ++i) {
    if (insert_separator && i > 0) {
      floating_text.append(std::string(kFloatingPreeditSegmentSeparator),
                           TextFormatFlag::DontCommit);
    }
    floating_text.append(*valid_segments[i].value, valid_segments[i].format);
    if (!has_highlight) {
      concatenated += *valid_segments[i].value;
    }
  }

  if (has_highlight) {
    floating_text.setCursor(-1);
  } else {
    const size_t char_length = utf8::length(concatenated);
    const size_t clamped_cursor =
        std::min<size_t>(preedit.cursor(), char_length);
    const int byte_offset =
        clamped_cursor == 0
            ? 0
            : static_cast<int>(
                  utf8::ncharByteLength(concatenated.begin(), clamped_cursor));
    floating_text.setCursor(byte_offset);
  }

  return floating_text;
}

InputPanelPreeditPlan BuildInputPanelPreeditPlan(
    const InputPanelPreeditInput& input) {
  InputPanelPreeditPlan plan;
  std::string formatted_aux;
  if (!input.aux_text.empty()) {
    formatted_aux = absl::StrCat("[", input.aux_text, "]");
  }

  if (input.use_floating_preedit) {
    if (HasNonEmptyPreeditText(input.floating_preedit)) {
      plan.panel_preedit = input.floating_preedit;
      if (!formatted_aux.empty()) {
        plan.aux_down = Text(formatted_aux);
      }
    } else if (!formatted_aux.empty()) {
      plan.aux_up = Text(formatted_aux);
    }
    return plan;
  }

  if (input.client_supports_preedit) {
    if (HasNonEmptyPreeditText(input.client_preedit)) {
      plan.client_preedit = input.client_preedit;
      if (input.cursor_at_beginning) {
        plan.client_preedit.setCursor(0);
      }
    }
    if (!formatted_aux.empty()) {
      plan.aux_up = Text(formatted_aux);
    }
    return plan;
  }

  if (HasNonEmptyPreeditText(input.client_preedit)) {
    plan.panel_preedit = input.client_preedit;
    if (!formatted_aux.empty()) {
      plan.panel_preedit.append(absl::StrCat(" ", formatted_aux));
    }
  } else if (!formatted_aux.empty()) {
    plan.aux_up = Text(formatted_aux);
  }
  return plan;
}

}  // namespace fcitx
