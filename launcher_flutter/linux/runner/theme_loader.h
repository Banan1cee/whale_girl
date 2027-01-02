#pragma once

#ifdef WHALE_WEBKIT_GTK
#include <flutter_linux/flutter_linux.h>

using RegisterThemes = void (*)(FlView*);
extern RegisterThemes register_web_themes;
#endif
