#pragma once

#include <wpe/webkit.h>

// WPE 2.48 尚无页面主题色查询。按 WebKit 的“页面未指定颜色”语义回退，
// 不改变资源拦截、脚本桥接或页面渲染，也不改写 pub 缓存里的插件源码。
static inline gboolean webkit_web_view_get_theme_color(WebKitWebView*,
                                                        WebKitColor*) {
  return FALSE;
}
