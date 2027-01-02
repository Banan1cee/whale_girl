#pragma once

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

FlTexture* theme_texture_new();
bool theme_texture_update(FlTexture* texture, GtkOffscreenWindow* window);
