# flutter_inappwebview_windows 0.7.0-beta.3 has no Dart hook for the
# GraphicsCaptureSession. Adapt a build-local copy of its texture bridge.
# A different plugin implementation keeps its own capture setup.
set(WHALE_FRAME_DIR "${CMAKE_CURRENT_LIST_DIR}")
include("${WHALE_FRAME_DIR}/theme_webview_lifetime.cmake")
function(whale_configure_webview_frames target)
  set(bridge "custom_platform_view/texture_bridge.cc")
  get_target_property(sources ${target} SOURCES)
  get_target_property(root ${target} SOURCE_DIR)
  if(NOT bridge IN_LIST sources OR NOT EXISTS "${root}/${bridge}")
    return()
  endif()
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${root}/${bridge}")
  file(READ "${root}/${bridge}" original)
  set(adapted "${original}")
  whale_configure_webview_lifetime(${target} "${original}" adapted)
  get_target_property(sources ${target} SOURCES)
  set(marker "if (SUCCEEDED(capture_session_->StartCapture()))")
  string(FIND "${original}" "${marker}" found)
  if(NOT FLUTTER_WEBVIEW_WINDOWS_USE_TEXTURE_FALLBACK AND NOT found EQUAL -1
     AND NOT original MATCHES "MinUpdateInterval")
    string(REPLACE "${marker}"
      "whale_theme::ConfigureWebViewFrames(capture_session_.get());\n    ${marker}"
      adapted "${adapted}")
    set(adapted "#include \"theme_webview_frames.h\"\n${adapted}")
  endif()
  if(adapted STREQUAL original)
    return()
  endif()

  set(copy "${CMAKE_CURRENT_BINARY_DIR}/theme_texture_bridge.cc")
  file(GENERATE OUTPUT "${copy}" CONTENT "${adapted}")
  list(REMOVE_ITEM sources "${bridge}")
  list(APPEND sources "${copy}")
  set_property(TARGET ${target} PROPERTY SOURCES "${sources}")
  target_include_directories(${target} PRIVATE
    "${root}/custom_platform_view" "${WHALE_FRAME_DIR}")
endfunction()
