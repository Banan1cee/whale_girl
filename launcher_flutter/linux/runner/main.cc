#include "my_application.h"
#include "theme_loader.h"

#ifdef WHALE_WEBKIT_GTK
#include <gmodule.h>

RegisterThemes register_web_themes = nullptr;

static bool load_webkit_module() {
  g_autofree gchar* executable = g_file_read_link("/proc/self/exe", nullptr);
  if (!executable) return false;
  g_autofree gchar* dir = g_path_get_dirname(executable);
  g_autofree gchar* path = g_build_filename(
      dir, "lib", "libwhale_theme_webkit.so", nullptr);
  GModule* module = g_module_open(path, G_MODULE_BIND_LOCAL);
  if (!module) return false;
  gpointer symbol = nullptr;
  if (!g_module_symbol(module, "whale_register_theme_view", &symbol)) {
    g_module_close(module);
    return false;
  }
  g_module_make_resident(module);
  register_web_themes = reinterpret_cast<RegisterThemes>(symbol);
  return true;
}
#endif

static const char* web_theme_backend() {
#ifdef WHALE_NO_WEBVIEW
  return "0";
#else
  // 缺少辅助程序或沙箱不可用会导致 WebKit 中止整个进程。保留原生外观，
  // 绝不为了恢复第三方主题关闭沙箱。
  if (g_file_test("/etc/debian_version", G_FILE_TEST_EXISTS)) {
    if (!g_file_test("/usr/bin/bwrap", G_FILE_TEST_IS_EXECUTABLE) ||
        !g_file_test("/usr/bin/xdg-dbus-proxy", G_FILE_TEST_IS_EXECUTABLE)) {
      return "missing-sandbox";
    }
    gint status = -1;
    if (!g_spawn_command_line_sync(
            "/usr/bin/bwrap --ro-bind / / --unshare-user --unshare-pid -- /usr/bin/true",
            nullptr, nullptr, &status, nullptr) || status != 0) {
      return "blocked-sandbox";
    }
  }
#ifdef WHALE_WEBKIT_GTK
  return load_webkit_module() ? "webkitgtk" : "missing-runtime";
#else
  return "wpe";
#endif
#endif
}

int main(int argc, char** argv) {
  g_setenv("WHALE_LINUX_WEBVIEW", web_theme_backend(), TRUE);
  g_autoptr(MyApplication) app = my_application_new();
  return g_application_run(G_APPLICATION(app), argc, argv);
}
