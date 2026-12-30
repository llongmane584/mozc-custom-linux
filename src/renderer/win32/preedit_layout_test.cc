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

#include <cstddef>
#include <cstdint>
#include <string>

#include "absl/strings/string_view.h"
#include "base/coordinates.h"
#include "base/util.h"
#include "protocol/commands.pb.h"
#include "testing/gunit.h"

namespace mozc {
namespace renderer {
namespace win32 {
namespace {

constexpr uint32_t kDpi96 = 96;
constexpr uint32_t kDpi144 = 144;
constexpr uint32_t kDpi192 = 192;

// Deterministic fixed-width text measurer: each UTF-8 character is |char_width|
// pixels wide and |line_height| pixels tall.
auto MakeFixedMeasurer(int char_width, int line_height) {
  return [char_width, line_height](absl::string_view text) -> Size {
    const int chars = static_cast<int>(Util::CharsLen(text));
    return Size(chars * char_width, chars == 0 ? 0 : line_height);
  };
}

void AddSegment(commands::Preedit* preedit, absl::string_view value,
                commands::Preedit::Segment::Annotation annotation) {
  commands::Preedit::Segment* seg = preedit->add_segment();
  seg->set_value(std::string(value));
  seg->set_value_length(static_cast<uint32_t>(Util::CharsLen(value)));
  seg->set_annotation(annotation);
}

TEST(PreeditLayoutTest, EmptyPreeditUsesMinWidthAndFallbackHeight) {
  commands::Preedit preedit;
  preedit.set_cursor(0);

  const PreeditLayoutResult layout =
      ComputePreeditLayout(preedit, MakeFixedMeasurer(16, 20), kDpi96);

  EXPECT_EQ(layout.content_width, 0);
  EXPECT_EQ(layout.text_height, 20);
  EXPECT_EQ(layout.window_size.width, layout.metrics.min_window_width);
  EXPECT_EQ(layout.window_size.height,
            20 + layout.metrics.vertical_padding * 2 +
                layout.metrics.underline_gap +
                layout.metrics.thick_underline_height);
  EXPECT_EQ(layout.scroll_offset_x, 0);
  EXPECT_FALSE(layout.has_highlight);
  EXPECT_FALSE(layout.show_caret);
  EXPECT_TRUE(layout.segments.empty());
}

TEST(PreeditLayoutTest, SingleSegmentLayoutAndTrailingCaret) {
  commands::Preedit preedit;
  preedit.set_cursor(4);
  AddSegment(&preedit, "にほんご", commands::Preedit::Segment::UNDERLINE);

  const PreeditLayoutResult layout =
      ComputePreeditLayout(preedit, MakeFixedMeasurer(16, 20), kDpi96);

  ASSERT_EQ(layout.segments.size(), 1);
  EXPECT_EQ(layout.content_width, 64);
  EXPECT_EQ(layout.window_size.width, 64 + layout.metrics.horizontal_padding * 2);
  EXPECT_EQ(layout.scroll_offset_x, 0);
  EXPECT_FALSE(layout.has_highlight);
  EXPECT_TRUE(layout.show_caret);

  const PreeditSegmentLayout& seg = layout.segments[0];
  EXPECT_EQ(seg.content_x, 0);
  EXPECT_EQ(seg.text_rect.Left(), layout.metrics.horizontal_padding);
  EXPECT_EQ(seg.text_rect.Top(), layout.metrics.vertical_padding);
  EXPECT_EQ(seg.text_rect.Width(), 64);
  EXPECT_EQ(seg.text_rect.Height(), 20);
  EXPECT_TRUE(seg.highlight_rect.IsRectEmpty());
  EXPECT_EQ(seg.underline_rect.Left(), seg.text_rect.Left());
  EXPECT_EQ(seg.underline_rect.Width(), 64);
  EXPECT_EQ(seg.underline_rect.Height(), layout.metrics.thin_underline_height);

  // Caret sits at the right edge of the 4-character segment.
  EXPECT_EQ(layout.caret_content_x, 64);
  EXPECT_EQ(layout.caret_rect.Left(), layout.metrics.horizontal_padding + 64);
  EXPECT_EQ(layout.caret_rect.Width(), layout.metrics.caret_width);
  EXPECT_GT(layout.caret_rect.Height(), layout.text_height);
}

TEST(PreeditLayoutTest, MultipleSegmentsHaveGapAndDistinctAnnotations) {
  commands::Preedit preedit;
  preedit.set_cursor(0);
  AddSegment(&preedit, "今日", commands::Preedit::Segment::HIGHLIGHT);
  AddSegment(&preedit, "は", commands::Preedit::Segment::UNDERLINE);
  AddSegment(&preedit, "晴れ", commands::Preedit::Segment::NONE);

  const PreeditLayoutResult layout =
      ComputePreeditLayout(preedit, MakeFixedMeasurer(16, 20), kDpi96);

  ASSERT_EQ(layout.segments.size(), 3);
  const int gap = layout.metrics.segment_gap;
  EXPECT_EQ(layout.segments[0].content_x, 0);
  EXPECT_EQ(layout.segments[1].content_x, 32 + gap);
  EXPECT_EQ(layout.segments[2].content_x, 32 + gap + 16 + gap);
  EXPECT_EQ(layout.content_width, 32 + gap + 16 + gap + 32);

  // Highlighted segment suppresses pre-conversion caret.
  EXPECT_TRUE(layout.has_highlight);
  EXPECT_FALSE(layout.show_caret);
  EXPECT_TRUE(layout.caret_rect.IsRectEmpty());

  // Segment 0: HIGHLIGHT has highlight background and thick underline.
  const PreeditSegmentLayout& s0 = layout.segments[0];
  EXPECT_FALSE(s0.highlight_rect.IsRectEmpty());
  EXPECT_EQ(s0.highlight_rect.Left(),
            s0.text_rect.Left() - layout.metrics.highlight_pad_x);
  EXPECT_EQ(s0.highlight_rect.Width(),
            s0.text_rect.Width() + layout.metrics.highlight_pad_x * 2);
  EXPECT_EQ(s0.underline_rect.Height(), layout.metrics.thick_underline_height);

  // Segment 1: UNDERLINE has no highlight background and thin underline.
  const PreeditSegmentLayout& s1 = layout.segments[1];
  EXPECT_TRUE(s1.highlight_rect.IsRectEmpty());
  EXPECT_EQ(s1.underline_rect.Height(), layout.metrics.thin_underline_height);
  EXPECT_EQ(s1.underline_rect.Left(), s1.text_rect.Left());

  // Segment 2: NONE has neither highlight background nor underline.
  const PreeditSegmentLayout& s2 = layout.segments[2];
  EXPECT_TRUE(s2.highlight_rect.IsRectEmpty());
  EXPECT_TRUE(s2.underline_rect.IsRectEmpty());
}

TEST(PreeditLayoutTest, HighlightSwitchMovesHighlightAndThickUnderline) {
  commands::Preedit first_highlighted;
  first_highlighted.set_cursor(0);
  AddSegment(&first_highlighted, "東京", commands::Preedit::Segment::HIGHLIGHT);
  AddSegment(&first_highlighted, "特許", commands::Preedit::Segment::UNDERLINE);

  commands::Preedit second_highlighted;
  second_highlighted.set_cursor(0);
  AddSegment(&second_highlighted, "東京",
             commands::Preedit::Segment::UNDERLINE);
  AddSegment(&second_highlighted, "特許",
             commands::Preedit::Segment::HIGHLIGHT);

  auto measurer = MakeFixedMeasurer(16, 20);
  const PreeditLayoutResult layout1 =
      ComputePreeditLayout(first_highlighted, measurer, kDpi96);
  const PreeditLayoutResult layout2 =
      ComputePreeditLayout(second_highlighted, measurer, kDpi96);

  ASSERT_EQ(layout1.segments.size(), 2);
  ASSERT_EQ(layout2.segments.size(), 2);

  EXPECT_FALSE(layout1.segments[0].highlight_rect.IsRectEmpty());
  EXPECT_TRUE(layout1.segments[1].highlight_rect.IsRectEmpty());
  EXPECT_EQ(layout1.segments[0].underline_rect.Height(),
            layout1.metrics.thick_underline_height);
  EXPECT_EQ(layout1.segments[1].underline_rect.Height(),
            layout1.metrics.thin_underline_height);

  EXPECT_TRUE(layout2.segments[0].highlight_rect.IsRectEmpty());
  EXPECT_FALSE(layout2.segments[1].highlight_rect.IsRectEmpty());
  EXPECT_EQ(layout2.segments[0].underline_rect.Height(),
            layout2.metrics.thin_underline_height);
  EXPECT_EQ(layout2.segments[1].underline_rect.Height(),
            layout2.metrics.thick_underline_height);
}

TEST(PreeditLayoutTest, CaretPositionsAcrossSegmentsAndOutOfRange) {
  auto measurer = MakeFixedMeasurer(10, 18);
  const int gap = ComputePreeditLayoutMetrics(kDpi96).segment_gap;

  auto build = [](uint32_t cursor) {
    commands::Preedit preedit;
    preedit.set_cursor(cursor);
    AddSegment(&preedit, "あいう", commands::Preedit::Segment::UNDERLINE);
    AddSegment(&preedit, "えお", commands::Preedit::Segment::UNDERLINE);
    return preedit;
  };

  // Cursor at start (0).
  const PreeditLayoutResult at_start =
      ComputePreeditLayout(build(0), measurer, kDpi96);
  EXPECT_EQ(at_start.caret_content_x, 0);

  // Cursor inside first segment after 2 characters ("あい").
  const PreeditLayoutResult in_first =
      ComputePreeditLayout(build(2), measurer, kDpi96);
  EXPECT_EQ(in_first.caret_content_x, 20);

  // Cursor at end of first segment (3).
  const PreeditLayoutResult end_first =
      ComputePreeditLayout(build(3), measurer, kDpi96);
  EXPECT_EQ(end_first.caret_content_x, 30);

  // Cursor inside second segment after 1 character ("え").
  const PreeditLayoutResult in_second =
      ComputePreeditLayout(build(4), measurer, kDpi96);
  EXPECT_EQ(in_second.caret_content_x, 30 + gap + 10);

  // Cursor beyond total character count clamps to content_width.
  const PreeditLayoutResult beyond_end =
      ComputePreeditLayout(build(99), measurer, kDpi96);
  EXPECT_EQ(beyond_end.caret_content_x, beyond_end.content_width);
}

TEST(PreeditLayoutTest, LongTextScrollsToHighlightedSegmentAndClamps) {
  auto measurer = MakeFixedMeasurer(16, 20);
  // 5 segments x 15 chars x 16px = 1200px + gaps > 720px max window width.
  auto make_long_preedit = [](int highlight_index) {
    commands::Preedit preedit;
    preedit.set_cursor(0);
    for (int i = 0; i < 5; ++i) {
      AddSegment(&preedit, "あいうえおかきくけこさしすせそ",
                 i == highlight_index ? commands::Preedit::Segment::HIGHLIGHT
                                      : commands::Preedit::Segment::UNDERLINE);
    }
    return preedit;
  };

  // Highlight at first segment -> scroll clamped to 0.
  const PreeditLayoutResult first_hl =
      ComputePreeditLayout(make_long_preedit(0), measurer, kDpi96);
  EXPECT_EQ(first_hl.window_size.width, first_hl.metrics.max_window_width);
  EXPECT_EQ(first_hl.scroll_offset_x, 0);

  // Highlight at middle segment (index 2) -> scrolled near center.
  const PreeditLayoutResult mid_hl =
      ComputePreeditLayout(make_long_preedit(2), measurer, kDpi96);
  EXPECT_EQ(mid_hl.window_size.width, mid_hl.metrics.max_window_width);
  const int visible_width =
      mid_hl.window_size.width - mid_hl.metrics.horizontal_padding * 2;
  const int max_scroll = mid_hl.content_width - visible_width;
  EXPECT_GT(mid_hl.scroll_offset_x, 0);
  EXPECT_LT(mid_hl.scroll_offset_x, max_scroll);
  // Highlighted segment should be visible inside clip_rect.
  EXPECT_GE(mid_hl.segments[2].text_rect.Left(), mid_hl.clip_rect.Left());
  EXPECT_LE(mid_hl.segments[2].text_rect.Right(), mid_hl.clip_rect.Right());

  // Highlight at last segment -> scroll clamped to max_scroll.
  const PreeditLayoutResult last_hl =
      ComputePreeditLayout(make_long_preedit(4), measurer, kDpi96);
  EXPECT_EQ(last_hl.scroll_offset_x, max_scroll);
  EXPECT_LE(last_hl.segments[4].text_rect.Right(),
            last_hl.window_size.width - last_hl.metrics.horizontal_padding);
}

TEST(PreeditLayoutTest, LongUnconvertedTextScrollsToCaret) {
  auto measurer = MakeFixedMeasurer(16, 20);
  // 60 chars x 16px = 960px > 720px max window width.
  std::string long_text;
  for (int i = 0; i < 60; ++i) {
    long_text += "あ";
  }

  commands::Preedit caret_at_end;
  caret_at_end.set_cursor(60);
  AddSegment(&caret_at_end, long_text, commands::Preedit::Segment::UNDERLINE);

  const PreeditLayoutResult end_layout =
      ComputePreeditLayout(caret_at_end, measurer, kDpi96);
  EXPECT_EQ(end_layout.window_size.width, end_layout.metrics.max_window_width);
  const int visible_width =
      end_layout.window_size.width - end_layout.metrics.horizontal_padding * 2;
  EXPECT_EQ(end_layout.scroll_offset_x,
            end_layout.content_width - visible_width);
  EXPECT_TRUE(end_layout.show_caret);
  EXPECT_EQ(end_layout.caret_rect.Left(),
            end_layout.window_size.width -
                end_layout.metrics.horizontal_padding);

  commands::Preedit caret_at_start;
  caret_at_start.set_cursor(0);
  AddSegment(&caret_at_start, long_text, commands::Preedit::Segment::UNDERLINE);

  const PreeditLayoutResult start_layout =
      ComputePreeditLayout(caret_at_start, measurer, kDpi96);
  EXPECT_EQ(start_layout.scroll_offset_x, 0);
  EXPECT_EQ(start_layout.caret_rect.Left(),
            start_layout.metrics.horizontal_padding);
}

TEST(PreeditLayoutTest, DpiScalingAdjustsMetricsAndWindowSize) {
  const PreeditLayoutMetrics m_zero = ComputePreeditLayoutMetrics(0);
  const PreeditLayoutMetrics m_96 = ComputePreeditLayoutMetrics(kDpi96);
  const PreeditLayoutMetrics m_144 = ComputePreeditLayoutMetrics(kDpi144);
  const PreeditLayoutMetrics m_192 = ComputePreeditLayoutMetrics(kDpi192);

  // Zero DPI falls back to 96 DPI.
  EXPECT_EQ(m_zero.horizontal_padding, m_96.horizontal_padding);
  EXPECT_EQ(m_zero.max_window_width, m_96.max_window_width);

  // 150% and 200% DPI scale linearly from 96 DPI.
  EXPECT_EQ(m_96.horizontal_padding, 10);
  EXPECT_EQ(m_144.horizontal_padding, 15);
  EXPECT_EQ(m_192.horizontal_padding, 20);
  EXPECT_EQ(m_96.segment_gap, 4);
  EXPECT_EQ(m_144.segment_gap, 6);
  EXPECT_EQ(m_192.segment_gap, 8);
  EXPECT_EQ(m_96.max_window_width, 720);
  EXPECT_EQ(m_144.max_window_width, 1080);
  EXPECT_EQ(m_192.max_window_width, 1440);

  commands::Preedit preedit;
  preedit.set_cursor(0);
  AddSegment(&preedit, "漢字", commands::Preedit::Segment::HIGHLIGHT);
  AddSegment(&preedit, "変換", commands::Preedit::Segment::UNDERLINE);

  const PreeditLayoutResult layout_96 =
      ComputePreeditLayout(preedit, MakeFixedMeasurer(16, 20), kDpi96);
  const PreeditLayoutResult layout_192 =
      ComputePreeditLayout(preedit, MakeFixedMeasurer(32, 40), kDpi192);

  EXPECT_EQ(layout_192.window_size.width, layout_96.window_size.width * 2);
  EXPECT_EQ(layout_192.window_size.height, layout_96.window_size.height * 2);
  EXPECT_EQ(layout_192.segments[0].underline_rect.Height(),
            layout_96.segments[0].underline_rect.Height() * 2);
}

}  // namespace
}  // namespace win32
}  // namespace renderer
}  // namespace mozc
