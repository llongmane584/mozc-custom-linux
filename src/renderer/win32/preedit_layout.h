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

#ifndef MOZC_RENDERER_WIN32_PREEDIT_LAYOUT_H_
#define MOZC_RENDERER_WIN32_PREEDIT_LAYOUT_H_

#include <cstdint>
#include <string>
#include <vector>

#include "absl/functional/function_ref.h"
#include "absl/strings/string_view.h"
#include "base/coordinates.h"
#include "protocol/commands.pb.h"

namespace mozc {
namespace renderer {
namespace win32 {

// DPI-scaled pixel metrics for the floating preedit window.
struct PreeditLayoutMetrics {
  int horizontal_padding = 10;
  int vertical_padding = 6;
  int segment_gap = 4;
  int highlight_pad_x = 3;
  int highlight_pad_y = 2;
  int underline_gap = 3;
  int thick_underline_height = 3;
  int thin_underline_height = 2;
  int caret_width = 2;
  int min_window_width = 28;
  int max_window_width = 720;
  int border_width = 1;
};

// Calculated layout for a single preedit segment.
struct PreeditSegmentLayout {
  std::string text;
  // Horizontal offset in content coordinates (before horizontal_padding and
  // scroll_offset_x).
  int content_x = 0;
  // Window-space rectangles (after horizontal_padding and scroll_offset_x).
  Rect text_rect;
  Rect highlight_rect;
  Rect underline_rect;
  commands::Preedit::Segment::Annotation annotation =
      commands::Preedit::Segment::NONE;
};

// Complete layout calculation result for PreeditWindow rendering.
struct PreeditLayoutResult {
  PreeditLayoutMetrics metrics;
  Size window_size;
  Rect clip_rect;
  int content_width = 0;
  int text_height = 0;
  int scroll_offset_x = 0;
  int caret_content_x = 0;
  Rect caret_rect;
  bool has_highlight = false;
  bool show_caret = false;
  std::vector<PreeditSegmentLayout> segments;
};

using PreeditTextMeasurer = absl::FunctionRef<Size(absl::string_view)>;

// Computes DPI-scaled metrics from |dpi| (96 DPI = 1.0x).
// If |dpi| is 0, falls back to 96 DPI.
PreeditLayoutMetrics ComputePreeditLayoutMetrics(uint32_t dpi);

// Computes segment rectangles, underline rectangles, pre-conversion caret
// position, horizontal scroll offset, and total window size for |preedit|.
PreeditLayoutResult ComputePreeditLayout(const commands::Preedit& preedit,
                                         PreeditTextMeasurer measure_text,
                                         uint32_t dpi);

}  // namespace win32
}  // namespace renderer
}  // namespace mozc

#endif  // MOZC_RENDERER_WIN32_PREEDIT_LAYOUT_H_
