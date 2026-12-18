# Destroy live WebViews before the Flutter engine invalidates their messenger.
set(webview_target flutter_inappwebview_windows_plugin)
if(TARGET "${webview_target}")
  get_target_property(webview_dir "${webview_target}" SOURCE_DIR)
  get_target_property(webview_sources "${webview_target}" SOURCES)
  set(shutdown_source "flutter_inappwebview_windows_plugin.cpp")
  list(FIND webview_sources "${shutdown_source}" shutdown_index)
  if(shutdown_index EQUAL -1)
    message(FATAL_ERROR "WebView2 shutdown patch needs review for this plugin version.")
  endif()

  set(original "${webview_dir}/${shutdown_source}")
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${original}")
  file(READ "${original}" implementation)
  set(anchor "    std::optional<LRESULT> result = std::nullopt;")
  string(FIND "${implementation}" "${anchor}" anchor_index)
  if(anchor_index EQUAL -1)
    message(FATAL_ERROR "WebView2 shutdown hook no longer matches the pinned plugin.")
  endif()
  set(shutdown [=[
    // This runner forwards WM_DESTROY before destroying its Flutter engine.
    if (message == WM_DESTROY && inAppWebViewManager) {
      for (auto& entry : inAppWebViewManager->webViews) {
        entry.second->UnregisterMethodCallHandler();
      }
      for (auto& entry : inAppWebViewManager->keepAliveWebViews) {
        entry.second->UnregisterMethodCallHandler();
      }
      inAppWebViewManager->webViews.clear();
      inAppWebViewManager->keepAliveWebViews.clear();
      inAppWebViewManager->windowWebViews.clear();
    }
]=])
  string(REPLACE "${anchor}" "${shutdown}\n${anchor}" implementation "${implementation}")
  set(patched "${CMAKE_CURRENT_BINARY_DIR}/p4_webview_shutdown.cpp")
  file(CONFIGURE OUTPUT "${patched}" CONTENT "${implementation}" @ONLY)
  list(REMOVE_AT webview_sources "${shutdown_index}")
  set_property(TARGET "${webview_target}" PROPERTY SOURCES "${webview_sources}")
  target_sources("${webview_target}" PRIVATE "${patched}")
  set_source_files_properties("${patched}" TARGET_DIRECTORY "${webview_target}" PROPERTIES
    INCLUDE_DIRECTORIES "${webview_dir}")
  # The pinned plugin creates its D3D device even on the start page. Do not
  # leave graphics resources to be destroyed under the DLL loader lock.
  set(manager_source "in_app_webview/in_app_webview_manager.cpp")
  if(NOT manager_source IN_LIST webview_sources)
    message(FATAL_ERROR "WebView2 graphics shutdown patch needs review.")
  endif()
  set(original "${webview_dir}/${manager_source}")
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${original}")
  file(READ "${original}" implementation)
  set(manager_anchor [=[
    UnregisterClass(windowClass_.lpszClassName, nullptr);
    plugin = nullptr;
]=])
  set(manager_shutdown [=[
    valid_ = false;
    compositor_ = nullptr;
    if (graphics_context_ && graphics_context_->IsValid()) {
      auto* context = graphics_context_->d3d_device_context();
      context->ClearState();
      context->Flush();
    }
    graphics_context_.reset();
    UnregisterClass(windowClass_.lpszClassName, nullptr);
    plugin = nullptr;
]=])
  string(FIND "${implementation}" "${manager_anchor}" manager_index)
  if(manager_index EQUAL -1)
    message(FATAL_ERROR "WebView2 graphics shutdown anchor no longer matches the pinned plugin.")
  endif()
  string(REPLACE "${manager_anchor}" "${manager_shutdown}" implementation "${implementation}")
  set(manager_patched "${CMAKE_CURRENT_BINARY_DIR}/p4_webview_manager_shutdown.cpp")
  file(CONFIGURE OUTPUT "${manager_patched}" CONTENT "${implementation}" @ONLY)
  get_target_property(webview_sources "${webview_target}" SOURCES)
  list(REMOVE_ITEM webview_sources "${manager_source}")
  set_property(TARGET "${webview_target}" PROPERTY SOURCES "${webview_sources}")
  target_sources("${webview_target}" PRIVATE "${manager_patched}")
  set_source_files_properties("${manager_patched}" TARGET_DIRECTORY "${webview_target}"
    PROPERTIES INCLUDE_DIRECTORIES "${webview_dir}/in_app_webview")
endif()
