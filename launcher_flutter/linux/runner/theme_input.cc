#include "theme_input.h"

// 鼠标与焦点由 Flutter 命中测试决定，按键由当前窗口的 GTK 输入法处理。
static double number(FlValue* args, const char* key) {
  FlValue* value = fl_value_lookup_string(args, key);
  if (!value) return 0;
  return fl_value_get_type(value) == FL_VALUE_TYPE_FLOAT
             ? fl_value_get_float(value)
             : fl_value_get_int(value);
}

void theme_input(GtkWidget* view, FlValue* args) {
  auto* window = gtk_widget_get_window(view);
  if (!window) return;
  auto* display = gtk_widget_get_display(view);
  auto* seat = gdk_display_get_default_seat(display);
  if (!seat) return;
  auto* action = fl_value_get_string(fl_value_lookup_string(args, "action"));
  GdkEventType type = GDK_MOTION_NOTIFY;
  if (g_str_equal(action, "focus") || g_str_equal(action, "blur")) {
    type = GDK_FOCUS_CHANGE;
  } else if (g_str_equal(action, "down")) {
    type = GDK_BUTTON_PRESS;
    gtk_widget_grab_focus(view);
  } else if (g_str_equal(action, "up")) {
    type = GDK_BUTTON_RELEASE;
  } else if (g_str_equal(action, "scroll")) {
    type = GDK_SCROLL;
  } else if (g_str_equal(action, "leave")) {
    type = GDK_LEAVE_NOTIFY;
  } else if (g_str_equal(action, "enter")) {
    type = GDK_ENTER_NOTIFY;
  }

  GdkEvent* event = gdk_event_new(type);
  event->any.window = GDK_WINDOW(g_object_ref(window));
  event->any.send_event = TRUE;
  auto* device = gdk_seat_get_pointer(seat);
  gdk_event_set_device(event, device);
  gdk_event_set_source_device(event, device);
  double x = number(args, "x");
  double y = number(args, "y");
  guint32 time = g_get_monotonic_time() / 1000;
  guint state = number(args, "modifiers");
  switch (type) {
    case GDK_FOCUS_CHANGE:
      event->focus_change.in = g_str_equal(action, "focus");
      gtk_widget_send_focus_change(view, event);
      gdk_event_free(event);
      return;
    case GDK_BUTTON_PRESS:
    case GDK_BUTTON_RELEASE:
      event->button.x = event->button.x_root = x;
      event->button.y = event->button.y_root = y;
      event->button.time = time;
      event->button.button = number(args, "button");
      event->button.state = state;
      break;
    case GDK_SCROLL:
      event->scroll.direction = GDK_SCROLL_SMOOTH;
      event->scroll.delta_x = number(args, "dx");
      event->scroll.delta_y = number(args, "dy");
      event->scroll.x = event->scroll.x_root = x;
      event->scroll.y = event->scroll.y_root = y;
      event->scroll.time = time;
      event->scroll.state = state;
      break;
    case GDK_ENTER_NOTIFY:
    case GDK_LEAVE_NOTIFY:
      event->crossing.x = event->crossing.x_root = x;
      event->crossing.y = event->crossing.y_root = y;
      event->crossing.time = time;
      event->crossing.mode = GDK_CROSSING_NORMAL;
      event->crossing.detail = GDK_NOTIFY_NONLINEAR;
      break;
    default:
      event->motion.x = event->motion.x_root = x;
      event->motion.y = event->motion.y_root = y;
      event->motion.time = time;
      event->motion.state = state;
      break;
  }
  gtk_widget_event(view, event);
  gdk_event_free(event);
}
