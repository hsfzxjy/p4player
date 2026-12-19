package io.github.hsfzxjy.p4player

import android.view.Window
import android.view.WindowManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

internal object PrivateFavoritesPreview {
    fun configure(window: Window, messenger: BinaryMessenger): MethodChannel =
        MethodChannel(messenger, "p4player/private_favorites_preview").apply {
            setMethodCallHandler { call, result ->
                if (call.method != "setProtected") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val enabled = call.arguments as? Boolean
                if (enabled == null) {
                    result.error("invalid_preview_state", "Expected a Boolean", null)
                    return@setMethodCallHandler
                }
                val flag = WindowManager.LayoutParams.FLAG_SECURE
                if (enabled) window.addFlags(flag) else window.clearFlags(flag)
                result.success(null)
            }
        }
}
