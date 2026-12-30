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

#include "renderer/win32/preedit_window.h"

#include <atlbase.h>
#include <atltypes.h>
#include <atlwin.h>
#include <wil/resource.h>
#include <windows.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cwchar>
#include <string>
#include <vector>

#include "absl/strings/string_view.h"
#include "base/coordinates.h"
#include "base/win32/wide_char.h"
#include "protocol/commands.pb.h"
#include "renderer/win32/preedit_layout.h"
#include "renderer/win32/text_renderer.h"
#include "renderer/win32/win32_dpi_util.h"

namespace mozc {
namespace renderer {
namespace win32 {
namespace {

constexpr wchar_t kPersonalizeRegPath[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
constexpr wchar_t kAppsUseLightThemeValue[] = L"AppsUseLightTheme";
constexpr wchar_t kImmersiveColorSetSection[] = L"ImmersiveColorSet";

// DWMWA_WINDOW_CORNER_PREFERENCE / DWMWCP_ROUNDSMALL (Windows 11+).
constexpr DWORD kDwmwaWindowCornerPreference = 33;
constexpr DWORD kDwmwcpRoundSmall = 3;

struct PreeditThemeColors {
  COLORREF background;
  COLORREF border;
  COLORREF text;
  COLORREF highlight_bg;
  COLORREF highlight_underline;
  COLORREF normal_underline;
  COLORREF caret;
};

PreeditThemeColors GetThemeColors(bool dark_theme) {
  if (dark_theme) {
    return {
        .background = RGB(36, 38, 43),
        .border = RGB(92, 99, 112),
        .text = RGB(245, 247, 250),
        .highlight_bg = RGB(43, 68, 108),
        .highlight_underline = RGB(97, 166, 250),
        .normal_underline = RGB(154, 161, 173),
        .caret = RGB(97, 166, 250),
    };
  }
  return {
      .background = RGB(255, 255, 255),
      .border = RGB(191, 196, 207),
      .text = RGB(26, 26, 31),
      .highlight_bg = RGB(225, 233, 252),
      .highlight_underline = RGB(38, 99, 235),
      .normal_underline = RGB(147, 153, 163),
      .caret = RGB(38, 99, 235),
  };
}

bool IsDarkThemeEnabled() {
  DWORD apps_use_light_theme = 1;
  DWORD data_size = sizeof(apps_use_light_theme);
  const LSTATUS status = ::RegGetValueW(
      HKEY_CURRENT_USER, kPersonalizeRegPath, kAppsUseLightThemeValue,
      RRF_RT_REG_DWORD, nullptr, &apps_use_light_theme, &data_size);
  if (status != ERROR_SUCCESS) {
    return false;
  }
  return apps_use_light_theme == 0;
}

void TryEnableRoundedCorners(HWND hwnd) {
  if (hwnd == nullptr) {
    return;
  }
  using DwmSetWindowAttributeFunc = HRESULT(WINAPI*)(HWND, DWORD, LPCVOID,
                                                     DWORD);
  wil::unique_hmodule dwmapi(
      ::LoadLibraryExW(L"dwmapi.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32));
  if (!dwmapi.is_valid()) {
    return;
  }
  auto* set_attr = reinterpret_cast<DwmSetWindowAttributeFunc>(
      ::GetProcAddress(dwmapi.get(), "DwmSetWindowAttribute"));
  if (set_attr == nullptr) {
    return;
  }
  const DWORD preference = kDwmwcpRoundSmall;
  (void)set_attr(hwnd, kDwmwaWindowCornerPreference, &preference,
                 sizeof(preference));
}

CRect ToCRect(const Rect& rect) {
  return CRect(rect.Left(), rect.Top(), rect.Right(), rect.Bottom());
}

void FillSolidRect(HDC dc, const RECT* rect, COLORREF color) {
  const COLORREF old_color = ::SetBkColor(dc, color);
  if (old_color != CLR_INVALID) {
    ::ExtTextOut(dc, 0, 0, ETO_OPAQUE, rect, nullptr, 0, nullptr);
    ::SetBkColor(dc, old_color);
  }
}

void FillRoundedRect(HDC dc, const Rect& rect, int radius, COLORREF color) {
  if (rect.IsRectEmpty()) {
    return;
  }
  wil::unique_select_object old_pen =
      wil::SelectObject(dc, ::GetStockObject(NULL_PEN));
  wil::unique_select_object old_brush =
      wil::SelectObject(dc, ::GetStockObject(DC_BRUSH));
  ::SetDCBrushColor(dc, color);
  const int diameter = std::max(0, radius * 2);
  // GDI RoundRect excludes the right/bottom edge with NULL_PEN, so extend by 1.
  ::RoundRect(dc, rect.Left(), rect.Top(), rect.Right() + 1, rect.Bottom() + 1,
              diameter, diameter);
}

void DrawBorderRect(HDC dc, const CRect& rect, int border_width,
                    COLORREF color) {
  ::SetDCBrushColor(dc, color);
  HBRUSH brush = static_cast<HBRUSH>(::GetStockObject(DC_BRUSH));
  CRect frame = rect;
  const int count = std::max(1, border_width);
  for (int i = 0; i < count && !frame.IsRectEmpty(); ++i) {
    ::FrameRect(dc, &frame, brush);
    frame.DeflateRect(1, 1);
  }
}

}  // namespace

PreeditWindow::PreeditWindow(TextRenderer* text_renderer)
    : dpi_(::GetDpiForSystem()),
      text_renderer_(text_renderer),
      dark_theme_(IsDarkThemeEnabled()),
      metrics_changed_(false) {}

PreeditWindow::~PreeditWindow() = default;

LRESULT PreeditWindow::OnCreate(LPCREATESTRUCT /*create_struct*/) {
  dark_theme_ = IsDarkThemeEnabled();
  TryEnableRoundedCorners(this->m_hWnd);
  return 0;
}

void PreeditWindow::OnDestroy() {
  // PostQuitMessage may stop the message loop even though other
  // windows are not closed. WindowManager should close these windows
  // before process termination.
  ::PostQuitMessage(0);
}

BOOL PreeditWindow::OnEraseBkgnd(HDC /*dc*/) {
  // All pixels in the client area are painted in DoPaint.
  return TRUE;
}

void PreeditWindow::OnGetMinMaxInfo(MINMAXINFO* min_max_info) {
  min_max_info->ptMinTrackSize.x = 1;
  min_max_info->ptMinTrackSize.y = 1;
  SetMsgHandled(TRUE);
}

void PreeditWindow::OnSettingChange(UINT uFlags, LPCTSTR lpszSection) {
  bool theme_updated = false;
  if (lpszSection != nullptr &&
      ::_wcsicmp(lpszSection, kImmersiveColorSetSection) == 0) {
    theme_updated = RefreshTheme();
  } else if (uFlags == 0) {
    theme_updated = RefreshTheme();
  }

  switch (uFlags) {
    case 0x1049:  // = SPI_SETCLEARTYPE
    case SPI_SETFONTSMOOTHING:
    case SPI_SETFONTSMOOTHINGCONTRAST:
    case SPI_SETFONTSMOOTHINGORIENTATION:
    case SPI_SETFONTSMOOTHINGTYPE:
    case SPI_SETNONCLIENTMETRICS:
      metrics_changed_ = true;
      break;
    default:
      break;
  }

  if (theme_updated && this->IsWindow()) {
    this->Invalidate(FALSE);
  }
}

void PreeditWindow::OnPaint(HDC dc) {
  CRect client_rect;
  this->GetClientRect(&client_rect);

  wil::unique_hdc_paint paint_dc;
  if (dc == nullptr) {
    paint_dc = wil::BeginPaint(this->m_hWnd);
  }
  HDC target_dc = paint_dc.is_valid() ? paint_dc.get() : dc;
  if (target_dc == nullptr || client_rect.IsRectEmpty()) {
    return;
  }

  // Render to an off-screen bitmap first to avoid flicker/tearing.
  wil::unique_hdc memdc(::CreateCompatibleDC(target_dc));
  wil::unique_hbitmap bitmap(::CreateCompatibleBitmap(
      target_dc, client_rect.Width(), client_rect.Height()));
  wil::unique_select_object old_bitmap =
      wil::SelectObject(memdc.get(), bitmap.get());
  DoPaint(memdc.get(), client_rect);
  ::BitBlt(target_dc, client_rect.left, client_rect.top, client_rect.Width(),
           client_rect.Height(), memdc.get(), 0, 0, SRCCOPY);
}

void PreeditWindow::OnPrintClient(HDC dc, UINT /*uFlags*/) { OnPaint(dc); }

void PreeditWindow::UpdateDpi(uint32_t dpi) {
  if (dpi == 0 || dpi == dpi_) {
    return;
  }
  dpi_ = dpi;
}

void PreeditWindow::UpdateLayout(const commands::Preedit& preedit) {
  preedit_ = preedit;
  if (metrics_changed_ && text_renderer_ != nullptr) {
    text_renderer_->OnThemeChanged();
    metrics_changed_ = false;
  }

  auto measure_text = [this](absl::string_view utf8_text) -> Size {
    if (text_renderer_ == nullptr || utf8_text.empty()) {
      return Size(0, 0);
    }
    const std::wstring wide = mozc::win32::Utf8ToWide(utf8_text);
    return text_renderer_->MeasureString(TextRenderer::FONTSET_PREEDIT, wide);
  };

  layout_ = ComputePreeditLayout(preedit_, measure_text, dpi_);
  if (this->IsWindow()) {
    this->Invalidate(FALSE);
  }
}

Size PreeditWindow::GetLayoutSize() const { return layout_.window_size; }

bool PreeditWindow::RefreshTheme() {
  const bool next_dark = IsDarkThemeEnabled();
  if (next_dark == dark_theme_) {
    return false;
  }
  dark_theme_ = next_dark;
  return true;
}

void PreeditWindow::DoPaint(HDC dc, const CRect& client_rect) {
  const PreeditThemeColors colors = GetThemeColors(dark_theme_);
  ::SetBkMode(dc, TRANSPARENT);

  FillSolidRect(dc, &client_rect, colors.background);
  DrawBorderRect(dc, client_rect, layout_.metrics.border_width, colors.border);

  const int saved_dc = ::SaveDC(dc);
  if (!layout_.clip_rect.IsRectEmpty()) {
    ::IntersectClipRect(dc, layout_.clip_rect.Left(), layout_.clip_rect.Top(),
                        layout_.clip_rect.Right(), layout_.clip_rect.Bottom());
  }

  const int highlight_radius = std::max(
      2, static_cast<int>(std::lround(3.0 * GetDPIScalingFactor(dpi_))));

  std::vector<TextRenderingInfo> text_list;
  text_list.reserve(layout_.segments.size());

  for (const PreeditSegmentLayout& seg : layout_.segments) {
    if (seg.annotation == commands::Preedit::Segment::HIGHLIGHT &&
        !seg.highlight_rect.IsRectEmpty()) {
      FillRoundedRect(dc, seg.highlight_rect, highlight_radius,
                      colors.highlight_bg);
    }

    if (!seg.underline_rect.IsRectEmpty()) {
      const CRect underline_crect = ToCRect(seg.underline_rect);
      const COLORREF underline_color =
          seg.annotation == commands::Preedit::Segment::HIGHLIGHT
              ? colors.highlight_underline
              : colors.normal_underline;
      FillSolidRect(dc, &underline_crect, underline_color);
    }

    if (!seg.text.empty() && !seg.text_rect.IsRectEmpty()) {
      text_list.emplace_back(mozc::win32::Utf8ToWide(seg.text), seg.text_rect);
    }
  }

  if (layout_.show_caret && !layout_.caret_rect.IsRectEmpty()) {
    const CRect caret_crect = ToCRect(layout_.caret_rect);
    FillSolidRect(dc, &caret_crect, colors.caret);
  }

  if (saved_dc != 0) {
    ::RestoreDC(dc, saved_dc);
  }

  if (text_renderer_ != nullptr && !text_list.empty()) {
    const Rect bounds(0, 0, client_rect.Width(), client_rect.Height());
    text_renderer_->RenderTextListWithColor(
        dc, text_list, TextRenderer::FONTSET_PREEDIT, colors.text, bounds,
        layout_.clip_rect);
  }
}

}  // namespace win32
}  // namespace renderer
}  // namespace mozc
