import 'dart:io';

import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';

/// Reveals private favorites only after the operating system verifies the user.
Future<bool> authenticatePrivateFavorites() async {
  try {
    return await LocalAuthentication().authenticate(
      localizedReason: 'Unlock private favorites in P4Player',
    );
  } on LocalAuthException {
    return false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}

const _previewChannel = MethodChannel('p4player/private_favorites_preview');

/// Suppresses Android task thumbnails while a private surface is visible.
Future<void> setPrivateFavoritesPreviewProtected(bool enabled) async {
  if (Platform.isAndroid) {
    await _previewChannel.invokeMethod<void>('setProtected', enabled);
  }
}
