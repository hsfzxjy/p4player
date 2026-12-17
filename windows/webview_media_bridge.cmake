# Register the media bridge through WebView2 itself. The dependency normally
# registers through the top DevTools target, which misses out-of-process frames.
set(webview_target flutter_inappwebview_windows_plugin)
if(TARGET "${webview_target}")
  get_target_property(webview_dir "${webview_target}" SOURCE_DIR)
  get_target_property(webview_sources "${webview_target}" SOURCES)
  set(bridge_source "in_app_webview/user_content_controller.cpp")
  list(FIND webview_sources "${bridge_source}" bridge_index)
  if(bridge_index EQUAL -1)
    message(FATAL_ERROR "WebView2 media bridge patch needs review for this plugin version.")
  endif()
  set(original_bridge "${webview_dir}/${bridge_source}")
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${original_bridge}")
  file(READ "${original_bridge}" implementation)
  set(register_at "    source = UserContentController::wrapSourceCodeAddChecks(source, userScript);")
  set(remove_at [=[    nlohmann::json parameters = {
      {"identifier", userScript->id}
    };]=])
  string(FIND "${implementation}" "${register_at}" register_index)
  string(FIND "${implementation}" "${remove_at}" remove_index)
  if(register_index EQUAL -1 OR remove_index EQUAL -1)
    message(FATAL_ERROR "WebView2 media bridge registration no longer matches the pinned plugin.")
  endif()
  set(register_media [=[
    if (userScript->groupName == "p4player-inline-media") {
      auto result = webView_->webView->AddScriptToExecuteOnDocumentCreated(
        utf8_to_wide(source).c_str(),
        Callback<ICoreWebView2AddScriptToExecuteOnDocumentCreatedCompletedHandler>(
          [userScript, completionHandler](HRESULT status, LPCWSTR id) {
            if (SUCCEEDED(status) && id) userScript->id = "p4-native:" + wide_to_utf8(id);
            if (completionHandler) completionHandler(userScript->id);
            return S_OK;
          }).Get());
      if (FAILED(result) && completionHandler) completionHandler(userScript->id);
      return;
    }
]=])
  set(remove_media [=[
    if (userScript->id.rfind("p4-native:", 0) == 0) {
      webView_->webView->RemoveScriptToExecuteOnDocumentCreated(
        utf8_to_wide(userScript->id.substr(10)).c_str());
      if (completionHandler) completionHandler();
      return;
    }

]=])
  string(REPLACE "${register_at}" "${register_at}\n${register_media}" implementation "${implementation}")
  string(REPLACE "${remove_at}" "${remove_media}${remove_at}" implementation "${implementation}")
  # Preserve the plugin's relative includes from the original translation unit.
  set(patched_bridge "${CMAKE_CURRENT_BINARY_DIR}/p4_webview_user_content_controller.cpp")
  file(CONFIGURE OUTPUT "${patched_bridge}" CONTENT "${implementation}" @ONLY)
  list(REMOVE_AT webview_sources "${bridge_index}")
  set_property(TARGET "${webview_target}" PROPERTY SOURCES "${webview_sources}")
  target_sources("${webview_target}" PRIVATE "${patched_bridge}")
  set_source_files_properties("${patched_bridge}" TARGET_DIRECTORY "${webview_target}" PROPERTIES
    INCLUDE_DIRECTORIES "${webview_dir}/in_app_webview")
endif()
