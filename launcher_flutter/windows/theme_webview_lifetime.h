#pragma once

#include <map>
#include <memory>
#include <optional>

namespace whale_theme {

using WebViewManager = flutter_inappwebview_plugin::InAppWebViewManager;

struct WindowBinding {
  int delegate;
  std::shared_ptr<bool> open;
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
        if (message == WM_DESTROY && *open) {
          *open = false;
          manager->webViews.clear();
          manager->keepAliveWebViews.clear();
          manager->windowWebViews.clear();
        }
        return std::nullopt;
      });
  webview_windows.emplace(manager, WindowBinding{delegate, std::move(open)});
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
