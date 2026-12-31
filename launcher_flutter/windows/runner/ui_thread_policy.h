#pragma once

#include <utility>

namespace whale_theme {

// WebView2 首次启动会占用平台线程。Flutter 3.50 可让 Dart 帧继续运行，
// 后续引擎若移除此选项，沿用 SDK 默认调度，不影响其他平台的主题实现。
template <class Project,
          class Policy = decltype(std::declval<Project&>().ui_thread_policy())>
auto PreferSeparateUiThread(Project* project)
    -> decltype(project->set_ui_thread_policy(Policy::RunOnSeparateThread)) {
  project->set_ui_thread_policy(Policy::RunOnSeparateThread);
}

inline void PreferSeparateUiThread(void*) {}

}  // namespace whale_theme
