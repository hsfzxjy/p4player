# Report real main-document navigation, not every intercepted WebView2 request.
set(webview_target flutter_inappwebview_windows_plugin)
if(TARGET "${webview_target}")
  get_target_property(webview_dir "${webview_target}" SOURCE_DIR)
  get_target_property(webview_sources "${webview_target}" SOURCES)
  set(navigation_source "in_app_webview/in_app_webview.cpp")
  list(FIND webview_sources "${navigation_source}" navigation_index)
  if(navigation_index EQUAL -1)
    message(FATAL_ERROR "WebView2 navigation patch needs review for this plugin version.")
  endif()

  set(original "${webview_dir}/${navigation_source}")
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${original}")
  file(READ "${original}" implementation)
  function(p4_replace_navigation_event before after)
    string(FIND "${implementation}" "${before}" match)
    if(match EQUAL -1)
      message(FATAL_ERROR "WebView2 navigation event no longer matches the pinned plugin.")
    endif()
    string(REPLACE "${before}" "${after}" implementation "${implementation}")
    set(implementation "${implementation}" PARENT_SCOPE)
  endfunction()

  p4_replace_navigation_event(
    "auto allowRequest = [this, requestId, url, isForMainFrame]()"
    "auto allowRequest = [this, requestId]()")
  p4_replace_navigation_event([=[
                  if (channelDelegate && isForMainFrame) {
                    // if shouldOverrideUrlLoading is used, then call onLoadStart and onProgressChanged here
                    // to match the behaviour of the other platforms
                    channelDelegate->onLoadStart(url);
                    progress_ = 0;
                    channelDelegate->onProgressChanged(progress_);
                  }
]=] "")
  p4_replace_navigation_event([=[
          // if shouldOverrideUrlLoading is not used, then call onLoadStart and onProgressChanged here
          if (!settings->useShouldOverrideUrlLoading) {
            channelDelegate->onLoadStart(url);
            progress_ = 0;
            channelDelegate->onProgressChanged(progress_);
          }
]=] [=[
          channelDelegate->onLoadStart(url);
          progress_ = 0;
          channelDelegate->onProgressChanged(progress_);
]=])
  p4_replace_navigation_event(
    "navigationActions_.insert({ navigationId, navigationAction });"
    "navigationActions_.insert_or_assign(navigationId, navigationAction);")
  p4_replace_navigation_event([=[
          isLoading_ = false;
          previousAuthRequestFailureCount = 0;

          evaluateJavascript(JavaScriptBridgeJS::PLATFORM_READY_JS_SOURCE(), ContentWorld::page(), nullptr);

          std::shared_ptr<NavigationAction> navigationAction;
]=] [=[
          std::shared_ptr<NavigationAction> navigationAction;
]=])
  p4_replace_navigation_event(
    "          COREWEBVIEW2_WEB_ERROR_STATUS webErrorType = COREWEBVIEW2_WEB_ERROR_STATUS_UNKNOWN;"
    [=[
          // Completions may arrive after the user has already navigated again.
          if (navigationAction && navigationAction != lastNavigationAction_) {
            return S_OK;
          }
          isLoading_ = false;
          previousAuthRequestFailureCount = 0;
          evaluateJavascript(JavaScriptBridgeJS::PLATFORM_READY_JS_SOURCE(), ContentWorld::page(), nullptr);

          COREWEBVIEW2_WEB_ERROR_STATUS webErrorType = COREWEBVIEW2_WEB_ERROR_STATUS_UNKNOWN;
]=])
  p4_replace_navigation_event(
    "std::make_unique<WebResourceRequest>(url, navigationAction->request->method, navigationAction->request->headers, navigationAction->isForMainFrame)"
    "std::make_unique<WebResourceRequest>(navigationAction->request->url, navigationAction->request->method, navigationAction->request->headers, navigationAction->isForMainFrame)")

  set(patched "${CMAKE_CURRENT_BINARY_DIR}/p4_webview_navigation_events.cpp")
  file(CONFIGURE OUTPUT "${patched}" CONTENT "${implementation}" @ONLY)
  list(REMOVE_AT webview_sources "${navigation_index}")
  set_property(TARGET "${webview_target}" PROPERTY SOURCES "${webview_sources}")
  target_sources("${webview_target}" PRIVATE "${patched}")
  set_source_files_properties("${patched}" TARGET_DIRECTORY "${webview_target}" PROPERTIES
    INCLUDE_DIRECTORIES "${webview_dir}/in_app_webview")
endif()
