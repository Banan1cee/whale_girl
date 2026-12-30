#include <cassert>
#include <functional>
#include <memory>
#include <optional>
#include <vector>

#include "theme_webview_texture.h"

// 用可控回调重现关窗后仍有一帧等待绘制的情况，无需显卡和桌面会话。
using HWND = void*;
using UINT = unsigned;
using WPARAM = unsigned;
using LPARAM = long;
using LRESULT = long;
constexpr UINT WM_CLOSE = 0x10;
constexpr UINT WM_DESTROY = 2;

struct Registrar {
  std::function<std::optional<LRESULT>(HWND, UINT, WPARAM, LPARAM)> on_message;
  std::function<void()> on_release;

  int RegisterTopLevelWindowProcDelegate(decltype(on_message) callback) {
    on_message = callback;
    return 7;
  }
  void UnregisterTopLevelWindowProcDelegate(int id) {
    assert(id == 7);
    on_message = nullptr;
  }
  void UnregisterTexture(int64_t id, std::function<void()> callback) {
    assert(id == 8);
    on_release = callback;
  }
};

struct Plugin {
  Registrar* registrar;
};
namespace flutter_inappwebview_plugin {
struct InAppWebViewManager {
  Plugin* plugin;
  std::vector<int> webViews{1}, keepAliveWebViews{2}, windowWebViews{3};
};
}

#include "theme_webview_lifetime.h"

struct Bridge {
  bool& destroyed;
  bool stopped = false;
  void Stop() { stopped = true; }
  ~Bridge() { assert(stopped); destroyed = true; }
};

int main() {
  Registrar first, second;
  Plugin a{&first}, b{&second};
  whale_theme::WebViewManager main{&a}, other{&b};
  whale_theme::WatchWebViews(&main);
  whale_theme::WatchWebViews(&other);
  auto pending = whale_theme::webview_windows.at(&main).open;
  first.on_message(nullptr, WM_CLOSE, 0, 0);
  assert(*pending && !main.webViews.empty());
  first.on_message(nullptr, WM_DESTROY, 0, 0);
  assert(!*pending && main.webViews.empty() && main.keepAliveWebViews.empty()
         && main.windowWebViews.empty() && !other.webViews.empty());
  assert(!whale_theme::ForgetWebViews(&main) && !first.on_message);
  assert(whale_theme::ForgetWebViews(&other) && !second.on_message);

  bool destroyed = false;
  auto bridge = std::unique_ptr<Bridge>(new Bridge{destroyed});
  auto texture = std::make_unique<std::function<bool()>>(
      [capture = bridge.get()] { return capture->stopped; });
  auto raster = texture.get();
  whale_theme::RetireTexture(&first, 8, std::move(texture), std::move(bridge));
  assert(!destroyed && (*raster)());
  first.on_release();
  first.on_release = nullptr;
  assert(destroyed);
}
