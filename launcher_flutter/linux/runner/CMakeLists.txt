cmake_minimum_required(VERSION 3.13)
project(runner LANGUAGES CXX)

# Define the application target. To change its name, change BINARY_NAME in the
# top-level CMakeLists.txt, not the value here, or `flutter run` will no longer
# work.
#
# Any new source files that you add to the application should be added here.
add_executable(${BINARY_NAME}
  "main.cc"
  "my_application.cc"
  "${PLUGIN_REGISTRANT}"
)

# Apply the standard set of build settings. This can be removed for applications
# that need different build settings.
apply_standard_settings(${BINARY_NAME})

# Add preprocessor definitions for the application ID.
add_definitions(-DAPPLICATION_ID="${APPLICATION_ID}")

# Add dependency libraries. Add any application-specific dependencies here.
if(WHALE_GTK_WEBKIT_FOUND)
  # 可选动态模块。精简桌面没有安装 WebKit 时仍可启动原生界面。
  add_library(whale_theme_webkit MODULE
    theme_webkit.cc theme_texture.cc theme_input.cc)
  apply_standard_settings(whale_theme_webkit)
  target_link_libraries(whale_theme_webkit PRIVATE flutter PkgConfig::WHALE_GTK_WEBKIT)
  add_dependencies(whale_theme_webkit flutter_assemble)
  target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GMODULE)
endif()

target_link_libraries(${BINARY_NAME} PRIVATE flutter)
target_link_libraries(${BINARY_NAME} PRIVATE PkgConfig::GTK)

target_include_directories(${BINARY_NAME} PRIVATE "${CMAKE_SOURCE_DIR}" "${FLUTTER_MANAGED_DIR}")
