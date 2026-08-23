import 'dart:async';

import 'package:edgez_flutter_sdk/edgez_flutter_sdk.dart';
import 'package:flutter/widgets.dart';
import 'package:get_storage/get_storage.dart';

/// Surfaces an inbound mesh message through the SDK's native notification,
/// which is what reaches the user when the app is backgrounded — a Dart-side
/// listener cannot. Silently degrades if the native side isn't available.
Future<void> _notifyIncomingMessage(
  EdgezConversationMessage message,
  EdgezMeshNode sender,
) async {
  try {
    await meshSession.sdk
        .showIncomingMessageNotification(message: message, sender: sender);
  } catch (_) {
    // Older native build, or Android refused the notification.
  }
}

/// Raises the native CallStyle notification for an incoming mesh call.
///
/// Skipped while the app is in the foreground: the in-app call screen is
/// already showing, and the native notification exists to pull a backgrounded
/// or locked device forward.
Future<void> _notifyIncomingCall(
  EdgezVoiceCallState call,
  EdgezMeshNode caller,
) async {
  if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
    return;
  }
  try {
    await meshSession.sdk
        .showIncomingCallNotification(call: call, caller: caller);
  } catch (_) {
    // Older native build, or Android refused the notification.
  }
}

/// Persists device diagnostic logs to disk (rotated files) so
/// `EdgezMeshSession.restoreDeviceLogs()`/`pruneDeviceLogs()` and the device
/// log page's export have real storage to work with, instead of the
/// session's 500-line in-memory cap being the only copy. Mirrors the
/// vendor's own example app wiring (always constructs one of these and
/// passes it into `EdgezMeshSession`).
final EdgezDeviceLogStore meshDeviceLogStore = EdgezDeviceLogStore();

/// Single session for the lifetime of the app.
///
/// Constructed with `onIncomingMessage`/`onIncomingCall` as the SDK
/// integration guide requires — without them nothing surfaces while the app
/// is backgrounded or the screen is locked.
final EdgezMeshSession meshSession = EdgezMeshSession(
  onIncomingMessage: (message, sender) =>
      unawaited(_notifyIncomingMessage(message, sender)),
  onIncomingCall: (call, caller) => unawaited(_notifyIncomingCall(call, caller)),
  deviceLogStore: meshDeviceLogStore,
);
final GetStorage storage = GetStorage();
final EdgezIdentityStore identityStore = EdgezIdentityStore();

T serviceLocator<T>() {
  if (T == EdgezMeshSession) return meshSession as T;
  if (T == GetStorage) return storage as T;
  if (T == EdgezIdentityStore) return identityStore as T;
  if (T == EdgezDeviceLogStore) return meshDeviceLogStore as T;
  throw StateError('No service registered for $T');
}
