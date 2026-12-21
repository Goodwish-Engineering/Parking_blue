import 'package:flutter/services.dart';
import 'package:parking/services/ird_bill.dart';
import 'package:parking/services/slip_text.dart';

/// Prints a slip or bill again from Search: the roll ran out, or the paper was lost.
///
/// Nothing is recorded as a new entry or exit. A car still inside gets the same slip, with the
/// same receipt number and QR, so it can leave only once. A car that left gets its bill as
/// "Copy of Original (n)", or the plain slip marked COPY while the mall does not bill.
class SlipReprint {
  static const _channel = MethodChannel('com.example.test/printer');
  static const copyMark = '*** COPY ***';

  static DateTime _time(Object? value) => DateTime.parse('$value').toLocal();

  /// The entry slip's QR, exactly as check-in printed it.
  static String qrData(Map<String, dynamic> item) =>
      '${item['vehicle_number']};${item['vehicle_type']};${item['receipt_id']};'
      '${_time(item['checkin_time']).toIso8601String()}';

  static Future<void> entry(Map<String, dynamic> item, Map<String, String> slip) async {
    await _text(_headings(slip), size: 24, align: 1, feed: 2);
    await _text([
      copyMark,
      'Vehicle Number: ${item['vehicle_number']}',
      'Vehicle Type: ${item['vehicle_type']}',
      'Receipt ID: ${item['receipt_id']}',
      'Check-in: ${SlipText.time(_time(item['checkin_time']))}',
      ..._reprintedBy(slip),
    ], size: 24, align: 1, feed: 20);
    await _channel.invokeMethod('printQRCode', {
      'data': qrData(item),
      'moduleSize': 12,
      'errorCorrectionLevel': 0,
    });
    await _channel.invokeMethod('printerPerformPrint', {'feedLines': 85});
  }

  /// Throws when the server cannot be reached and the mall issues IRD bills.
  static Future<void> exit(Map<String, dynamic> item, Map<String, String> slip) async {
    final amount = double.tryParse('${item['amount']}') ?? 0;
    final checkIn = _time(item['checkin_time']);
    final checkOut = _time(item['checkout_time']);
    Map<String, dynamic>? bill;
    if (amount > 0) {
      try {
        bill = await IrdBill.forReprint('${item['receipt_id']}');
      } catch (_) {
        if (await IrdBill.isOn()) rethrow; // it has a bill: a plain slip must not replace it
      }
    }
    final parking = [
      'Vehicle Number: ${item['vehicle_number']}',
      'Vehicle Type: ${item['vehicle_type']}',
      'Receipt ID: ${item['receipt_id']}',
      'Check-in: ${SlipText.time(checkIn)}',
      'Check-out: ${SlipText.time(checkOut)}',
      'Duration: ${SlipText.duration(checkIn, checkOut)}',
    ];
    if (bill != null) {
      await _text(IrdBill.headingLines(bill), size: 30, align: 1, feed: 2);
      await _text([
        ...IrdBill.detailLines(bill),
        IrdBill.divider,
        ...parking,
        ..._reprintedBy(slip),
      ], size: 25, align: 0, feed: 85);
      return;
    }
    await _text([..._headings(slip), copyMark], size: 35, align: 1, feed: 20);
    await _text([
      ...parking,
      if (amount > 0) 'Paid by: ${item['payment_method'] == 'QR' ? 'QR' : 'Cash'}',
      ..._reprintedBy(slip),
    ], size: 25, align: 0, feed: 20);
    await _text([SlipText.total(amount)], size: 35, align: 1, feed: 80);
  }

  static List<String> _headings(Map<String, String> slip) => [
        for (final key in const ['heading1', 'heading2', 'heading3', 'heading4'])
          if ((slip[key] ?? '').trim().isNotEmpty) slip[key]!.trim(),
      ];

  static List<String> _reprintedBy(Map<String, String> slip) {
    final name = (slip['full_name'] ?? '').trim();
    return name.isEmpty ? const [] : ['Reprinted By: $name'];
  }

  static Future<void> _text(List<String> lines,
      {required int size, required int align, required int feed}) async {
    await _channel.invokeMethod('setPrinterPrintFontSize', {'fontSize': size});
    await _channel.invokeMethod('setPrinterPrintAlignment', {'alignment': align});
    await _channel.invokeMethod('printText', {'text': lines.join('\n')});
    await _channel.invokeMethod('printerPerformPrint', {'feedLines': feed});
  }
}
