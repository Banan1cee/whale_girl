#pragma once

#include <windows.graphics.capture.h>
#include <wrl/client.h>

namespace whale_theme {

// IGraphicsCaptureSession5 only ships in newer SDKs. Use its public WinRT ABI
// so the launcher can still build with the 22621 SDK and run on older Windows.
// https://learn.microsoft.com/uwp/api/windows.graphics.capture.graphicscapturesession.minupdateinterval
struct __declspec(uuid("67C0EA62-1F85-5061-925A-239BE0AC09CB"))
    CaptureInterval : IInspectable {
  virtual HRESULT STDMETHODCALLTYPE get_MinUpdateInterval(
      ABI::Windows::Foundation::TimeSpan* value) = 0;
  virtual HRESULT STDMETHODCALLTYPE put_MinUpdateInterval(
      ABI::Windows::Foundation::TimeSpan value) = 0;
};

// WGC uses 100 ns ticks. Preserve fractional milliseconds on high refresh
// displays. This is a capture hint, never an instruction to synthesize frames.
constexpr long long IntervalForRefreshRate(DWORD rate) {
  if (rate < 30 || rate > 1000) return 0;
  return 10000000LL / (rate > 480 ? 480 : rate);
}

static_assert(IntervalForRefreshRate(30) == 333333);
static_assert(IntervalForRefreshRate(60) == 166666);
static_assert(IntervalForRefreshRate(120) == 83333);
static_assert(IntervalForRefreshRate(240) == 41666);
static_assert(IntervalForRefreshRate(480) == 20833);
static_assert(IntervalForRefreshRate(600) == 20833);

inline void ConfigureWebViewFrames(IInspectable* session) noexcept {
  Microsoft::WRL::ComPtr<CaptureInterval> interval;
  if (!session || FAILED(session->QueryInterface(IID_PPV_ARGS(&interval)))) return;
  DEVMODEW display{};
  display.dmSize = static_cast<WORD>(sizeof(display));
  if (!EnumDisplaySettingsW(nullptr, ENUM_CURRENT_SETTINGS, &display)) return;
  const auto ticks = IntervalForRefreshRate(display.dmDisplayFrequency);
  ABI::Windows::Foundation::TimeSpan current{};
  if (ticks && SUCCEEDED(interval->get_MinUpdateInterval(&current)) &&
      current.Duration > ticks) {
    // This is a hint on the WebView visual only. StartCapture must still run
    // if the driver or OS rejects it.
    interval->put_MinUpdateInterval({ticks});
  }
}

}  // namespace whale_theme
