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

#import "renderer/mac/PreeditView.h"

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <string>
#include <vector>

#include "base/util.h"
#include "protocol/commands.pb.h"

namespace {

constexpr CGFloat kFontSize = 15.0;
constexpr CGFloat kHorizontalPadding = 10.0;
constexpr CGFloat kVerticalPadding = 6.0;
constexpr CGFloat kSegmentGap = 4.0;
constexpr CGFloat kHighlightPadX = 3.0;
constexpr CGFloat kHighlightPadY = 2.0;
constexpr CGFloat kUnderlineGap = 3.0;
constexpr CGFloat kThickUnderlineWidth = 3.0;
constexpr CGFloat kThinUnderlineWidth = 1.5;
constexpr CGFloat kCaretWidth = 1.5;
constexpr CGFloat kCornerRadius = 6.0;
constexpr CGFloat kMinWindowWidth = 28.0;
constexpr CGFloat kMaxWindowWidth = 720.0;

struct SegmentLayout {
  CGFloat x = 0.0;
  CGFloat width = 0.0;
  CGFloat height = 0.0;
  mozc::commands::Preedit::Segment::Annotation annotation =
      mozc::commands::Preedit::Segment::NONE;
};

bool IsDarkAppearance() {
  NSAppearance *appearance = [NSApp effectiveAppearance];
  if (appearance == nil) {
    return false;
  }
  NSAppearanceName match =
      [appearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua,
                                                       NSAppearanceNameDarkAqua ]];
  return [match isEqualToString:NSAppearanceNameDarkAqua];
}

}  // namespace

@implementation PreeditView {
  mozc::commands::Preedit preedit_;
  std::vector<SegmentLayout> segmentLayouts_;
  NSMutableArray<NSString *> *segmentStrings_;
  NSFont *font_;
  CGFloat contentWidth_;
  CGFloat textHeight_;
  CGFloat scrollOffsetX_;
  CGFloat caretX_;
  bool hasHighlight_;
  NSSize windowSize_;
}

- (id)initWithFrame:(NSRect)frame {
  self = [super initWithFrame:frame];
  if (self) {
    font_ = [NSFont systemFontOfSize:kFontSize weight:NSFontWeightRegular];
    segmentStrings_ = [[NSMutableArray alloc] init];
    contentWidth_ = 0.0;
    textHeight_ = 0.0;
    scrollOffsetX_ = 0.0;
    caretX_ = 0.0;
    hasHighlight_ = false;
    windowSize_ = NSMakeSize(kMinWindowWidth, 1.0);
  }
  return self;
}

- (BOOL)isFlipped {
  return YES;
}

- (void)setPreedit:(const mozc::commands::Preedit *)preedit {
  if (preedit == nullptr) {
    preedit_.Clear();
  } else {
    preedit_ = *preedit;
  }
}

- (NSSize)updateLayout {
  segmentLayouts_.clear();
  [segmentStrings_ removeAllObjects];
  contentWidth_ = 0.0;
  textHeight_ = 0.0;
  scrollOffsetX_ = 0.0;
  caretX_ = 0.0;
  hasHighlight_ = false;

  NSDictionary *measureAttrs = @{NSFontAttributeName : font_};
  const int segmentCount = preedit_.segment_size();
  const CGFloat gap = segmentCount > 1 ? kSegmentGap : 0.0;

  const size_t cursorChars = preedit_.cursor();
  size_t consumedChars = 0;
  bool caretResolved = false;

  CGFloat currentX = 0.0;
  CGFloat highlightCenterX = 0.0;

  for (int i = 0; i < segmentCount; ++i) {
    const mozc::commands::Preedit::Segment &seg = preedit_.segment(i);
    NSString *nsText = [NSString stringWithUTF8String:seg.value().c_str()];
    if (nsText == nil) {
      nsText = @"";
    }
    [segmentStrings_ addObject:nsText];

    const NSSize segSize = [nsText sizeWithAttributes:measureAttrs];
    SegmentLayout layout;
    layout.x = currentX;
    layout.width = segSize.width;
    layout.height = segSize.height;
    layout.annotation = seg.annotation();
    segmentLayouts_.push_back(layout);

    textHeight_ = std::max(textHeight_, segSize.height);

    if (seg.annotation() == mozc::commands::Preedit::Segment::HIGHLIGHT) {
      hasHighlight_ = true;
      highlightCenterX = currentX + segSize.width * 0.5;
    }

    const size_t segChars = mozc::Util::CharsLen(seg.value());
    if (!caretResolved && cursorChars <= consumedChars + segChars) {
      const size_t localChars = cursorChars - consumedChars;
      const absl::string_view prefixView =
          mozc::Util::Utf8SubString(seg.value(), 0, localChars);
      NSString *prefixStr = [[NSString alloc] initWithBytes:prefixView.data()
                                                     length:prefixView.size()
                                                   encoding:NSUTF8StringEncoding];
      const CGFloat prefixWidth =
          prefixStr != nil ? [prefixStr sizeWithAttributes:measureAttrs].width : 0.0;
      caretX_ = currentX + prefixWidth;
      caretResolved = true;
    }
    consumedChars += segChars;

    currentX += segSize.width;
    if (i + 1 < segmentCount) {
      currentX += gap;
    }
  }

  contentWidth_ = currentX;
  if (!caretResolved) {
    caretX_ = contentWidth_;
  }
  if (textHeight_ <= 0.0) {
    textHeight_ = [@"あ" sizeWithAttributes:measureAttrs].height;
  }

  const CGFloat rawWidth = std::ceil(contentWidth_ + kHorizontalPadding * 2.0);
  const CGFloat finalWidth = std::clamp(rawWidth, kMinWindowWidth, kMaxWindowWidth);
  const CGFloat finalHeight =
      std::ceil(textHeight_ + kVerticalPadding * 2.0 + kUnderlineGap + kThickUnderlineWidth);

  const CGFloat visibleContentWidth = std::max<CGFloat>(1.0, finalWidth - kHorizontalPadding * 2.0);
  if (contentWidth_ > visibleContentWidth) {
    const CGFloat focusX = hasHighlight_ ? highlightCenterX : caretX_;
    const CGFloat maxScroll = contentWidth_ - visibleContentWidth;
    scrollOffsetX_ = std::clamp(focusX - visibleContentWidth * 0.5, 0.0, maxScroll);
  }

  windowSize_ = NSMakeSize(finalWidth, finalHeight);
  return windowSize_;
}

- (void)drawRect:(NSRect)dirtyRect {
  const NSRect bounds = [self bounds];
  const bool dark = IsDarkAppearance();

  NSColor *bgColor = dark ? [NSColor colorWithSRGBRed:0.14 green:0.15 blue:0.17 alpha:0.96]
                          : [NSColor colorWithSRGBRed:1.0 green:1.0 blue:1.0 alpha:0.97];
  NSColor *borderColor = dark ? [NSColor colorWithSRGBRed:0.36 green:0.39 blue:0.44 alpha:0.95]
                              : [NSColor colorWithSRGBRed:0.75 green:0.77 blue:0.81 alpha:0.95];
  NSColor *textColor = dark ? [NSColor colorWithSRGBRed:0.96 green:0.97 blue:0.98 alpha:1.0]
                            : [NSColor colorWithSRGBRed:0.10 green:0.10 blue:0.12 alpha:1.0];
  NSColor *highlightBgColor =
      dark ? [NSColor colorWithSRGBRed:0.23 green:0.51 blue:0.96 alpha:0.32]
           : [NSColor colorWithSRGBRed:0.15 green:0.39 blue:0.92 alpha:0.14];
  NSColor *highlightUnderlineColor =
      dark ? [NSColor colorWithSRGBRed:0.38 green:0.65 blue:0.98 alpha:1.0]
           : [NSColor colorWithSRGBRed:0.15 green:0.39 blue:0.92 alpha:1.0];
  NSColor *normalUnderlineColor =
      dark ? [NSColor colorWithSRGBRed:0.68 green:0.71 blue:0.76 alpha:0.85]
           : [NSColor colorWithSRGBRed:0.47 green:0.50 blue:0.55 alpha:0.80];

  // Draw rounded panel background and border.
  const NSRect panelRect = NSInsetRect(bounds, 0.5, 0.5);
  NSBezierPath *panelPath = [NSBezierPath bezierPathWithRoundedRect:panelRect
                                                            xRadius:kCornerRadius
                                                            yRadius:kCornerRadius];
  [bgColor setFill];
  [panelPath fill];
  [panelPath setLineWidth:1.0];
  [borderColor setStroke];
  [panelPath stroke];

  // Clip content inside horizontal padding so scrolled long text does not overlap border.
  [NSGraphicsContext saveGraphicsState];
  const CGFloat clipInset = std::max<CGFloat>(2.0, kHorizontalPadding - kHighlightPadX);
  const NSRect clipRect =
      NSMakeRect(clipInset, 1.0, std::max<CGFloat>(0.0, bounds.size.width - clipInset * 2.0),
                 std::max<CGFloat>(0.0, bounds.size.height - 2.0));
  [NSBezierPath clipRect:clipRect];

  NSDictionary *textAttrs = @{
    NSFontAttributeName : font_,
    NSForegroundColorAttributeName : textColor,
  };

  const CGFloat originX = kHorizontalPadding - scrollOffsetX_;
  const CGFloat textY = kVerticalPadding;
  const CGFloat underlineTopY = textY + textHeight_ + kUnderlineGap;

  for (size_t i = 0; i < segmentLayouts_.size(); ++i) {
    const SegmentLayout &seg = segmentLayouts_[i];
    const CGFloat segX = originX + seg.x;
    NSString *text = [segmentStrings_ objectAtIndex:i];

    if (seg.annotation == mozc::commands::Preedit::Segment::HIGHLIGHT) {
      const NSRect hlRect =
          NSMakeRect(segX - kHighlightPadX, textY - kHighlightPadY,
                     seg.width + kHighlightPadX * 2.0, textHeight_ + kHighlightPadY * 2.0);
      NSBezierPath *hlPath = [NSBezierPath bezierPathWithRoundedRect:hlRect
                                                             xRadius:3.0
                                                             yRadius:3.0];
      [highlightBgColor setFill];
      [hlPath fill];
    }

    [text drawAtPoint:NSMakePoint(segX, textY) withAttributes:textAttrs];

    if (seg.annotation == mozc::commands::Preedit::Segment::HIGHLIGHT) {
      [highlightUnderlineColor setFill];
      [NSBezierPath fillRect:NSMakeRect(segX, underlineTopY, seg.width, kThickUnderlineWidth)];
    } else if (seg.annotation == mozc::commands::Preedit::Segment::UNDERLINE) {
      [normalUnderlineColor setFill];
      const CGFloat thinY = underlineTopY + (kThickUnderlineWidth - kThinUnderlineWidth) * 0.5;
      [NSBezierPath fillRect:NSMakeRect(segX, thinY, seg.width, kThinUnderlineWidth)];
    }
  }

  // Show pre-conversion caret when no clause is highlighted.
  if (!hasHighlight_ && !segmentLayouts_.empty()) {
    const CGFloat caretDrawX = std::round(originX + caretX_);
    [highlightUnderlineColor setFill];
    [NSBezierPath
        fillRect:NSMakeRect(caretDrawX, textY - 1.0, kCaretWidth, textHeight_ + 2.0)];
  }

  [NSGraphicsContext restoreGraphicsState];
}

@end
