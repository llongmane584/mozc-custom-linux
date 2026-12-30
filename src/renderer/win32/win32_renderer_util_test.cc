// Copyright 2010-2021, Google Inc.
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

#include "renderer/win32/win32_renderer_util.h"

#include <atlbase.h>
#include <atltypes.h>
#include <windows.h>

#include <bit>
#include <cstdint>
#include <memory>

#include "base/coordinates.h"
#include "protocol/commands.pb.h"
#include "protocol/renderer_command.pb.h"
#include "testing/gunit.h"

// Following functions should be placed in global namespace for Koenig look-up
// trick used in GTest.
void PrintTo(const POINT& point, ::std::ostream* os) {
  *os << "(" << point.x << ", " << point.y << ")";
}
void PrintTo(const RECT& rect, ::std::ostream* os) {
  *os << "(" << rect.left << ", " << rect.top << ", " << rect.right << ", "
      << rect.bottom << ")";
}

namespace mozc {
namespace renderer {
namespace win32 {
typedef mozc::commands::Output Output;
typedef mozc::commands::RendererCommand RendererCommand;
typedef mozc::commands::RendererCommand_ApplicationInfo ApplicationInfo;
typedef mozc::commands::RendererCommand_ApplicationInfo_InputFrameworkType
    InputFrameworkType;
typedef mozc::commands::RendererCommand_CharacterPosition CharacterPosition;
typedef mozc::commands::RendererCommand_Rectangle Rectangle;

namespace {

// Casts HWND to uint32_t. HWND can be 64 bits, but it's safe to downcast to
// uint32_t as 64-bit Windows still uses 32-bit handles.
// https://learn.microsoft.com/en-us/windows/win32/winprog64/interprocess-communication
inline uint32_t HwndToUint32(HWND hwnd) {
  return static_cast<uint32_t>(std::bit_cast<uintptr_t>(hwnd));
}

#define EXPECT_EXCLUDE_CANDIDATE_WINDOW_LAYOUT(                     \
    target_x, target_y, exclude_rect_left, exclude_rect_top,        \
    exclude_rect_right, exclude_rect_bottom, layout)                \
  do {                                                              \
    EXPECT_TRUE((layout).initialized());                            \
    EXPECT_EQ(CPoint((target_x), (target_y)), (layout).position()); \
    EXPECT_EQ(CRect((exclude_rect_left), (exclude_rect_top),        \
                    (exclude_rect_right), (exclude_rect_bottom)),   \
              (layout).exclude_region());                           \
  } while (false)

static CRect ToCRect(const RECT& rect) {
  return CRect(rect.left, rect.top, rect.right, rect.bottom);
}

std::unique_ptr<WindowPositionEmulator> CreateWindowEmulator(
    const RECT& window_rect, const POINT& client_area_offset,
    const SIZE& client_area_size, double scale_factor, HWND* hwnd) {
  std::unique_ptr<WindowPositionEmulator> emulator =
      WindowPositionEmulator::Create();
  *hwnd = emulator->RegisterWindow(window_rect, client_area_offset,
                                   client_area_size, scale_factor);
  return emulator;
}

class AppInfoUtil {
 public:
  AppInfoUtil() = delete;
  AppInfoUtil(const AppInfoUtil&) = delete;
  AppInfoUtil& operator=(const AppInfoUtil&) = delete;
  static void SetBasicApplicationInfo(ApplicationInfo* app_info, HWND hwnd,
                                      int visibility,
                                      InputFrameworkType framework_type) {
    app_info->set_ui_visibilities(visibility);
    app_info->set_process_id(1234);
    app_info->set_thread_id(5678);
    app_info->set_target_window_handle(HwndToUint32(hwnd));
    app_info->set_input_framework(framework_type);
  }

  static void SetCompositionTarget(ApplicationInfo* app_info, int position,
                                   int x, int y, uint32_t line_height, int left,
                                   int top, int right, int bottom) {
    CharacterPosition* char_pos = app_info->mutable_composition_target();
    char_pos->set_position(position);
    char_pos->mutable_top_left()->set_x(x);
    char_pos->mutable_top_left()->set_y(y);
    char_pos->set_line_height(line_height);
    Rectangle* area = char_pos->mutable_document_area();
    area->set_left(left);
    area->set_top(top);
    area->set_right(right);
    area->set_bottom(bottom);
  }
};

}  // namespace

TEST(Win32RendererUtilTest, GetPointInPhysicalCoordsTest) {
  const CPoint kClientOffset(8, 42);
  const CSize kClientSize(100, 200);
  const CRect kWindowRect(1000, 500, 1116, 750);

  const CPoint kInnerPoint(1100, 600);
  const CPoint kOuterPoint(10, 300);

  // Check DPI scale: 100%
  {
    HWND hwnd = nullptr;
    LayoutManager layout_mgr(CreateWindowEmulator(kWindowRect, kClientOffset,
                                                  kClientSize, 1.0, &hwnd));

    // Conversion from an outer point should be calculated by emulation.
    CPoint dest;
    layout_mgr.GetPointInPhysicalCoords(hwnd, kOuterPoint, &dest);

    // Should be the same position because DPI scaling is 100%.
    EXPECT_EQ(dest, kOuterPoint);

    // Conversion from an inner point should be calculated by API.
    layout_mgr.GetPointInPhysicalCoords(hwnd, kInnerPoint, &dest);

    // Should be the same position because DPI scaling is 100%.
    EXPECT_EQ(dest, kInnerPoint);
  }

  // Check DPI scale: 200%
  {
    HWND hwnd = nullptr;
    LayoutManager layout_mgr(CreateWindowEmulator(kWindowRect, kClientOffset,
                                                  kClientSize, 2.0, &hwnd));

    // Conversion from an outer point should be calculated by emulation.
    CPoint dest;
    layout_mgr.GetPointInPhysicalCoords(hwnd, kOuterPoint, &dest);

    // Should be doubled because DPI scaling is 200%.
    EXPECT_EQ(dest, CPoint(20, 600));

    // Conversion from an inner point should be calculated by API.
    layout_mgr.GetPointInPhysicalCoords(hwnd, kInnerPoint, &dest);

    // Should be doubled because DPI scaling is 200%.
    EXPECT_EQ(dest, CPoint(2200, 1200));
  }
}

TEST(Win32RendererUtilTest, GetRectInPhysicalCoordsTest) {
  const CPoint kClientOffset(8, 42);
  const CSize kClientSize(100, 200);
  const CRect kWindowRect(1000, 500, 1116, 750);

  const CRect kInnerRect(1100, 600, 1070, 630);
  const CRect kOuterRect(10, 300, 1110, 630);

  // Check DPI scale: 100%
  {
    HWND hwnd = nullptr;
    LayoutManager layout_mgr(CreateWindowEmulator(kWindowRect, kClientOffset,
                                                  kClientSize, 1.0, &hwnd));

    // Conversion from an outer rectangle should be calculated by emulation.
    CRect dest;
    layout_mgr.GetRectInPhysicalCoords(hwnd, kOuterRect, &dest);

    // Should be the same rectangle because DPI scaling is 100%.
    EXPECT_EQ(dest, kOuterRect);

    // Conversion from an inner rectangle should be calculated by API.
    layout_mgr.GetRectInPhysicalCoords(hwnd, kInnerRect, &dest);

    // Should be the same rectangle because DPI scaling is 100%.
    EXPECT_EQ(dest, kInnerRect);
  }

  // Check DPI scale: 200%
  {
    HWND hwnd = nullptr;
    LayoutManager layout_mgr(CreateWindowEmulator(kWindowRect, kClientOffset,
                                                  kClientSize, 2.0, &hwnd));

    // Conversion from an outer rectangle should be calculated by emulation.
    CRect dest;
    layout_mgr.GetRectInPhysicalCoords(hwnd, kOuterRect, &dest);

    // Should be doubled because DPI scaling is 200%.
    EXPECT_EQ(ToCRect(dest), CRect(20, 600, 2220, 1260));

    // Conversion from an inner rectangle should be calculated by API.
    layout_mgr.GetRectInPhysicalCoords(hwnd, kInnerRect, &dest);

    // Should be doubled because DPI scaling is 200%.
    EXPECT_EQ(ToCRect(dest), CRect(2200, 1200, 2140, 1260));
  }
}

TEST(Win32RendererUtilTest, GetScalingFactorTest) {
  constexpr double kScalingFactor = 1.5;

  {
    const CPoint kClientOffset(0, 0);
    const CSize kClientSize(100, 200);
    const CRect kWindowRect(1000, 500, 1100, 700);
    HWND hwnd = nullptr;
    LayoutManager layout_mgr(CreateWindowEmulator(
        kWindowRect, kClientOffset, kClientSize, kScalingFactor, &hwnd));

    ASSERT_DOUBLE_EQ(kScalingFactor, layout_mgr.GetScalingFactor(hwnd));
  }

  // Zero Width
  {
    const CPoint kClientOffset(0, 0);
    const CSize kClientSize(0, 200);
    const CRect kWindowRect(1000, 500, 1000, 700);

    HWND hwnd = nullptr;
    LayoutManager layout_mgr(CreateWindowEmulator(
        kWindowRect, kClientOffset, kClientSize, kScalingFactor, &hwnd));

    ASSERT_DOUBLE_EQ(kScalingFactor, layout_mgr.GetScalingFactor(hwnd));
  }

  // Zero Height
  {
    const CPoint kClientOffset(0, 0);
    const CSize kClientSize(100, 0);
    const CRect kWindowRect(1000, 500, 1100, 500);
    HWND hwnd = nullptr;
    LayoutManager layout_mgr(CreateWindowEmulator(
        kWindowRect, kClientOffset, kClientSize, kScalingFactor, &hwnd));

    ASSERT_DOUBLE_EQ(kScalingFactor, layout_mgr.GetScalingFactor(hwnd));
  }

  // Zero Size
  {
    const CPoint kClientOffset(0, 0);
    const CSize kClientSize(0, 0);
    const CRect kWindowRect(1000, 500, 1000, 500);
    HWND hwnd = nullptr;
    LayoutManager layout_mgr(CreateWindowEmulator(
        kWindowRect, kClientOffset, kClientSize, kScalingFactor, &hwnd));

    // If the window size is zero, the result should be fallen back 1.0.
    ASSERT_DOUBLE_EQ(1.0, layout_mgr.GetScalingFactor(hwnd));
  }
}

TEST(Win32RendererUtilTest, WindowPositionEmulatorTest) {
  const CPoint kClientOffset(8, 42);
  const CSize kClientSize(100, 200);
  const CRect kWindowRect(1000, 500, 1116, 750);

  const CPoint kInnerPoint(1100, 600);
  const CPoint kOuterPoint(10, 300);
  const CRect kInnerRect(1100, 600, 1070, 630);
  const CRect kOuterRect(10, 300, 1110, 630);

  // Check DPI scale: 100%
  {
    std::unique_ptr<WindowPositionEmulator> emulator(
        WindowPositionEmulator::Create());
    const HWND hwnd =
        emulator->RegisterWindow(kWindowRect, kClientOffset, kClientSize, 1.0);

    CRect rect;
    CPoint point;

    // You cannot pass nullptr to |window_handle|.
    EXPECT_FALSE(emulator->IsWindow(nullptr));
    EXPECT_FALSE(emulator->GetWindowRect(nullptr, &rect));
    EXPECT_FALSE(emulator->GetClientRect(nullptr, &rect));
    EXPECT_FALSE(emulator->ClientToScreen(nullptr, &point));

    EXPECT_TRUE(emulator->GetWindowRect(hwnd, &rect));
    EXPECT_EQ(rect, kWindowRect);

    EXPECT_TRUE(emulator->GetClientRect(hwnd, &rect));
    EXPECT_EQ(ToCRect(rect), CRect(CPoint(0, 0), kClientSize));

    point = CPoint(0, 0);
    EXPECT_TRUE(emulator->ClientToScreen(hwnd, &point));
    EXPECT_EQ(point, kWindowRect.TopLeft() + kClientOffset);
  }

  // Interestingly, the following results are independent of DPI scaling.
  {
    std::unique_ptr<WindowPositionEmulator> emulator(
        WindowPositionEmulator::Create());
    const HWND hwnd =
        emulator->RegisterWindow(kWindowRect, kClientOffset, kClientSize, 10.0);

    CRect rect;
    CPoint point;

    // You cannot pass nullptr to |window_handle|.
    EXPECT_FALSE(emulator->IsWindow(nullptr));
    EXPECT_FALSE(emulator->GetWindowRect(nullptr, &rect));
    EXPECT_FALSE(emulator->GetClientRect(nullptr, &rect));
    EXPECT_FALSE(emulator->ClientToScreen(nullptr, &point));

    EXPECT_TRUE(emulator->GetWindowRect(hwnd, &rect));
    EXPECT_EQ(rect, kWindowRect);

    EXPECT_TRUE(emulator->GetClientRect(hwnd, &rect));
    EXPECT_EQ(ToCRect(rect), CRect(CPoint(0, 0), kClientSize));

    point = CPoint(0, 0);
    EXPECT_TRUE(emulator->ClientToScreen(hwnd, &point));
    EXPECT_EQ(point, kWindowRect.TopLeft() + kClientOffset);
  }
}

// How |LayoutManager| works for TSF Mozc isn't that complicated.
//
// TSF Mozc sends |RendererCommand::Update| only when |composition_target|
// is available, and |composition_target| is sufficient for |LayoutManager| to
// determine all the UI positions.
TEST(Win32RendererUtilTest, TSF_NormalDPI) {
  const CRect kWindowRect(507, 588, 1024, 698);
  const CPoint kClientOffset(10, 12);
  const CSize kClientSize(517, 110);
  constexpr double kScaleFactor = 1.0;

  HWND hwnd = nullptr;
  LayoutManager layout_mgr(CreateWindowEmulator(
      kWindowRect, kClientOffset, kClientSize, kScaleFactor, &hwnd));

  ApplicationInfo app_info;

  AppInfoUtil::SetBasicApplicationInfo(
      &app_info, hwnd,
      ApplicationInfo::ShowCandidateWindow | ApplicationInfo::ShowSuggestWindow,
      ApplicationInfo::TSF);
  AppInfoUtil::SetCompositionTarget(&app_info, 0, 86, 122, 20, 83, 119, 109,
                                    525);

  IndicatorWindowLayout indicator_layout;
  EXPECT_TRUE(layout_mgr.LayoutIndicatorWindow(app_info, &indicator_layout));
  EXPECT_EQ(ToCRect(indicator_layout.window_rect), CRect(86, 122, 87, 142));
  EXPECT_FALSE(indicator_layout.is_vertical);

  CandidateWindowLayout candidate_window_layout;
  EXPECT_TRUE(
      layout_mgr.LayoutCandidateWindow(app_info, &candidate_window_layout));
  EXPECT_EXCLUDE_CANDIDATE_WINDOW_LAYOUT(86, 142, 86, 122, 87, 142,
                                         candidate_window_layout);
}

// How |LayoutManager| works for TSF Mozc isn't that complicated.
//
// TSF Mozc sends |RendererCommand::Update| only when |composition_target|
// is available, and |composition_target| is sufficient for |LayoutManager| to
// determine all the UI positions.
TEST(Win32RendererUtilTest, TSF_HighDPI) {
  const CRect kWindowRect(507, 588, 1024, 698);
  const CPoint kClientOffset(10, 12);
  const CSize kClientSize(517, 110);
  constexpr double kScaleFactor = 2.0;

  HWND hwnd = nullptr;
  LayoutManager layout_mgr(CreateWindowEmulator(
      kWindowRect, kClientOffset, kClientSize, kScaleFactor, &hwnd));

  ApplicationInfo app_info;

  AppInfoUtil::SetBasicApplicationInfo(
      &app_info, hwnd,
      ApplicationInfo::ShowCandidateWindow | ApplicationInfo::ShowSuggestWindow,
      ApplicationInfo::TSF);
  AppInfoUtil::SetCompositionTarget(&app_info, 0, 86, 122, 20, 83, 119, 109,
                                    525);

  IndicatorWindowLayout indicator_layout;
  EXPECT_TRUE(layout_mgr.LayoutIndicatorWindow(app_info, &indicator_layout));
  EXPECT_EQ(ToCRect(indicator_layout.window_rect), CRect(172, 244, 174, 284));
  EXPECT_FALSE(indicator_layout.is_vertical);

  CandidateWindowLayout candidate_window_layout;
  EXPECT_TRUE(
      layout_mgr.LayoutCandidateWindow(app_info, &candidate_window_layout));
  EXPECT_EXCLUDE_CANDIDATE_WINDOW_LAYOUT(172, 284, 172, 244, 174, 284,
                                         candidate_window_layout);
}

namespace {

bool RectsOverlap(const Rect& a, const Rect& b) {
  return a.Left() < b.Right() && b.Left() < a.Right() && a.Top() < b.Bottom() &&
         b.Top() < a.Bottom();
}

}  // namespace

TEST(Win32RendererUtilTest,
     LayoutCandidateWindowWithFallback_UsesCompositionTargetWhenValid) {
  const CRect kWindowRect(100, 100, 900, 700);
  const CPoint kClientOffset(8, 32);
  const CSize kClientSize(784, 560);

  HWND hwnd = nullptr;
  LayoutManager layout_mgr(CreateWindowEmulator(kWindowRect, kClientOffset,
                                                kClientSize, 1.0, &hwnd));

  ApplicationInfo app_info;
  AppInfoUtil::SetBasicApplicationInfo(
      &app_info, hwnd,
      ApplicationInfo::ShowCandidateWindow | ApplicationInfo::ShowSuggestWindow,
      ApplicationInfo::TSF);
  AppInfoUtil::SetCompositionTarget(&app_info, 0, 200, 250, 18, 108, 132, 892,
                                    692);

  CandidateWindowLayout layout;
  EXPECT_TRUE(layout_mgr.LayoutCandidateWindowWithFallback(app_info, &layout));
  EXPECT_EXCLUDE_CANDIDATE_WINDOW_LAYOUT(200, 268, 200, 250, 201, 268, layout);
}

TEST(Win32RendererUtilTest,
     LayoutCandidateWindowWithFallback_FallsBackToTargetWindow) {
  // 100% DPI: window (100, 200) -> (900, 800), width=800, height=600.
  // Fallback anchor: left = 100 + 24 = 124, bottom = 200 + (600 - 32) = 768,
  // top = 768 - 20 = 748.
  {
    const CRect kWindowRect(100, 200, 900, 800);
    HWND hwnd = nullptr;
    LayoutManager layout_mgr(CreateWindowEmulator(
        kWindowRect, CPoint(8, 32), CSize(784, 560), 1.0, &hwnd));

    ApplicationInfo app_info;
    AppInfoUtil::SetBasicApplicationInfo(&app_info, hwnd,
                                         ApplicationInfo::ShowCandidateWindow,
                                         ApplicationInfo::TSF);
    // No composition_target set -> LayoutCandidateWindow fails, fallback runs.
    CandidateWindowLayout strict_layout;
    EXPECT_FALSE(layout_mgr.LayoutCandidateWindow(app_info, &strict_layout));

    CandidateWindowLayout fallback_layout;
    EXPECT_TRUE(layout_mgr.LayoutCandidateWindowWithFallback(app_info,
                                                             &fallback_layout));
    EXPECT_EXCLUDE_CANDIDATE_WINDOW_LAYOUT(124, 768, 124, 748, 125, 768,
                                           fallback_layout);
  }

  // 200% DPI: logical window (100, 200, 500, 500) -> physical (200, 400, 1000,
  // 1000), width=800, height=600 -> left=224, bottom=968, top=948.
  {
    const CRect kWindowRect(100, 200, 500, 500);
    HWND hwnd = nullptr;
    LayoutManager layout_mgr(CreateWindowEmulator(
        kWindowRect, CPoint(0, 0), CSize(400, 300), 2.0, &hwnd));

    ApplicationInfo app_info;
    AppInfoUtil::SetBasicApplicationInfo(&app_info, hwnd,
                                         ApplicationInfo::ShowCandidateWindow,
                                         ApplicationInfo::TSF);
    // Invalid composition_target (line_height == 0) triggers fallback.
    AppInfoUtil::SetCompositionTarget(&app_info, 0, 0, 0, 0, 0, 0, 0, 0);

    CandidateWindowLayout fallback_layout;
    EXPECT_TRUE(layout_mgr.LayoutCandidateWindowWithFallback(app_info,
                                                             &fallback_layout));
    EXPECT_EXCLUDE_CANDIDATE_WINDOW_LAYOUT(224, 968, 224, 948, 225, 968,
                                           fallback_layout);
  }
}

TEST(Win32RendererUtilTest,
     LayoutCandidateWindowWithFallback_FallsBackToRootAndForegroundWindow) {
  std::unique_ptr<WindowPositionEmulator> emulator =
      WindowPositionEmulator::Create();
  const HWND root_hwnd = emulator->RegisterWindow(
      CRect(50, 60, 650, 460), CPoint(0, 0), CSize(600, 400), 1.0);
  const HWND empty_child_hwnd = emulator->RegisterWindow(
      CRect(50, 60, 50, 60), CPoint(0, 0), CSize(0, 0), 1.0);
  emulator->SetRoot(empty_child_hwnd, root_hwnd);

  const HWND fg_hwnd = emulator->RegisterWindow(
      CRect(300, 100, 1100, 700), CPoint(0, 0), CSize(800, 600), 1.0);
  emulator->SetForegroundWindow(fg_hwnd);

  LayoutManager layout_mgr(std::move(emulator));

  // Empty child target_window_handle falls back to its root window.
  {
    ApplicationInfo app_info;
    AppInfoUtil::SetBasicApplicationInfo(&app_info, empty_child_hwnd,
                                         ApplicationInfo::ShowCandidateWindow,
                                         ApplicationInfo::TSF);
    CandidateWindowLayout layout;
    EXPECT_TRUE(
        layout_mgr.LayoutCandidateWindowWithFallback(app_info, &layout));
    // root_hwnd: (50, 60, 650, 460) -> left=74, bottom=428, top=408.
    EXPECT_EXCLUDE_CANDIDATE_WINDOW_LAYOUT(74, 428, 74, 408, 75, 428, layout);
  }

  // Missing target_window_handle falls back to foreground window.
  {
    ApplicationInfo app_info;
    CandidateWindowLayout layout;
    EXPECT_TRUE(
        layout_mgr.LayoutCandidateWindowWithFallback(app_info, &layout));
    // fg_hwnd: (300, 100, 1100, 700) -> left=324, bottom=668, top=648.
    EXPECT_EXCLUDE_CANDIDATE_WINDOW_LAYOUT(324, 668, 324, 648, 325, 668,
                                           layout);
  }

  // No valid target or foreground window -> fails cleanly.
  {
    std::unique_ptr<WindowPositionEmulator> empty_emulator =
        WindowPositionEmulator::Create();
    LayoutManager empty_mgr(std::move(empty_emulator));
    ApplicationInfo app_info;
    CandidateWindowLayout layout;
    EXPECT_FALSE(
        empty_mgr.LayoutCandidateWindowWithFallback(app_info, &layout));
    EXPECT_FALSE(layout.initialized());
  }
}

TEST(Win32RendererUtilTest,
     CalculateFloatingWindowRects_HorizontalNormalAndBottomFlip) {
  const Rect kWorkingArea(0, 0, 1920, 1080);
  const Size kPreeditSize(200, 34);
  const Size kCandidateSize(240, 180);

  // Middle of screen: preedit below cursor, candidate below preedit.
  {
    const Rect cursor(100, 300, 1, 20);
    const FloatingWindowRects rects = CalculateFloatingWindowRects(
        cursor, kPreeditSize, /*has_candidate=*/true, kCandidateSize,
        kWorkingArea, /*vertical=*/false, /*dpi=*/96);
    EXPECT_EQ(rects.preedit_rect.Left(), 100);
    EXPECT_EQ(rects.preedit_rect.Top(), cursor.Bottom() + 4);
    EXPECT_EQ(rects.candidate_rect.Left(), rects.preedit_rect.Left());
    EXPECT_EQ(rects.candidate_rect.Top(), rects.preedit_rect.Bottom() + 4);
    EXPECT_FALSE(RectsOverlap(cursor, rects.preedit_rect));
    EXPECT_FALSE(RectsOverlap(cursor, rects.candidate_rect));
    EXPECT_FALSE(RectsOverlap(rects.preedit_rect, rects.candidate_rect));
  }

  // Preedit-only (pre-conversion state without candidate window).
  {
    const Rect cursor(100, 300, 1, 20);
    const FloatingWindowRects rects = CalculateFloatingWindowRects(
        cursor, kPreeditSize, /*has_candidate=*/false, Size(0, 0), kWorkingArea,
        /*vertical=*/false, /*dpi=*/96);
    EXPECT_EQ(rects.preedit_rect.Left(), 100);
    EXPECT_EQ(rects.preedit_rect.Top(), cursor.Bottom() + 4);
    EXPECT_EQ(rects.candidate_rect.Width(), 0);
    EXPECT_EQ(rects.candidate_rect.Height(), 0);
  }

  // Near bottom edge: both preedit and candidate flip above cursor/preedit.
  {
    const Rect cursor(100, 1050, 1, 20);
    const FloatingWindowRects rects = CalculateFloatingWindowRects(
        cursor, kPreeditSize, /*has_candidate=*/true, kCandidateSize,
        kWorkingArea, /*vertical=*/false, /*dpi=*/96);
    EXPECT_EQ(rects.preedit_rect.Bottom(), cursor.Top() - 4);
    EXPECT_EQ(rects.candidate_rect.Bottom(), rects.preedit_rect.Top() - 4);
    EXPECT_GE(rects.candidate_rect.Top(), kWorkingArea.Top());
    EXPECT_FALSE(RectsOverlap(cursor, rects.preedit_rect));
    EXPECT_FALSE(RectsOverlap(cursor, rects.candidate_rect));
    EXPECT_FALSE(RectsOverlap(rects.preedit_rect, rects.candidate_rect));
  }

  // Intermediate position: preedit fits below cursor, candidate flips above.
  {
    const Rect cursor(100, 950, 1, 20);
    const FloatingWindowRects rects = CalculateFloatingWindowRects(
        cursor, kPreeditSize, /*has_candidate=*/true, kCandidateSize,
        kWorkingArea, /*vertical=*/false, /*dpi=*/96);
    EXPECT_EQ(rects.preedit_rect.Top(), cursor.Bottom() + 4);
    EXPECT_LE(rects.preedit_rect.Bottom(), kWorkingArea.Bottom());
    EXPECT_LE(rects.candidate_rect.Bottom(), cursor.Top());
    EXPECT_FALSE(RectsOverlap(cursor, rects.preedit_rect));
    EXPECT_FALSE(RectsOverlap(cursor, rects.candidate_rect));
    EXPECT_FALSE(RectsOverlap(rects.preedit_rect, rects.candidate_rect));
  }
}

TEST(Win32RendererUtilTest,
     CalculateFloatingWindowRects_VerticalNormalAndRightFlip) {
  const Rect kWorkingArea(0, 0, 1920, 1080);
  const Size kPreeditSize(160, 34);
  const Size kCandidateSize(220, 160);

  // Middle of screen (vertical): preedit right of cursor, candidate right of
  // preedit.
  {
    const Rect cursor(500, 200, 20, 10);
    const FloatingWindowRects rects = CalculateFloatingWindowRects(
        cursor, kPreeditSize, /*has_candidate=*/true, kCandidateSize,
        kWorkingArea, /*vertical=*/true, /*dpi=*/96);
    EXPECT_EQ(rects.preedit_rect.Left(), cursor.Right() + 4);
    EXPECT_EQ(rects.candidate_rect.Left(), rects.preedit_rect.Right() + 4);
    EXPECT_FALSE(RectsOverlap(cursor, rects.preedit_rect));
    EXPECT_FALSE(RectsOverlap(cursor, rects.candidate_rect));
    EXPECT_FALSE(RectsOverlap(rects.preedit_rect, rects.candidate_rect));
  }

  // Near right edge (vertical): preedit flips left of cursor, candidate flips
  // left of preedit.
  {
    const Rect cursor(1860, 200, 20, 10);
    const FloatingWindowRects rects = CalculateFloatingWindowRects(
        cursor, kPreeditSize, /*has_candidate=*/true, kCandidateSize,
        kWorkingArea, /*vertical=*/true, /*dpi=*/96);
    EXPECT_EQ(rects.preedit_rect.Right(), cursor.Left() - 4);
    EXPECT_EQ(rects.candidate_rect.Right(), rects.preedit_rect.Left() - 4);
    EXPECT_FALSE(RectsOverlap(cursor, rects.preedit_rect));
    EXPECT_FALSE(RectsOverlap(cursor, rects.candidate_rect));
    EXPECT_FALSE(RectsOverlap(rects.preedit_rect, rects.candidate_rect));
  }
}

TEST(Win32RendererUtilTest,
     CalculateFloatingWindowRects_HighDpiAndMultiMonitor) {
  const Size kPreeditSize(240, 48);
  const Size kCandidateSize(300, 200);

  // 200% DPI (192): base 4px margin and gap scale to 8px.
  {
    const Rect working_area(0, 0, 3840, 2160);
    const Rect cursor(200, 400, 2, 40);
    const FloatingWindowRects rects = CalculateFloatingWindowRects(
        cursor, kPreeditSize, /*has_candidate=*/true, kCandidateSize,
        working_area, /*vertical=*/false, /*dpi=*/192);
    EXPECT_EQ(rects.preedit_rect.Top(), cursor.Bottom() + 8);
    EXPECT_EQ(rects.candidate_rect.Top(), rects.preedit_rect.Bottom() + 8);
  }

  // dpi == 0 falls back to 96 DPI (4px).
  {
    const Rect working_area(0, 0, 1920, 1080);
    const Rect cursor(100, 200, 1, 20);
    const FloatingWindowRects rects = CalculateFloatingWindowRects(
        cursor, kPreeditSize, /*has_candidate=*/true, kCandidateSize,
        working_area, /*vertical=*/false, /*dpi=*/0);
    EXPECT_EQ(rects.preedit_rect.Top(), cursor.Bottom() + 4);
    EXPECT_EQ(rects.candidate_rect.Top(), rects.preedit_rect.Bottom() + 4);
  }

  // Left secondary monitor with negative X coordinates: clamped inside
  // secondary monitor's working area.
  {
    const Rect left_monitor(-1920, 0, 1920, 1080);
    const Rect cursor(-100, 300, 1, 20);
    const FloatingWindowRects rects = CalculateFloatingWindowRects(
        cursor, kPreeditSize, /*has_candidate=*/true, kCandidateSize,
        left_monitor, /*vertical=*/false, /*dpi=*/96);
    EXPECT_GE(rects.preedit_rect.Left(), left_monitor.Left());
    EXPECT_LE(rects.preedit_rect.Right(), left_monitor.Right());
    EXPECT_GE(rects.candidate_rect.Left(), left_monitor.Left());
    EXPECT_LE(rects.candidate_rect.Right(), left_monitor.Right());
    EXPECT_FALSE(RectsOverlap(rects.preedit_rect, rects.candidate_rect));
  }
}

}  // namespace win32
}  // namespace renderer
}  // namespace mozc
