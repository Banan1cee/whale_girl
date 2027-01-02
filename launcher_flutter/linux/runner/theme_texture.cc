#include "theme_texture.h"

// GTK produces frames on the platform thread. The engine reads the last
// published RGBA buffer on the raster thread and retains it until the next
// copy_pixels call. Do not touch GTK objects on the raster thread.
struct ThemeTexture {
  FlPixelBufferTexture parent_instance;
  GMutex mutex;
  GBytes* published;
  GBytes* reading;
  uint32_t width;
  uint32_t height;
};

using ThemeTextureClass = FlPixelBufferTextureClass;
G_DEFINE_TYPE(ThemeTexture, theme_texture, fl_pixel_buffer_texture_get_type())

static gboolean copy_pixels(FlPixelBufferTexture* texture, const uint8_t** data,
                            uint32_t* width, uint32_t* height, GError**) {
  auto* self = reinterpret_cast<ThemeTexture*>(texture);
  g_mutex_lock(&self->mutex);
  g_clear_pointer(&self->reading, g_bytes_unref);
  self->reading = g_bytes_ref(self->published);
  *width = self->width;
  *height = self->height;
  *data = static_cast<const uint8_t*>(g_bytes_get_data(self->reading, nullptr));
  g_mutex_unlock(&self->mutex);
  return TRUE;
}

static void theme_texture_finalize(GObject* object) {
  auto* self = reinterpret_cast<ThemeTexture*>(object);
  g_clear_pointer(&self->reading, g_bytes_unref);
  g_clear_pointer(&self->published, g_bytes_unref);
  g_mutex_clear(&self->mutex);
  G_OBJECT_CLASS(theme_texture_parent_class)->finalize(object);
}

static void theme_texture_class_init(ThemeTextureClass* klass) {
  G_OBJECT_CLASS(klass)->finalize = theme_texture_finalize;
  klass->copy_pixels = copy_pixels;
}

static void theme_texture_init(ThemeTexture* self) {
  g_mutex_init(&self->mutex);
  const uint32_t empty = 0;
  self->published = g_bytes_new(&empty, sizeof(empty));
  self->width = self->height = 1;
}

FlTexture* theme_texture_new() {
  return FL_TEXTURE(g_object_new(theme_texture_get_type(), nullptr));
}

bool theme_texture_update(FlTexture* texture, GtkOffscreenWindow* window) {
  cairo_surface_t* source = gtk_offscreen_window_get_surface(window);
  GtkWidget* widget = GTK_WIDGET(window);
  int scale = gtk_widget_get_scale_factor(widget);
  int width = gtk_widget_get_allocated_width(widget) * scale;
  int height = gtk_widget_get_allocated_height(widget) * scale;
  if (!source || width < 1 || height < 1 || width > 8192 || height > 8192 ||
      width * height > 16777216) {
    return false;
  }

  int stride = cairo_format_stride_for_width(CAIRO_FORMAT_ARGB32, width);
  auto* pixels = static_cast<uint8_t*>(g_malloc_n(height, stride));
  cairo_surface_t* image = cairo_image_surface_create_for_data(
      pixels, CAIRO_FORMAT_ARGB32, width, height, stride);
  cairo_surface_set_device_scale(image, scale, scale);
  cairo_t* painter = cairo_create(image);
  cairo_set_operator(painter, CAIRO_OPERATOR_SOURCE);
  cairo_set_source_surface(painter, source, 0, 0);
  cairo_paint(painter);
  bool ok = cairo_status(painter) == CAIRO_STATUS_SUCCESS;
  cairo_destroy(painter);
  cairo_surface_flush(image);
  cairo_surface_destroy(image);
  if (!ok) {
    g_free(pixels);
    return false;
  }

  // Native-endian premultiplied ARGB -> Flutter premultiplied RGBA.
  auto* words = reinterpret_cast<uint32_t*>(pixels);
  for (int i = 0; i < width * height; ++i) {
    uint32_t pixel = words[i];
#if G_BYTE_ORDER == G_LITTLE_ENDIAN
    words[i] = (pixel & 0xff00ff00u) | ((pixel & 0xffu) << 16) |
               ((pixel >> 16) & 0xffu);
#else
    words[i] = (pixel << 8) | (pixel >> 24);
#endif
  }

  auto* self = reinterpret_cast<ThemeTexture*>(texture);
  g_mutex_lock(&self->mutex);
  g_bytes_unref(self->published);
  self->published = g_bytes_new_take(pixels, height * stride);
  self->width = width;
  self->height = height;
  g_mutex_unlock(&self->mutex);
  return true;
}
