// Background service — STUB, Planned, not implemented.
//
// The app must always run in the background and send notifications
// (R-020, D-008). This file is only the plan and the entry point the
// rest of the app will call. Do NOT treat it as a working service.
//
// Platform work still needed (see docs/SYNC_AND_BACKGROUND.md):
// - Android: a foreground service, the FOREGROUND_SERVICE manifest
//   permission, the POST_NOTIFICATIONS runtime permission,
//   RECEIVE_BOOT_COMPLETED so the service restarts after a reboot,
//   and wiring in MainActivity / the Android manifest.
// - Windows: autostart on login. There is no Android-style background
//   service on Windows, so this is still an open design point.
// - Notification sending itself (new bank transaction, sync problem)
//   is also not built yet.

/// Entry point for the background service. Planned only.
class BackgroundService {
  /// True only when a real background service is implemented.
  /// Always false until the platform work above is done.
  static bool get isImplemented => false;

  /// Starts the background service. Throws because there is no
  /// service yet. Callers must check [isImplemented] first and must
  /// never assume calling this keeps the app alive.
  static Future<void> start() {
    throw UnimplementedError(
      'Background service is Planned, not implemented. '
      'See docs/SYNC_AND_BACKGROUND.md.',
    );
  }

  /// Stops the background service. No-op until it is implemented.
  static Future<void> stop() async {
    // No service to stop yet.
  }
}
