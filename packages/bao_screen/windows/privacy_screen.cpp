#include "privacy_screen.h"

#include <wincodec.h>
#include <wrl/client.h>

#include <algorithm>
#include <cmath>
#include <vector>

namespace bao_screen {

namespace {

using Microsoft::WRL::ComPtr;

constexpr wchar_t kOverlayClassName[] = L"BaoScreenPrivacyOverlayClass";
constexpr UINT_PTR kTimerPreviewAutoHide = 0xBA50;
constexpr UINT kPreviewAutoHideMs = 15000;

#ifndef WDA_EXCLUDEFROMCAPTURE
#define WDA_EXCLUDEFROMCAPTURE 0x00000011
#endif

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) return {};
  const int len = MultiByteToWideChar(
      CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
  if (len <= 0) return {};
  std::wstring out(static_cast<size_t>(len), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()),
                      out.data(), len);
  return out;
}

BOOL CALLBACK CollectMonitorRectsProc(HMONITOR /*monitor*/,
                                      HDC /*hdc*/,
                                      LPRECT rect,
                                      LPARAM lparam) {
  if (rect && lparam) {
    auto* rects = reinterpret_cast<std::vector<RECT>*>(lparam);
    rects->push_back(*rect);
  }
  return TRUE;
}

}  // namespace

PrivacyScreenOverlay::PrivacyScreenOverlay() = default;

PrivacyScreenOverlay::~PrivacyScreenOverlay() { Hide(); }

bool PrivacyScreenOverlay::IsSupported() {
  using RtlGetVersionFn = LONG(WINAPI*)(OSVERSIONINFOW*);
  HMODULE ntdll = GetModuleHandleW(L"ntdll.dll");
  if (!ntdll) return false;
  auto fn =
      reinterpret_cast<RtlGetVersionFn>(GetProcAddress(ntdll, "RtlGetVersion"));
  if (!fn) return false;
  OSVERSIONINFOW info = {};
  info.dwOSVersionInfoSize = sizeof(info);
  if (fn(&info) != 0) return false;
  // WDA_EXCLUDEFROMCAPTURE was introduced in Windows 10 version 2004 (build 19041).
  return info.dwMajorVersion > 10 ||
         (info.dwMajorVersion == 10 && info.dwBuildNumber >= 19041);
}

bool PrivacyScreenOverlay::Show(const PrivacyScreenOptions& options,
                                std::function<void()> on_preview_dismissed) {
  if (!IsSupported()) {
    Hide();
    return false;
  }

  HINSTANCE hinst = GetModuleHandleW(nullptr);
  if (!class_registered_) {
    WNDCLASSEXW wc = {};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = &PrivacyScreenOverlay::OverlayWndProc;
    wc.hInstance = hinst;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.lpszClassName = kOverlayClassName;
    if (RegisterClassExW(&wc) || GetLastError() == ERROR_CLASS_ALREADY_EXISTS) {
      class_registered_ = true;
    } else {
      return false;
    }
  }

  Hide();
  options_ = options;
  on_preview_dismissed_ = std::move(on_preview_dismissed);

  if (options_.mode == "image" && !options_.image_path.empty()) {
    LoadImageBitmap(options_.image_path);
  }

  std::vector<RECT> monitor_rects;
  EnumDisplayMonitors(nullptr, nullptr, CollectMonitorRectsProc,
                      reinterpret_cast<LPARAM>(&monitor_rects));
  if (monitor_rects.empty()) {
    RECT primary = {0, 0, GetSystemMetrics(SM_CXSCREEN),
                    GetSystemMetrics(SM_CYSCREEN)};
    if (primary.right > 0 && primary.bottom > 0) {
      monitor_rects.push_back(primary);
    }
  }
  if (monitor_rects.empty()) {
    ClearImageBitmap();
    return false;
  }

  const DWORD ex_style =
      options_.preview
          ? (WS_EX_TOPMOST | WS_EX_LAYERED | WS_EX_TOOLWINDOW)
          : (WS_EX_TOPMOST | WS_EX_TRANSPARENT | WS_EX_LAYERED |
             WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW);

  for (const auto& rc : monitor_rects) {
    const int width = rc.right - rc.left;
    const int height = rc.bottom - rc.top;
    if (width <= 0 || height <= 0) continue;

    HWND hwnd = CreateWindowExW(
        ex_style, kOverlayClassName, L"BaoCode Privacy Screen", WS_POPUP,
        rc.left, rc.top, width, height, nullptr, nullptr, hinst, this);
    if (!hwnd) {
      Hide();
      return false;
    }

    SetLayeredWindowAttributes(hwnd, 0, 255, LWA_ALPHA);

    // Must exclude from capture before showing so remote capture never sees
    // the curtain. If the OS refuses exclusion, abort rather than blinding
    // the remote session.
    if (!SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE)) {
      DestroyWindow(hwnd);
      Hide();
      return false;
    }

    windows_.push_back(hwnd);
  }

  if (windows_.empty()) {
    ClearImageBitmap();
    return false;
  }

  for (size_t i = 0; i < windows_.size(); ++i) {
    HWND hwnd = windows_[i];
    ShowWindow(hwnd, options_.preview ? SW_SHOW : SW_SHOWNOACTIVATE);
    SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE |
                     (options_.preview ? 0 : SWP_NOACTIVATE));
    InvalidateRect(hwnd, nullptr, TRUE);
    UpdateWindow(hwnd);
  }

  if (options_.preview && !windows_.empty()) {
    SetForegroundWindow(windows_.front());
    SetTimer(windows_.front(), kTimerPreviewAutoHide, kPreviewAutoHideMs,
             nullptr);
  }

  return true;
}

void PrivacyScreenOverlay::Hide() {
  for (HWND hwnd : windows_) {
    if (hwnd) {
      KillTimer(hwnd, kTimerPreviewAutoHide);
      DestroyWindow(hwnd);
    }
  }
  windows_.clear();
  on_preview_dismissed_ = nullptr;
  ClearImageBitmap();
}

void PrivacyScreenOverlay::ClearImageBitmap() {
  if (image_bitmap_) {
    DeleteObject(image_bitmap_);
    image_bitmap_ = nullptr;
  }
  image_width_ = 0;
  image_height_ = 0;
}

bool PrivacyScreenOverlay::LoadImageBitmap(const std::string& utf8_path) {
  ClearImageBitmap();
  const std::wstring wide_path = Utf8ToWide(utf8_path);
  if (wide_path.empty()) return false;

  const HRESULT com_hr = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  const bool com_init_here = SUCCEEDED(com_hr);

  bool ok = false;
  {
    ComPtr<IWICImagingFactory> factory;
    if (SUCCEEDED(CoCreateInstance(CLSID_WICImagingFactory, nullptr,
                                   CLSCTX_INPROC_SERVER,
                                   IID_PPV_ARGS(&factory))) &&
        factory) {
      ComPtr<IWICBitmapDecoder> decoder;
      if (SUCCEEDED(factory->CreateDecoderFromFilename(
              wide_path.c_str(), nullptr, GENERIC_READ,
              WICDecodeMetadataCacheOnLoad, &decoder)) &&
          decoder) {
        ComPtr<IWICBitmapFrameDecode> frame;
        if (SUCCEEDED(decoder->GetFrame(0, &frame)) && frame) {
          ComPtr<IWICFormatConverter> converter;
          if (SUCCEEDED(factory->CreateFormatConverter(&converter)) &&
              converter &&
              SUCCEEDED(converter->Initialize(
                  frame.Get(), GUID_WICPixelFormat32bppBGRA,
                  WICBitmapDitherTypeNone, nullptr, 0.0,
                  WICBitmapPaletteTypeCustom))) {
            UINT w = 0;
            UINT h = 0;
            if (SUCCEEDED(converter->GetSize(&w, &h)) && w > 0 && h > 0 &&
                w <= 16384 && h <= 16384) {
              BITMAPINFO bmi = {};
              bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
              bmi.bmiHeader.biWidth = static_cast<LONG>(w);
              bmi.bmiHeader.biHeight = -static_cast<LONG>(h);  // top-down
              bmi.bmiHeader.biPlanes = 1;
              bmi.bmiHeader.biBitCount = 32;
              bmi.bmiHeader.biCompression = BI_RGB;

              void* bits = nullptr;
              HDC screen_dc = GetDC(nullptr);
              HBITMAP dib = CreateDIBSection(screen_dc, &bmi, DIB_RGB_COLORS,
                                             &bits, nullptr, 0);
              ReleaseDC(nullptr, screen_dc);

              if (dib && bits) {
                const UINT stride = w * 4;
                const UINT buffer_size = stride * h;
                if (SUCCEEDED(converter->CopyPixels(
                        nullptr, stride, buffer_size,
                        static_cast<BYTE*>(bits)))) {
                  image_bitmap_ = dib;
                  image_width_ = static_cast<int>(w);
                  image_height_ = static_cast<int>(h);
                  ok = true;
                } else {
                  DeleteObject(dib);
                }
              }
            }
          }
        }
      }
    }
  }

  if (com_init_here) {
    CoUninitialize();
  }
  return ok;
}

void PrivacyScreenOverlay::PaintWindow(HWND hwnd) {
  PAINTSTRUCT ps = {};
  HDC hdc = BeginPaint(hwnd, &ps);
  if (!hdc) return;

  RECT rc = {};
  GetClientRect(hwnd, &rc);
  const int w = rc.right - rc.left;
  const int h = rc.bottom - rc.top;

  HBRUSH bg_brush = CreateSolidBrush(RGB(11, 13, 18));
  FillRect(hdc, &rc, bg_brush);
  DeleteObject(bg_brush);

  if (image_bitmap_ && image_width_ > 0 && image_height_ > 0 && w > 0 &&
      h > 0) {
    HDC mem_dc = CreateCompatibleDC(hdc);
    HGDIOBJ old_bmp = SelectObject(mem_dc, image_bitmap_);
    SetStretchBltMode(hdc, HALFTONE);
    SetBrushOrgEx(hdc, 0, 0, nullptr);

    const double sx = static_cast<double>(w) / static_cast<double>(image_width_);
    const double sy =
        static_cast<double>(h) / static_cast<double>(image_height_);
    const double scale =
        (options_.fit == "contain") ? std::min(sx, sy) : std::max(sx, sy);
    const int draw_w = std::max(1, static_cast<int>(std::lround(image_width_ * scale)));
    const int draw_h = std::max(1, static_cast<int>(std::lround(image_height_ * scale)));
    const int dx = (w - draw_w) / 2;
    const int dy = (h - draw_h) / 2;

    StretchBlt(hdc, dx, dy, draw_w, draw_h, mem_dc, 0, 0, image_width_,
               image_height_, SRCCOPY);
    SelectObject(mem_dc, old_bmp);
    DeleteDC(mem_dc);
  } else {
    SetBkMode(hdc, TRANSPARENT);

    // Draw BaoCode rounded squircle emblem + golden pixel mascot logo (56x42 grid)
    const int badge_size = 96;
    const int bx = (w - badge_size) / 2;
    const int by = h / 2 - 148;
    HBRUSH badge_bg = CreateSolidBrush(RGB(16, 19, 27));
    HPEN badge_pen = CreatePen(PS_SOLID, 1, RGB(96, 78, 42));
    HGDIOBJ old_brush = SelectObject(hdc, badge_bg);
    HGDIOBJ old_pen = SelectObject(hdc, badge_pen);
    RoundRect(hdc, bx, by, bx + badge_size, by + badge_size, 24, 24);
    SelectObject(hdc, old_brush);
    SelectObject(hdc, old_pen);
    DeleteObject(badge_bg);
    DeleteObject(badge_pen);

    // BaoCode pixel logo blocks from assets/branding/logo.svg (viewBox 56x42)
    static const RECT kLogoRects[] = {
        {14, 0, 42, 7},   // top crown
        {7, 7, 14, 14},   // upper-left
        {42, 7, 49, 14},  // upper-right
        {0, 14, 7, 35},   // left ear
        {49, 14, 56, 35}, // right ear
        {14, 21, 22, 28}, // left eye
        {35, 21, 43, 28}, // right eye
        {7, 35, 49, 42},  // bottom chin
    };
    const int logo_w = 56;
    const int logo_h = 42;
    const int ox = bx + (badge_size - logo_w) / 2;
    const int oy = by + (badge_size - logo_h) / 2;
    HBRUSH gold_brush = CreateSolidBrush(RGB(255, 214, 102));
    for (const auto& r : kLogoRects) {
      RECT dst = {ox + r.left, oy + r.top, ox + r.right, oy + r.bottom};
      FillRect(hdc, &dst, gold_brush);
    }
    DeleteObject(gold_brush);

    const std::wstring title =
        options_.title.empty() ? L"Privacy Screen Active" : Utf8ToWide(options_.title);
    const std::wstring subtitle =
        options_.subtitle.empty()
            ? L"Remote session in progress — local screen is hidden"
            : Utf8ToWide(options_.subtitle);

    HFONT brand_font = CreateFontW(
        -13, 0, 0, 0, FW_SEMIBOLD, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
        OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
        FIXED_PITCH | FF_MODERN, L"Consolas");
    HFONT title_font = CreateFontW(
        -34, 0, 0, 0, FW_SEMIBOLD, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
        OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
        DEFAULT_PITCH | FF_SWISS, L"Segoe UI");
    HFONT subtitle_font = CreateFontW(
        -18, 0, 0, 0, FW_NORMAL, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
        OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
        DEFAULT_PITCH | FF_SWISS, L"Segoe UI");

    HGDIOBJ old_font = SelectObject(hdc, brand_font);
    SetTextColor(hdc, RGB(248, 214, 128));
    RECT brand_rc = {48, h / 2 - 38, w - 48, h / 2 - 14};
    DrawTextW(hdc, L"BAOCODE PRIVACY SHIELD", -1, &brand_rc,
              DT_CENTER | DT_VCENTER | DT_SINGLELINE);

    SelectObject(hdc, title_font);
    SetTextColor(hdc, RGB(245, 247, 252));
    RECT title_rc = {48, h / 2 - 6, w - 48, h / 2 + 42};
    DrawTextW(hdc, title.c_str(), -1, &title_rc,
              DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);

    SelectObject(hdc, subtitle_font);
    SetTextColor(hdc, RGB(158, 168, 188));
    RECT sub_rc = {48, h / 2 + 48, w - 48, h / 2 + 80};
    DrawTextW(hdc, subtitle.c_str(), -1, &sub_rc,
              DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);

    SelectObject(hdc, old_font);
    DeleteObject(brand_font);
    DeleteObject(title_font);
    DeleteObject(subtitle_font);
  }

  if (!options_.escape_hint.empty()) {
    const std::wstring hint = Utf8ToWide(options_.escape_hint);
    HFONT hint_font = CreateFontW(
        -15, 0, 0, 0, FW_MEDIUM, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
        OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
        DEFAULT_PITCH | FF_SWISS, L"Segoe UI");
    HGDIOBJ old_font = SelectObject(hdc, hint_font);
    SetBkMode(hdc, TRANSPARENT);
    SetTextColor(hdc, RGB(196, 202, 214));
    RECT hint_rc = {48, h - 64, w - 48, h - 28};
    DrawTextW(hdc, hint.c_str(), -1, &hint_rc,
              DT_CENTER | DT_VCENTER | DT_SINGLELINE | DT_END_ELLIPSIS);
    SelectObject(hdc, old_font);
    DeleteObject(hint_font);
  }

  EndPaint(hwnd, &ps);
}

LRESULT CALLBACK PrivacyScreenOverlay::OverlayWndProc(HWND hwnd,
                                                      UINT msg,
                                                      WPARAM wparam,
                                                      LPARAM lparam) {
  if (msg == WM_NCCREATE) {
    auto* cs = reinterpret_cast<CREATESTRUCTW*>(lparam);
    SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                      reinterpret_cast<LONG_PTR>(cs->lpCreateParams));
    return DefWindowProcW(hwnd, msg, wparam, lparam);
  }

  auto* self = reinterpret_cast<PrivacyScreenOverlay*>(
      GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  if (!self) {
    return DefWindowProcW(hwnd, msg, wparam, lparam);
  }

  if (msg == WM_PAINT) {
    self->PaintWindow(hwnd);
    return 0;
  }

  if (self->options_.preview) {
    if (msg == WM_LBUTTONDOWN || msg == WM_RBUTTONDOWN ||
        (msg == WM_KEYDOWN && wparam == VK_ESCAPE) ||
        (msg == WM_TIMER && wparam == kTimerPreviewAutoHide)) {
      auto cb = std::move(self->on_preview_dismissed_);
      self->Hide();
      if (cb) cb();
      return 0;
    }
  }

  return DefWindowProcW(hwnd, msg, wparam, lparam);
}

}  // namespace bao_screen
