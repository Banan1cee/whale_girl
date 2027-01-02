// Local HTML themes for distributions that ship WebKitGTK, e.g. Ubuntu 24.04.
// An ephemeral context per entry keeps custom schemes and documents isolated.
#include <flutter_linux/flutter_linux.h>
#include <webkit2/webkit2.h>

#include <map>
#include <memory>
#include <string>

#include "theme_input.h"
#include "theme_texture.h"

namespace {

constexpr char kChannel[] = "whale/desktop/web-themes";
constexpr char kBridge[] = R"JS(
  (() => {
    const bridge = window.webkit.messageHandlers.whaleTheme;
    Object.defineProperty(window, 'flutter_inappwebview', {
      value: Object.freeze({
        callHandler: (name, ...args) => {
          if (name !== 'whaleTheme') return Promise.reject(new Error('Unknown handler'));
          return bridge.postMessage(JSON.stringify(args));
        }
      })
    });
  })();
)JS";

void fail(FlMethodCall* call) {
  fl_method_call_respond_error(call, "web_theme", "WebKit theme operation failed",
                               nullptr, nullptr);
}

FlMethodResponse* finish(GObject* source, GAsyncResult* result) {
  return fl_method_channel_invoke_method_finish(FL_METHOD_CHANNEL(source),
                                                result, nullptr);
}

void resource_ready(GObject* source, GAsyncResult* result, gpointer data) {
  g_autoptr(WebKitURISchemeRequest) request = WEBKIT_URI_SCHEME_REQUEST(data);
  g_autoptr(FlMethodResponse) response = finish(source, result);
  FlValue* value = response ? fl_method_response_get_result(response, nullptr) : nullptr;
  if (value && fl_value_get_type(value) == FL_VALUE_TYPE_LIST &&
      fl_value_get_length(value) == 2) {
    auto* type = fl_value_get_list_value(value, 0);
    auto* bytes = fl_value_get_list_value(value, 1);
    if (fl_value_get_type(type) == FL_VALUE_TYPE_STRING &&
        fl_value_get_type(bytes) == FL_VALUE_TYPE_UINT8_LIST) {
      gsize size = fl_value_get_length(bytes);
      g_autoptr(GBytes) buffer = g_bytes_new(fl_value_get_uint8_list(bytes), size);
      g_autoptr(GInputStream) stream = g_memory_input_stream_new_from_bytes(buffer);
      webkit_uri_scheme_request_finish(request, stream, size,
                                       fl_value_get_string(type));
      return;
    }
  }
  g_autoptr(GError) denied =
      g_error_new_literal(G_IO_ERROR, G_IO_ERROR_PERMISSION_DENIED, "Unknown theme asset");
  webkit_uri_scheme_request_finish_error(request, denied);
}

struct PendingReply {
  WebKitScriptMessageReply* reply;
  JSCContext* context;
};

void reply_ready(GObject* source, GAsyncResult* result, gpointer data) {
  std::unique_ptr<PendingReply> pending(static_cast<PendingReply*>(data));
  g_autoptr(FlMethodResponse) response = finish(source, result);
  FlValue* value = response ? fl_method_response_get_result(response, nullptr) : nullptr;
  g_autoptr(JSCValue) answer = nullptr;
  if (value && fl_value_get_type(value) == FL_VALUE_TYPE_STRING) {
    answer = jsc_value_new_from_json(pending->context, fl_value_get_string(value));
  }
  if (answer) {
    webkit_script_message_reply_return_value(pending->reply, answer);
  } else {
    webkit_script_message_reply_return_error_message(pending->reply, "Theme request rejected");
  }
  g_object_unref(pending->context);
  webkit_script_message_reply_unref(pending->reply);
}

void script_finished(GObject* source, GAsyncResult* result, gpointer data) {
  g_autoptr(FlMethodCall) call = FL_METHOD_CALL(data);
  g_autoptr(JSCValue) value = webkit_web_view_evaluate_javascript_finish(
      WEBKIT_WEB_VIEW(source), result, nullptr);
  if (!value) return fail(call);
  g_autofree gchar* json = jsc_value_is_undefined(value)
                                 ? nullptr : jsc_value_to_json(value, 0);
  g_autoptr(FlValue) answer = fl_value_new_string(json ? json : "null");
  fl_method_call_respond_success(call, answer, nullptr);
}

struct Surface {
  FlMethodChannel* channel;
  FlTextureRegistrar* registrar;
  int64_t id;
  std::string entry;
  GtkWidget* window = nullptr;
  WebKitWebView* view = nullptr;
  FlTexture* texture = nullptr;
  guint frame = 0;
  bool active = true;
  bool interactive = false;
  bool registered = false;
  bool failed = false;

  Surface(FlMethodChannel* channel, FlTextureRegistrar* registrar,
          int64_t id, const char* entry)
      : channel(channel), registrar(registrar), id(id), entry(entry) {}

  ~Surface() {
    active = false;
    if (frame) g_source_remove(frame);
    if (view) {
      g_object_set_data(G_OBJECT(view), "whale-surface", nullptr);
      g_signal_handlers_disconnect_by_data(view, this);
      auto* content = webkit_web_view_get_user_content_manager(view);
      g_signal_handlers_disconnect_by_data(content, this);
      webkit_web_view_stop_loading(view);
    }
    if (window) {
      g_signal_handlers_disconnect_by_data(window, this);
      gtk_widget_destroy(window);
    }
    if (registered) fl_texture_registrar_unregister_texture(registrar, texture);
    g_clear_object(&texture);
  }

  void emit(const char* method, const char* value = nullptr,
            GAsyncReadyCallback callback = nullptr, gpointer data = nullptr) {
    g_autoptr(FlValue) args = fl_value_new_map();
    fl_value_set_string_take(args, "id", fl_value_new_int(id));
    if (value) fl_value_set_string_take(args, "value", fl_value_new_string(value));
    fl_method_channel_invoke_method(channel, method, args, nullptr, callback, data);
  }

  void schedule_frame() {
    if (!active || frame || failed) return;
    // Capture only dirty views. Hidden tabs and static wallpapers cost no ticks.
    frame = g_timeout_add(32, [](gpointer data) -> gboolean {
      auto* self = static_cast<Surface*>(data);
      self->frame = 0;
      if (self->active && theme_texture_update(
              self->texture, GTK_OFFSCREEN_WINDOW(self->window))) {
        fl_texture_registrar_mark_texture_frame_available(self->registrar, self->texture);
      }
      return G_SOURCE_REMOVE;
    }, this);
  }

  bool at_entry(const char* uri) const {
    return !failed && uri && entry == uri;
  }

  void report_failure() {
    if (failed) return;
    failed = true;
    emit("failed");
  }

  void resize(FlValue* args) {
    auto width = fl_value_get_int(fl_value_lookup_string(args, "width"));
    auto height = fl_value_get_int(fl_value_lookup_string(args, "height"));
    gtk_widget_set_size_request(GTK_WIDGET(view), CLAMP(width, 1, 8192),
                               CLAMP(height, 1, 8192));
    gtk_window_resize(GTK_WINDOW(window), CLAMP(width, 1, 8192),
                      CLAMP(height, 1, 8192));
  }

  bool create(FlValue* args);
};

void request_resource(WebKitURISchemeRequest* request, gpointer) {
  auto* view = webkit_uri_scheme_request_get_web_view(request);
  auto* self = view ? static_cast<Surface*>(
      g_object_get_data(G_OBJECT(view), "whale-surface")) : nullptr;
  if (!self || self->failed) {
    g_autoptr(GError) closed =
        g_error_new_literal(G_IO_ERROR, G_IO_ERROR_CLOSED, "Theme closed");
    webkit_uri_scheme_request_finish_error(request, closed);
    return;
  }
  // The Dart side resolves the exact origin and the verified in-memory bytes.
  self->emit("resource", webkit_uri_scheme_request_get_uri(request),
             resource_ready, g_object_ref(request));
}

gboolean on_message(WebKitUserContentManager*, JSCValue* value,
                    WebKitScriptMessageReply* reply, Surface* self) {
  g_autofree gchar* text = jsc_value_is_string(value) ? jsc_value_to_string(value) : nullptr;
  if (!text || strlen(text) > 1024 * 1024 ||
      !self->at_entry(webkit_web_view_get_uri(self->view))) {
    webkit_script_message_reply_return_error_message(reply, "Invalid theme request");
    return TRUE;
  }
  auto* pending = new PendingReply{webkit_script_message_reply_ref(reply),
                                  JSC_CONTEXT(g_object_ref(jsc_value_get_context(value)))};
  self->emit("message", text, reply_ready, pending);
  return TRUE;
}

gboolean decide(WebKitWebView*, WebKitPolicyDecision* policy,
                WebKitPolicyDecisionType kind, Surface* self) {
  bool allowed = false;
  if (kind == WEBKIT_POLICY_DECISION_TYPE_NAVIGATION_ACTION) {
    auto* action = webkit_navigation_policy_decision_get_navigation_action(
        WEBKIT_NAVIGATION_POLICY_DECISION(policy));
    auto* request = webkit_navigation_action_get_request(action);
    allowed = self->at_entry(webkit_uri_request_get_uri(request));
  } else if (kind == WEBKIT_POLICY_DECISION_TYPE_RESPONSE) {
    auto* response = WEBKIT_RESPONSE_POLICY_DECISION(policy);
    auto* request = webkit_response_policy_decision_get_request(response);
    allowed = self->at_entry(webkit_uri_request_get_uri(request)) &&
              webkit_response_policy_decision_is_mime_type_supported(response);
  }
  if (allowed) {
    webkit_policy_decision_use(policy);
  } else {
    webkit_policy_decision_ignore(policy);
  }
  return TRUE;
}

void load_changed(WebKitWebView* view, WebKitLoadEvent event, Surface* self) {
  const gchar* uri = webkit_web_view_get_uri(view);
  if (!self->at_entry(uri)) return;
  if (event == WEBKIT_LOAD_STARTED) self->emit("start", uri);
  if (event == WEBKIT_LOAD_FINISHED) {
    self->emit("loaded", uri);
    self->schedule_frame();
  }
}

gboolean load_failed(WebKitWebView*, WebKitLoadEvent, const gchar* uri,
                     GError*, Surface* self) {
  if (self->at_entry(uri)) self->report_failure();
  return TRUE;
}

void process_lost(WebKitWebView*, WebKitWebProcessTerminationReason, Surface* self) {
  self->report_failure();
}

gboolean damaged(GtkWidget*, GdkEvent*, Surface* self) {
  self->schedule_frame();
  return FALSE;
}

gboolean deny_permission(WebKitWebView*, WebKitPermissionRequest* request, gpointer) {
  webkit_permission_request_deny(request);
  return TRUE;
}

gboolean deny_files(WebKitWebView*, WebKitFileChooserRequest* request, gpointer) {
  webkit_file_chooser_request_cancel(request);
  return TRUE;
}

gboolean deny_menu(WebKitWebView*, WebKitContextMenu*, GdkEvent*,
                   WebKitHitTestResult*, gpointer) {
  return TRUE;
}

gboolean deny_dialog(WebKitWebView*, WebKitScriptDialog*, gpointer) {
  return TRUE;
}

void deny_download(WebKitWebContext*, WebKitDownload* download, gpointer) {
  webkit_download_cancel(download);
}

bool Surface::create(FlValue* args) {
  g_autoptr(GUri) uri = g_uri_parse(entry.c_str(), G_URI_FLAGS_NONE, nullptr);
  if (!uri || !g_uri_get_host(uri) ||
      !g_regex_match_simple("^whale[a-f0-9]{32}$", g_uri_get_scheme(uri),
                            G_REGEX_OPTIMIZE, G_REGEX_MATCH_DEFAULT)) return false;
  g_autoptr(WebKitWebContext) context = webkit_web_context_new_ephemeral();
  webkit_web_context_set_sandbox_enabled(context, TRUE);
  if (!webkit_web_context_get_sandbox_enabled(context)) return false;
  webkit_web_context_register_uri_scheme(context, g_uri_get_scheme(uri),
                                          request_resource, nullptr, nullptr);
  auto* security = webkit_web_context_get_security_manager(context);
  webkit_security_manager_register_uri_scheme_as_secure(security, g_uri_get_scheme(uri));
  webkit_security_manager_register_uri_scheme_as_cors_enabled(security, g_uri_get_scheme(uri));
  g_signal_connect(context, "download-started", G_CALLBACK(deny_download), nullptr);

  texture = theme_texture_new();
  registered = fl_texture_registrar_register_texture(registrar, texture);
  if (!registered) return false;
  window = gtk_offscreen_window_new();
  view = WEBKIT_WEB_VIEW(webkit_web_view_new_with_context(context));
  g_object_set_data(G_OBJECT(view), "whale-surface", this);
  auto* settings = webkit_web_view_get_settings(view);
  webkit_settings_set_hardware_acceleration_policy(settings,
      WEBKIT_HARDWARE_ACCELERATION_POLICY_NEVER);
  webkit_settings_set_allow_file_access_from_file_urls(settings, FALSE);
  webkit_settings_set_allow_universal_access_from_file_urls(settings, FALSE);
  webkit_settings_set_javascript_can_open_windows_automatically(settings, FALSE);
  webkit_settings_set_javascript_can_access_clipboard(settings, FALSE);
  webkit_settings_set_enable_developer_extras(settings, FALSE);
  webkit_settings_set_enable_page_cache(settings, FALSE);
  webkit_settings_set_enable_write_console_messages_to_stdout(settings, FALSE);
  webkit_settings_set_enable_webrtc(settings, FALSE);
  webkit_settings_set_enable_media_stream(settings, FALSE);
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  bool transparent = fl_value_get_bool(fl_value_lookup_string(args, "transparent"));
  interactive = !transparent;
  if (transparent) {
    auto* visual = gdk_screen_get_rgba_visual(gtk_widget_get_screen(window));
    if (visual) gtk_widget_set_visual(window, visual);
    gtk_widget_set_app_paintable(window, TRUE);
    const GdkRGBA clear = {0, 0, 0, 0};
    webkit_web_view_set_background_color(view, &clear);
  } else {
    auto* content = webkit_web_view_get_user_content_manager(view);
    g_signal_connect(content, "script-message-with-reply-received::whaleTheme",
                     G_CALLBACK(on_message), this);
    if (!webkit_user_content_manager_register_script_message_handler_with_reply(
            content, "whaleTheme", nullptr)) return false;
    auto* script = webkit_user_script_new(kBridge, WEBKIT_USER_CONTENT_INJECT_TOP_FRAME,
                                          WEBKIT_USER_SCRIPT_INJECT_AT_DOCUMENT_START,
                                          nullptr, nullptr);
    webkit_user_content_manager_add_script(content, script);
    webkit_user_script_unref(script);
  }
  g_signal_connect(window, "damage-event", G_CALLBACK(damaged), this);
  g_signal_connect(view, "decide-policy", G_CALLBACK(decide), this);
  g_signal_connect(view, "permission-request", G_CALLBACK(deny_permission), this);
  g_signal_connect(view, "run-file-chooser", G_CALLBACK(deny_files), this);
  g_signal_connect(view, "context-menu", G_CALLBACK(deny_menu), this);
  g_signal_connect(view, "script-dialog", G_CALLBACK(deny_dialog), this);
  g_signal_connect(view, "load-changed", G_CALLBACK(load_changed), this);
  g_signal_connect(view, "load-failed", G_CALLBACK(load_failed), this);
  g_signal_connect(view, "web-process-terminated", G_CALLBACK(process_lost), this);
  resize(args);
  gtk_widget_show_all(window);
  webkit_web_view_load_uri(view, entry.c_str());
  return true;
}

struct Registry {
  FlTextureRegistrar* registrar;
  std::map<int64_t, std::unique_ptr<Surface>> surfaces;

  GtkWindow* host = nullptr;
  int64_t focused = -1;

  guint activation_key = 0;

  // 输入法依赖硬件键码和 GTK 的合成状态，从 Flutter 字符反推会丢失拼音组合。
  // 只接收当前启动器窗口的事件，原生编辑器、弹窗和后台主题都不接收副本。
  static gboolean key(GtkWindow* window, GdkEventKey* event, Registry* self) {
    const auto it = self->surfaces.find(self->focused);
    if (it == self->surfaces.end() || !gtk_window_is_active(window)) return FALSE;
    auto* surface = it->second.get();
    if (!surface->active || !surface->interactive || surface->failed ||
        !surface->at_entry(webkit_web_view_get_uri(surface->view))) return FALSE;
    GtkWidget* child = gtk_bin_get_child(GTK_BIN(window));
    GtkWidget* focus = gtk_window_get_focus(window);
    if (!child || !focus || (focus != child && !gtk_widget_is_ancestor(focus, child)))
      return FALSE;
    GtkWidget* view = GTK_WIDGET(surface->view);
    GdkWindow* target = gtk_widget_get_window(view);
    if (!target) return FALSE;
    // 与 ThemeUserActions 的回车、空格和 Ctrl+S 保持一致。只传一次
    // 激活信号，不经通道传输键入内容，也不为按住按键重复授权。
    const auto symbol = gdk_keyval_to_lower(event->keyval);
    if (event->type == GDK_KEY_RELEASE) {
      if (self->activation_key == event->hardware_keycode) self->activation_key = 0;
    } else if (!event->send_event && !self->activation_key &&
               (symbol == GDK_KEY_Return || symbol == GDK_KEY_KP_Enter ||
                symbol == GDK_KEY_space ||
                (symbol == GDK_KEY_s && (event->state & GDK_CONTROL_MASK)))) {
      self->activation_key = event->hardware_keycode;
      surface->emit("activation");
    }
    GdkEvent* copy = gdk_event_copy(reinterpret_cast<GdkEvent*>(event));
    g_set_object(&copy->any.window, target);
    gtk_widget_event(view, copy);
    gdk_event_free(copy);
    return TRUE;
  }

  explicit Registry(FlView* view)
      : registrar(FL_TEXTURE_REGISTRAR(g_object_ref(
            fl_engine_get_texture_registrar(fl_view_get_engine(view))))) {
    host = GTK_WINDOW(gtk_widget_get_toplevel(GTK_WIDGET(view)));
    g_object_add_weak_pointer(G_OBJECT(host), reinterpret_cast<gpointer*>(&host));
    g_signal_connect(host, "key-press-event", G_CALLBACK(key), this);
    g_signal_connect(host, "key-release-event", G_CALLBACK(key), this);
  }

  void blur(int64_t id) {
    if (focused != id) return;
    focused = -1;
    activation_key = 0;
  }

  ~Registry() {
    if (host) {
      g_signal_handlers_disconnect_by_data(host, this);
      g_object_remove_weak_pointer(G_OBJECT(host), reinterpret_cast<gpointer*>(&host));
    }
    surfaces.clear();
    g_object_unref(registrar);
  }
};

void handle(FlMethodChannel* channel, FlMethodCall* call, gpointer data) {
  auto* registry = static_cast<Registry*>(data);
  auto& surfaces = registry->surfaces;
  auto* args = fl_method_call_get_args(call);
  const gchar* name = fl_method_call_get_name(call);
  int64_t id = fl_value_get_int(fl_value_lookup_string(args, "id"));
  auto it = surfaces.find(id);
  if (g_str_equal(name, "create")) {
    if (it != surfaces.end()) return fail(call);
    auto surface = std::make_unique<Surface>(channel, registry->registrar, id,
        fl_value_get_string(fl_value_lookup_string(args, "entry")));
    if (!surface->create(args)) return fail(call);
    g_autoptr(FlValue) texture = fl_value_new_int(fl_texture_get_id(surface->texture));
    surfaces.emplace(id, std::move(surface));
    fl_method_call_respond_success(call, texture, nullptr);
    return;
  }
  if (it == surfaces.end()) {
    if (g_str_equal(name, "evaluate")) return fail(call);
    fl_method_call_respond_success(call, nullptr, nullptr);
    return;
  }
  auto& surface = *it->second;
  if (g_str_equal(name, "dispose")) {
    registry->blur(id);
    surfaces.erase(it);
  } else if (g_str_equal(name, "resize")) {
    surface.resize(args);
  } else if (g_str_equal(name, "active")) {
    surface.active = fl_value_get_bool(fl_value_lookup_string(args, "value"));
    if (!surface.active) registry->blur(id);
    surface.schedule_frame();
  } else if (g_str_equal(name, "input")) {
    auto* action = fl_value_get_string(fl_value_lookup_string(args, "action"));
    if (g_str_equal(action, "blur")) registry->blur(id);
    if (surface.active && surface.interactive) {
      if (g_str_equal(action, "focus")) registry->focused = id;
      theme_input(GTK_WIDGET(surface.view), args);
    }
  } else if (g_str_equal(name, "evaluate")) {
    if (!surface.at_entry(webkit_web_view_get_uri(surface.view))) return fail(call);
    const char* source = fl_value_get_string(fl_value_lookup_string(args, "source"));
    webkit_web_view_evaluate_javascript(surface.view, source, -1, nullptr,
        nullptr, nullptr, script_finished, g_object_ref(call));
    return;
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  fl_method_call_respond_success(call, nullptr, nullptr);
}

}  // namespace

extern "C" G_MODULE_EXPORT void whale_register_theme_view(FlView* view) {
  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_autoptr(FlMethodChannel) channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)), kChannel, FL_METHOD_CODEC(codec));
  auto* registry = new Registry(view);
  fl_method_channel_set_method_call_handler(channel, handle, registry,
      [](gpointer p) { delete static_cast<Registry*>(p); });
}
