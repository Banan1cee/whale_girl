# 0.7.0-beta.3 在插件注册时创建设备，直到 DLL 卸载才释放静态 D3D 上下文。
# 只改构建目录中的副本。升级或换用其他实现时保留上游文件和初始化顺序。
set(WHALE_LIFETIME_DIR "${CMAKE_CURRENT_LIST_DIR}")
function(whale_configure_webview_lifetime target capture output)
  set(manager "in_app_webview/in_app_webview_manager.cpp")
  set(view "custom_platform_view/custom_platform_view.cc")
  get_target_property(sources ${target} SOURCES)
  get_target_property(root ${target} SOURCE_DIR)
  set(manifest "${root}/../pubspec.yaml")
  if(NOT manager IN_LIST sources OR NOT view IN_LIST sources OR NOT EXISTS "${manifest}"
     OR NOT EXISTS "${root}/${manager}" OR NOT EXISTS "${root}/${view}")
    return()
  endif()
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
    "${root}/${manager}" "${root}/${view}" "${manifest}")
  file(STRINGS "${manifest}" version REGEX "^version:")
  if(NOT version STREQUAL "version: 0.7.0-beta.3")
    return()
  endif()

  # 此版本只在销毁视图时调用 Stop。采集池与事件须留在创建它们的线程上释放，
  # 否则绘制线程销毁采集池时会等待正在关闭引擎的窗口线程。
  set(stop "    StopInternal();\n  }\n\n  void TextureBridge::StopInternal()")
  string(FIND "${capture}" "${stop}" found)
  if(found LESS 0)
    return()
  endif()
  file(READ "${root}/${view}" view_source)
  set(unregister "texture_registrar_->UnregisterTexture(texture_id_, nullptr);")
  string(FIND "${view_source}" "${unregister}" found)
  if(found LESS 0)
    return()
  endif()
  file(READ "${root}/${manager}" original)
  set(header "#include \"in_app_webview_manager.h\"")
  set(create "if (string_equals(methodName, \"createInAppWebView\")) {")
  set(request "InAppWebView::createInAppWebViewEnv(hwnd, true,")
  set(callback "if (plugin && webViewEnv && webViewController && webViewCompositionController) {")
  set(release "windowWebViews.clear();")
  string(FIND "${original}" "    if (!rohelper_) {" start)
  string(FIND "${original}" "    windowClass_.lpszClassName =" end)
  if(start LESS 0 OR end LESS_EQUAL start)
    return()
  endif()
  foreach(marker IN ITEMS "${header}" "${create}" "${request}" "${callback}" "${release}")
    string(FIND "${original}" "${marker}" found)
    if(found LESS 0)
      return()
    endif()
  endforeach()

  # 保留上游的不支持设备检测。初始化块中的提前 return 只离开 lambda，
  # 仍由原来的 isSupported() 分支向 Dart 返回结果。
  math(EXPR length "${end} - ${start}")
  string(SUBSTRING "${original}" ${start} ${length} init)
  string(REPLACE "${init}" "    whale_theme::WatchWebViews(this);\n" adapted "${original}")
  string(REPLACE "${create}" "${create}
      if (!*whale_theme::webview_windows.at(this).open) {
        result->Error(\"whale.window_closed\", \"Window closing\");
        return;
      }
      [this]() {
        ${init}
        if (rohelper_ && compositor_ && !graphics_context_) {
          graphics_context_ = std::make_unique<GraphicsContext>(rohelper_.get());
          valid_ = graphics_context_->IsValid();
        }
      }();" adapted "${adapted}")
  string(REPLACE "${request}"
    "auto whaleOpen = whale_theme::webview_windows.at(this).open;
    whale_theme::webview_windows.at(this).Track(result_);
    ${request}" adapted "${adapted}")
  string(REPLACE "${callback}" "if (!*whaleOpen) return;
        if (!whale_theme::webview_windows.at(this).pending.erase(result_.get())) return;
        ${callback}" adapted "${adapted}")
  string(REPLACE "${release}" "${release}
    if (whale_theme::ForgetWebViews(this)) {
      valid_ = false;
      graphics_context_.reset();
    }" adapted "${adapted}")
  set(copy "${CMAKE_CURRENT_BINARY_DIR}/theme_webview_manager.cpp")
  # WM_CLOSE 可能被托盘拦截。WM_DESTROY 时纹理注册表和消息通道仍有效，
  # 等到引擎析构才关闭网页会访问已释放的通道。绑定头保持 ASCII 兼容 MSVC 代码页。
  string(REPLACE "${header}" "${header}\n#include \"theme_webview_lifetime.h\"" adapted "${adapted}")
  file(GENERATE OUTPUT "${copy}" CONTENT "${adapted}\n")
  # 纹理注销是异步的。绘制线程可能还在读取最后一帧，必须等注销完成再释放回调对象。
  set(view_copy "${CMAKE_CURRENT_BINARY_DIR}/theme_webview.cpp")
  string(REPLACE "${unregister}"
    "whale_theme::RetireTexture(texture_registrar_, texture_id_, std::move(flutter_texture_), std::move(texture_bridge_));"
    adapted_view "${view_source}")
  file(GENERATE OUTPUT "${view_copy}" CONTENT "#include \"theme_webview_texture.h\"\n${adapted_view}")
  list(REMOVE_ITEM sources "${manager}" "${view}")
  list(APPEND sources "${copy}" "${view_copy}")
  # 旧主题的异步响应可能晚于析构。必须在回调接触 this 之前失效，
  # 否则重复切换主题会向已释放的 UserContentController 执行脚本。
  set(web "in_app_webview/in_app_webview.cpp")
  if(web IN_LIST sources)
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${root}/${web}")
    file(READ "${root}/${web}" web_source)
    set(send "channelDelegate->onCallJsHandler(handlerName, std::move(data), std::move(callback));")
    set(destroy "InAppWebView::~InAppWebView()\n  {")
    foreach(marker IN ITEMS "${send}" "${destroy}")
      string(FIND "${web_source}" "${marker}" found)
      if(found LESS 0)
        message(FATAL_ERROR "Check WebView2 JavaScript reply lifetime in ${web}")
      endif()
    endforeach()
    string(REPLACE "${send}" "whale_theme::WebViewReplies::Bind(this, *callback);\n          ${send}"
      web_source "${web_source}")
    string(REPLACE "${destroy}" "${destroy}\n    whale_theme::WebViewReplies::Retire(this);"
      web_source "${web_source}")
    set(web_copy "${CMAKE_CURRENT_BINARY_DIR}/theme_js_replies.cpp")
    file(GENERATE OUTPUT "${web_copy}" CONTENT "#include \"theme_webview_replies.h\"\n${web_source}")
    list(REMOVE_ITEM sources "${web}")
    list(APPEND sources "${web_copy}")
  endif()
  set_property(TARGET ${target} PROPERTY SOURCES "${sources}")
  target_include_directories(${target} PRIVATE
    "${root}/in_app_webview" "${root}/custom_platform_view" "${WHALE_LIFETIME_DIR}")
  string(REPLACE "${stop}" "    StopInternal();
    if (capture_item_) {
      capture_item_->remove_Closed(on_closed_token_);
      capture_item_ = nullptr;
    }
    capture_session_ = nullptr;
    frame_pool_ = nullptr;
    last_frame_ = nullptr;
  }

  void TextureBridge::StopInternal()" updated "${capture}")
  set(${output} "${updated}" PARENT_SCOPE)
endfunction()
