#pragma once

#include <functional>
#include <map>
#include <memory>
#include <optional>

#include "theme_window_messages.h"

namespace whale_theme {

using WebViewManager = flutter_inappwebview_plugin::InAppWebViewManager;

struct WindowBinding {
  int delegate;
  std::shared_ptr<bool> open;
  std::map<const void*, std::function<void()>> pending;

  template <class Result>
  void Track(const std::shared_ptr<Result>& result) {
    pending.emplace(result.get(), [result] {
      result->Error("whale.window_closed", "Window closing");
    });
  }

  void Cancel() {
    *open = false;
    // Reply before child windows and the engine messenger go away. A late
    // WebView2 callback sees the closed flag and never replies twice.
    auto replies = std::move(pending);
    for (auto& entry : replies) entry.second();
  }
};

// Window messages and WebView2 callbacks run on the Flutter platform thread.
// A late callback can check the flag without touching the destroyed manager.
inline std::map<WebViewManager*, WindowBinding> webview_windows;

inline void WatchWebViews(WebViewManager* manager) {
  auto open = std::make_shared<bool>(true);
  auto delegate = manager->plugin->registrar->RegisterTopLevelWindowProcDelegate(
      [manager, open](HWND, UINT message, WPARAM, LPARAM) -> std::optional<LRESULT> {
        // WM_CLOSE can be cancelled. At WM_DESTROY the messenger and texture
        // registrar can still service callbacks triggered by closing a view.
        if (*open && (message == kClosingWindow || message == WM_DESTROY)) {
          webview_windows.at(manager).Cancel();
        }
        if (message == WM_DESTROY) {
          manager->webViews.clear();
          manager->keepAliveWebViews.clear();
          manager->windowWebViews.clear();
        }
        return std::nullopt;
      });
  webview_windows.emplace(manager, WindowBinding{delegate, std::move(open), {}});
}

inline bool ForgetWebViews(WebViewManager* manager) {
  const auto it = webview_windows.find(manager);
  if (it == webview_windows.end()) return false;
  *it->second.open = false;
  manager->plugin->registrar->UnregisterTopLevelWindowProcDelegate(it->second.delegate);
  webview_windows.erase(it);
  return webview_windows.empty();
}

}  // namespace whale_theme
