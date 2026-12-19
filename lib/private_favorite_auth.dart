import 'dart:io';

import 'package:flutter/services.dart';
import 'package:local_auth/local_auth.dart';

enum PrivateFavoriteVerification {
  verified,
  incomplete,
  focusLost,
  unavailable,
  tryAgain,
  failed,
}

/// Reveals private favorites only after the operating system verifies the user.
Future<PrivateFavoriteVerification> authenticatePrivateFavorites({
  LocalAuthentication? authentication,
  bool? windows,
}) async {
  final auth = authentication ?? LocalAuthentication();
  try {
    // The Windows plugin can report an unavailable verifier as an exception
    // before showing any system UI. Check availability without requesting
    // biometrics specifically, so a supported Hello PIN works too.
    if ((windows ?? Platform.isWindows) && !await auth.isDeviceSupported()) {
      return PrivateFavoriteVerification.unavailable;
    }
    final approved = await auth.authenticate(
      localizedReason: 'Unlock private favorites in P4Player',
    );
    return approved
        ? PrivateFavoriteVerification.verified
        : PrivateFavoriteVerification.incomplete;
  } on LocalAuthException catch (error) {
    return switch (error.code) {
      LocalAuthExceptionCode.noCredentialsSet ||
      LocalAuthExceptionCode.noBiometricsEnrolled ||
      LocalAuthExceptionCode.noBiometricHardware =>
        PrivateFavoriteVerification.unavailable,
      LocalAuthExceptionCode.userCanceled ||
      LocalAuthExceptionCode.systemCanceled ||
      LocalAuthExceptionCode.timeout => PrivateFavoriteVerification.incomplete,
      LocalAuthExceptionCode.authInProgress ||
      LocalAuthExceptionCode.biometricHardwareTemporarilyUnavailable ||
      LocalAuthExceptionCode.temporaryLockout =>
        PrivateFavoriteVerification.tryAgain,
      _ => PrivateFavoriteVerification.failed,
    };
  } on PlatformException {
    return PrivateFavoriteVerification.failed;
  } on MissingPluginException {
    return PrivateFavoriteVerification.failed;
  }
}

const _previewChannel = MethodChannel('p4player/private_favorites_preview');

/// Suppresses Android task thumbnails while a private surface is visible.
Future<void> setPrivateFavoritesPreviewProtected(bool enabled) async {
  if (Platform.isAndroid) {
    await _previewChannel.invokeMethod<void>('setProtected', enabled);
  }
}
