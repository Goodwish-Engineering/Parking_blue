import 'package:flutter/services.dart';

/// The slip scanner. A scan goes only to the checkout screen that is open now.
///
/// Flutter keeps the last message of a channel nobody listens to and delivers it to the
/// next listener, so a slip scanned (or a number typed) on another screen used to open by
/// itself on the checkout screen later: the wrong vehicle, ready to be charged. Listening
/// from the start of the app and dropping scans no checkout screen wants prevents that.
class ScannerInput {
  static const channel = MethodChannel('com.example.test/scanner');
  static ValueChanged<String>? _onScan;

  /// Called once in main(), before the first screen.
  static void start() {
    channel.setMethodCallHandler((call) async {
      final data = call.arguments;
      if (call.method == 'onScanData' && data is String && data.isNotEmpty) {
        _onScan?.call(data);
      }
      return null;
    });
  }

  static void listen(ValueChanged<String> onScan) => _onScan = onScan;

  /// Stops only if [onScan] is still the one listening: when one checkout screen replaces
  /// another, the old one closes after the new one has started.
  static void stop(ValueChanged<String> onScan) {
    if (_onScan == onScan) _onScan = null;
  }
}
