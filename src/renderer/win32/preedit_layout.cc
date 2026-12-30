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

#include "renderer/win32/preedit_layout.h"

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <vector>

#include "absl/strings/string_view.h"
#include "base/coordinates.h"
#include "base/util.h"
#include "protocol/commands.pb.h"

namespace mozc {
namespace renderer {
namespace win32 {
namespace {

constexpr uint32_t kDefaultDpi = 96;
constexpr double kBaseHorizontalPadding = 10.0;
constexpr double kBaseVerticalPadding = 6.0;
constexpr double kBaseSegmentGap = 4.0;
constexpr double kBaseHighlightPadX = 3.0;
constexpr double kBaseHighlightPadY = 2.0;
constexpr double kBaseUnderlineGap = 3.0;
constexpr double kBaseThickUnderlineHeight = 3.0;
constexpr double kBaseThinUnderlineHeight = 1.5;
constexpr double kBaseCaretWidth = 1.5;
constexpr double kBaseMinWindowWidth = 28.0;
constexpr double kBaseMaxWindowWidth = 720.0;
constexpr double kBaseBorderWidth = 1.0;

int ScalePx(double base_px, double scale, int min_px) {
  return std::max(min_px, static_cast<int>(std::lround(base_px * scale)));
}

}  // namespace

PreeditLayoutMetrics ComputePreeditLayoutMetrics(uint32_t dpi) {
  const uint32_t effective_dpi = dpi == 0 ? kDefaultDpi : dpi;
  const double scale =
      static_cast<double>(effective_dpi) / static_cast<double>(kDefaultDpi);

  PreeditLayoutMetrics metrics;
  metrics.horizontal_padding = ScalePx(kBaseHorizontalPadding, scale, 1);
  metrics.vertical_padding = ScalePx(kBaseVerticalPadding, scale, 1);
  metrics.segment_gap = ScalePx(kBaseSegmentGap, scale, 1);
  metrics.highlight_pad_x = ScalePx(kBaseHighlightPadX, scale, 1);
  metrics.highlight_pad_y = ScalePx(kBaseHighlightPadY, scale, 1);
  metrics.underline_gap = ScalePx(kBaseUnderlineGap, scale, 1);
  metrics.thick_underline_height = ScalePx(kBaseThickUnderlineHeight, scale, 2);
  metrics.thin_underline_height = ScalePx(kBaseThinUnderlineHeight, scale, 1);
  metrics.caret_width = ScalePx(kBaseCaretWidth, scale, 1);
  metrics.min_window_width = ScalePx(kBaseMinWindowWidth, scale, 1);
  metrics.max_window_width =
      std::max(metrics.min_window_width, ScalePx(kBaseMaxWindowWidth, scale, 1));
  metrics.border_width = ScalePx(kBaseBorderWidth, scale, 1);
  return metrics;
}

PreeditLayoutResult ComputePreeditLayout(const commands::Preedit& preedit,
                                         PreeditTextMeasurer measure_text,
                                         uint32_t dpi) {
  PreeditLayoutResult result;
  result.metrics = ComputePreeditLayoutMetrics(dpi);
  const PreeditLayoutMetrics& m = result.metrics;

  const int segment_count = preedit.segment_size();
  const int gap = segment_count > 1 ? m.segment_gap : 0;

  const size_t cursor_chars = preedit.cursor();
  size_t consumed_chars = 0;
  bool caret_resolved = false;

  int current_x = 0;
  double highlight_center_x = 0.0;

  struct RawSegment {
    std::string text;
    int content_x = 0;
    int width = 0;
    int height = 0;
    commands::Preedit::Segment::Annotation annotation =
        commands::Preedit::Segment::NONE;
  };
  std::vector<RawSegment> raw_segments;
  raw_segments.reserve(segment_count);

  for (int i = 0; i < segment_count; ++i) {
    const commands::Preedit::Segment& seg = preedit.segment(i);
    const Size measured = measure_text(seg.value());
    const int seg_width = std::max(0, measured.width);
    const int seg_height = std::max(0, measured.height);

    RawSegment raw;
    raw.text = seg.value();
    raw.content_x = current_x;
    raw.width = seg_width;
    raw.height = seg_height;
    raw.annotation = seg.annotation();
    raw_segments.push_back(std::move(raw));

    result.text_height = std::max(result.text_height, seg_height);

    if (seg.annotation() == commands::Preedit::Segment::HIGHLIGHT) {
      result.has_highlight = true;
      highlight_center_x =
          static_cast<double>(current_x) + static_cast<double>(seg_width) * 0.5;
    }

    const size_t seg_chars = Util::CharsLen(seg.value());
    if (!caret_resolved && cursor_chars <= consumed_chars + seg_chars) {
      const size_t local_chars = cursor_chars - consumed_chars;
      const absl::string_view prefix =
          Util::Utf8SubString(seg.value(), 0, local_chars);
      const int prefix_width =
          prefix.empty() ? 0 : std::max(0, measure_text(prefix).width);
      result.caret_content_x = current_x + prefix_width;
      caret_resolved = true;
    }
    consumed_chars += seg_chars;

    current_x += seg_width;
    if (i + 1 < segment_count) {
      current_x += gap;
    }
  }

  result.content_width = current_x;
  if (!caret_resolved) {
    result.caret_content_x = result.content_width;
  }
  if (result.text_height <= 0) {
    result.text_height = std::max(1, measure_text("あ").height);
  }

  const int raw_width = result.content_width + m.horizontal_padding * 2;
  const int final_width =
      std::clamp(raw_width, m.min_window_width, m.max_window_width);
  const int final_height = result.text_height + m.vertical_padding * 2 +
                           m.underline_gap + m.thick_underline_height;
  result.window_size = Size(final_width, final_height);

  const int visible_content_width =
      std::max(1, final_width - m.horizontal_padding * 2);
  if (result.content_width > visible_content_width) {
    const double focus_x = result.has_highlight
                               ? highlight_center_x
                               : static_cast<double>(result.caret_content_x);
    const double max_scroll =
        static_cast<double>(result.content_width - visible_content_width);
    const double raw_scroll = focus_x - visible_content_width * 0.5;
    result.scroll_offset_x = static_cast<int>(
        std::lround(std::clamp(raw_scroll, 0.0, max_scroll)));
  }

  const int clip_inset =
      std::max(m.border_width + 1, m.horizontal_padding - m.highlight_pad_x);
  const int clip_width = std::max(0, final_width - clip_inset * 2);
  const int clip_height = std::max(0, final_height - m.border_width * 2);
  result.clip_rect = Rect(clip_inset, m.border_width, clip_width, clip_height);

  const int origin_x = m.horizontal_padding - result.scroll_offset_x;
  const int text_y = m.vertical_padding;
  const int underline_top_y = text_y + result.text_height + m.underline_gap;

  result.segments.reserve(raw_segments.size());
  for (auto& raw : raw_segments) {
    const int seg_x = origin_x + raw.content_x;
    PreeditSegmentLayout seg_layout;
    seg_layout.text = std::move(raw.text);
    seg_layout.content_x = raw.content_x;
    seg_layout.text_rect = Rect(seg_x, text_y, raw.width, result.text_height);
    seg_layout.annotation = raw.annotation;

    if (raw.annotation == commands::Preedit::Segment::HIGHLIGHT) {
      seg_layout.highlight_rect =
          Rect(seg_x - m.highlight_pad_x, text_y - m.highlight_pad_y,
               raw.width + m.highlight_pad_x * 2,
               result.text_height + m.highlight_pad_y * 2);
      seg_layout.underline_rect =
          Rect(seg_x, underline_top_y, raw.width, m.thick_underline_height);
    } else if (raw.annotation == commands::Preedit::Segment::UNDERLINE) {
      const int thin_y =
          underline_top_y +
          (m.thick_underline_height - m.thin_underline_height) / 2;
      seg_layout.underline_rect =
          Rect(seg_x, thin_y, raw.width, m.thin_underline_height);
    }

    result.segments.push_back(std::move(seg_layout));
  }

  result.show_caret = !result.has_highlight && !result.segments.empty();
  if (result.show_caret) {
    const int caret_extra_y = std::max(1, m.border_width);
    result.caret_rect = Rect(origin_x + result.caret_content_x,
                             text_y - caret_extra_y, m.caret_width,
                             result.text_height + caret_extra_y * 2);
  }

  return result;
}

}  // namespace win32
}  // namespace renderer
}  // namespace mozc
