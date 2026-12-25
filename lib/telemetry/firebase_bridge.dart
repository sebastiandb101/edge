// VITAL: use the upstream F-Droid no-op bridge to keep Firebase telemetry disabled.
// No calls are sent to OpenStrap's Firebase project. Original API preserved.

import 'package:flutter/foundation.dart';

class FirebaseTraceHandle {
  const FirebaseTraceHandle._();
  Future<void> stop() async {}
  void putAttribute(String name, String value) {}
}

class FirebaseBridge {
  static Future<void> initialize({Duration? timeout}) async {}

  static bool get isInitialized => false;

  static void setCollectionEnabled(bool value) {}

  static void recordFlutterError(FlutterErrorDetails details, {required bool fatal}) {}

  static void recordError(Object error, StackTrace stack, {required bool fatal, String? reason}) {}

  static void log(String message) {}

  static void setCustomKey(String key, Object value) {}

  static Future<FirebaseTraceHandle> startTrace(String name) async =>
      const FirebaseTraceHandle._();

  static void logEvent(String name, Map<String, Object> parameters) {}
}
