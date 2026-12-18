# Keep WebView2 capture frames and the frame pool on a valid lifecycle.
set(webview_target flutter_inappwebview_windows_plugin)
if(TARGET "${webview_target}")
  get_target_property(webview_dir "${webview_target}" SOURCE_DIR)
  get_target_property(webview_sources "${webview_target}" SOURCES)
  set(capture_source "custom_platform_view/texture_bridge.cc")
  if(NOT capture_source IN_LIST webview_sources)
    message(FATAL_ERROR "WebView2 capture patch needs review for this plugin version.")
  endif()
  set(original "${webview_dir}/${capture_source}")
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${original}")
  file(READ "${original}" implementation)

  function(p4_replace_capture before after)
    string(FIND "${implementation}" "${before}" match)
    if(match EQUAL -1)
      message(FATAL_ERROR "WebView2 capture patch no longer matches the pinned plugin.")
    endif()
    string(REPLACE "${before}" "${after}" implementation "${implementation}")
    set(implementation "${implementation}" PARENT_SCOPE)
  endfunction()

  p4_replace_capture([=[
    assert(capture_item_);

    capture_item_->add_Closed(
]=] [=[
    if (!capture_item_) {
      return;
    }

    capture_item_->add_Closed(
]=])
  p4_replace_capture([=[
    ABI::Windows::Graphics::SizeInt32 size;
    capture_item_->get_Size(&size);
]=] [=[
    ABI::Windows::Graphics::SizeInt32 size{};
    if (FAILED(capture_item_->get_Size(&size)) || size.Width <= 0 ||
      size.Height <= 0) {
      return false;
    }
]=])
  p4_replace_capture([=[
    assert(frame_pool_);

    frame_pool_->add_FrameArrived(
]=] [=[
    if (!frame_pool_) {
      return false;
    }

    const auto registered = frame_pool_->add_FrameArrived(
]=])
  p4_replace_capture([=[
    if (FAILED(frame_pool_->CreateCaptureSession(capture_item_.get(),
      capture_session_.put()))) {
      std::cerr << "Creating capture session failed." << std::endl;
      return false;
    }

    if (SUCCEEDED(capture_session_->StartCapture())) {
      is_running_ = true;
      return true;
    }

    return false;
]=] [=[
    if (FAILED(registered) ||
      FAILED(frame_pool_->CreateCaptureSession(capture_item_.get(),
        capture_session_.put())) ||
      !capture_session_ || FAILED(capture_session_->StartCapture())) {
      StopInternal();
      return false;
    }
    is_running_ = true;
    return true;
]=])
  p4_replace_capture([=[
    if (is_running_) {
      is_running_ = false;
      frame_pool_->remove_FrameArrived(on_frame_arrived_token_);
      auto closable =
        capture_session_.try_as<ABI::Windows::Foundation::IClosable>();
      assert(closable);
      closable->Close();
      capture_session_ = nullptr;
    }
]=] [=[
    is_running_ = false;
    if (frame_pool_ && on_frame_arrived_token_.value != 0) {
      frame_pool_->remove_FrameArrived(on_frame_arrived_token_);
    }
    on_frame_arrived_token_ = {};
    last_frame_ = nullptr;
    if (capture_session_) {
      if (auto closable =
        capture_session_.try_as<ABI::Windows::Foundation::IClosable>()) {
        closable->Close();
      }
      capture_session_ = nullptr;
    }
    if (frame_pool_) {
      if (auto closable =
        frame_pool_.try_as<ABI::Windows::Foundation::IClosable>()) {
        closable->Close();
      }
      frame_pool_ = nullptr;
    }
]=])
  p4_replace_capture([=[
        has_frame = !ShouldDropFrame();
]=] [=[
        has_frame = last_frame_ && !ShouldDropFrame();
]=])
  p4_replace_capture([=[
      ABI::Windows::Graphics::SizeInt32 size;
      capture_item_->get_Size(&size);
      frame_pool_->Recreate(
        graphics_context_->device(),
        static_cast<ABI::Windows::Graphics::DirectX::DirectXPixelFormat>(
          kPixelFormat),
        kNumBuffers, size);
      needs_update_ = false;
]=] [=[
      ABI::Windows::Graphics::SizeInt32 size{};
      if (SUCCEEDED(capture_item_->get_Size(&size)) &&
        size.Width > 0 && size.Height > 0) {
        D3D11_TEXTURE2D_DESC prior{};
        if (last_frame_) {
          last_frame_->GetDesc(&prior);
        }
        if (prior.Width != static_cast<uint32_t>(size.Width) ||
          prior.Height != static_cast<uint32_t>(size.Height)) {
          // Release the borrowed frame and its texture before resetting the pool.
          frame = nullptr;
          last_frame_ = nullptr;
          has_frame = false;
          needs_update_ = FAILED(frame_pool_->Recreate(
            graphics_context_->device(),
            static_cast<ABI::Windows::Graphics::DirectX::DirectXPixelFormat>(
              kPixelFormat),
            kNumBuffers, size));
        }
        else {
          needs_update_ = false;
        }
      }
]=])

  p4_replace_capture([=[
  void TextureBridge::Stop()
  {
    const std::lock_guard<std::mutex> lock(mutex_);
    StopInternal();
  }
]=] [=[
  void TextureBridge::Stop()
  {
    const std::lock_guard<std::mutex> lock(mutex_);
    StopInternal();
    // Retire WinRT capture on the platform thread. The bridge itself may
    // survive until the raster thread acknowledges texture unregistration.
    if (capture_item_) {
      if (on_closed_token_.value != 0) {
        capture_item_->remove_Closed(on_closed_token_);
      }
      capture_item_ = nullptr;
    }
  }
]=])

  set(patched "${CMAKE_CURRENT_BINARY_DIR}/p4_webview_capture.cc")
  file(CONFIGURE OUTPUT "${patched}" CONTENT "${implementation}" @ONLY)
  list(REMOVE_ITEM webview_sources "${capture_source}")
  set_property(TARGET "${webview_target}" PROPERTY SOURCES "${webview_sources}")
  target_sources("${webview_target}" PRIVATE "${patched}")
  set_source_files_properties("${patched}" TARGET_DIRECTORY "${webview_target}"
    PROPERTIES INCLUDE_DIRECTORIES "${webview_dir}/custom_platform_view")

  # Flutter unregisters external textures asynchronously on the raster thread.
  # Keep both the callback storage and its raw bridge target alive until then.
  set(platform_source "custom_platform_view/custom_platform_view.cc")
  if(NOT platform_source IN_LIST webview_sources)
    message(FATAL_ERROR "WebView2 texture teardown patch needs review.")
  endif()
  set(original "${webview_dir}/${platform_source}")
  set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${original}")
  file(READ "${original}" implementation)
  p4_replace_capture([=[
    texture_registrar_->UnregisterTexture(texture_id_, nullptr);
]=] [=[
    texture_bridge_->Stop();
    auto bridge = std::shared_ptr<TextureBridge>(std::move(texture_bridge_));
    auto texture = std::shared_ptr<flutter::TextureVariant>(
      std::move(flutter_texture_));
    texture_registrar_->UnregisterTexture(texture_id_, [bridge, texture]() {});
]=])
  set(patched "${CMAKE_CURRENT_BINARY_DIR}/p4_webview_platform_view.cc")
  file(CONFIGURE OUTPUT "${patched}" CONTENT "${implementation}" @ONLY)
  list(REMOVE_ITEM webview_sources "${platform_source}")
  set_property(TARGET "${webview_target}" PROPERTY SOURCES "${webview_sources}")
  target_sources("${webview_target}" PRIVATE
    "${CMAKE_CURRENT_BINARY_DIR}/p4_webview_capture.cc" "${patched}")
  set_source_files_properties("${patched}" TARGET_DIRECTORY "${webview_target}"
    PROPERTIES INCLUDE_DIRECTORIES "${webview_dir}/custom_platform_view")

endif()
