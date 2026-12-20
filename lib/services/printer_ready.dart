import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Stops a check-in or checkout while the printer clearly cannot print. Without paper the
/// customer leaves without a slip or bill, and with IRD billing the bill would be counted as
/// printed (its one Original) although nothing came out. Only a definite "no paper" or "cover
/// open" stops the operator: an unclear answer never holds a car at the gate.
class PrinterReady {
  static const _channel = MethodChannel('com.example.test/printer');

  /// What to tell the operator, or null when the printer can print.
  static Future<String?> problem() async {
    try {
      // iPOS printer: 1 = PRINTER_PAPERLESS (see IPosPrinterService.aidl)
      final status = await _channel.invokeMethod('getPrinterStatus');
      return status == 1 ? noPaper : null;
    } catch (_) {
      return null;
    }
  }

  /// Shows the problem and returns false, or returns true when printing can go ahead.
  static Future<bool> ensure(BuildContext context) async {
    final message = await problem();
    if (message == null) return true;
    if (context.mounted) {
      ScaffoldMessenger.of(context).clearSnackBars();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          content: Text(message),
          backgroundColor: Colors.red,
          duration: const Duration(seconds: 6),
        ),
      );
    }
    return false;
  }

  static const noPaper = 'No paper in the printer. Load a new roll, then press again.';
  static const coverOpen = 'The printer cover is open. Close it, then press again.';
}
