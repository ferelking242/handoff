import '../../../core/services/mobile_background.dart';

/// Keeps the Flutter isolate and its OpenHands sockets alive while the app is
/// in the background. The native foreground service is reused so the phone
/// does not kill the process between history syncs.
class OpenHandsBackgroundKeeper {
  static bool _active = false;

  static Future<void> start() async {
    if (_active) return;
    _active = true;
    try {
      await MobileBackgroundCoordinator.instance.keepAlive();
    } catch (_) {
      _active = false;
    }
  }

  static Future<void> stop() async {
    if (!_active) return;
    _active = false;
    try {
      await MobileBackgroundCoordinator.instance.releaseKeepAlive();
    } catch (_) {
      // The service may already be gone.
    }
  }
}
