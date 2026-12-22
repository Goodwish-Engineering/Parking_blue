import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:parking/api/checkincheckout.dart';
import 'package:parking/auth/api_endpoints.dart';
import 'package:parking/auth/auth_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// IRD bills on the POS. The server makes the bill at checkout (bill number,
/// VAT, sending it to IRD); the POS only prints what the server returns.
class IrdBill {
  static const _billingOnKey = 'ird_billing_on';
  static const divider = '------------------------';

  /// Shown when a paid exit is tried without internet at a mall that issues IRD bills.
  /// The cloud refuses a mall that now runs on its own PC server: what the cloud holds for it is
  /// a view-only copy. A POS still pointed at the cloud has to log in again to be sent to the PC.
  static const movedToPcMessage =
      'This mall now runs on its own PC server. Log out and log in again.';

  static bool isMovedToPc(Map<String, dynamic> response) =>
      (response['response_body'] ?? '').toString().contains('read_only_copy');

  /// A POS on a mall PC reaches it over the mall's Wi-Fi (http://, on the mall network), not the
  /// internet: there, mobile data or a hotspot would only take it off the network the PC is on.
  static bool get onMallPc => ApiEndpoints.isOnsitePc;

  static String get offlineBillMessage => onMallPc
      ? 'Cannot reach the mall PC. Not checked out. Check the Wi-Fi and that the PC is on, then press again.'
      : 'No internet. Not checked out. Turn on hotspot or mobile data, then press again.';

  /// Whether this exit has to wait for the server: always, when it did not answer. Only the
  /// server (the mall's PC, or the cloud) records exits and makes bills, so no checkout
  /// finishes offline, free or paid, billing on or off: nothing is printed or saved, and
  /// pressing again once connected checks the car out.
  static Future<bool> mustWaitForInternet(
    Map<String, dynamic> checkoutResponse,
    double amount,
  ) async =>
      isOffline(checkoutResponse);

  /// The bill to print after a checkout, or null when there is none (billing
  /// off, nothing charged, offline or an older server). The print is recorded
  /// on the server first, so only the first print is the original and later
  /// ones say "Copy of Original (n)".
  static Future<Map<String, dynamic>?> billToPrint(
    Map<String, dynamic> checkoutResponse,
    double amount,
  ) async {
    if (checkoutResponse.containsKey('error')) return null;
    final bill = checkoutResponse['bill'];
    await _rememberBillingOn(checkoutResponse, amount);
    if (bill is! Map) return null;

    final checkoutBill = Map<String, dynamic>.from(bill);
    return await _recordPrint(checkoutBill['bill_id']) ?? checkoutBill;
  }

  /// The bill of a checked-out ticket, to print again; null when it has none (billing off,
  /// or a free exit). The print is recorded on the server first, so the paper says "Copy of
  /// Original (n)". Throws when the server cannot be reached: an unrecorded copy is never
  /// printed, because it would look like a second original.
  static Future<Map<String, dynamic>?> forReprint(String receiptId) async {
    final token = await SecureStorage.getAccessToken();
    final client = VehicleService.clientFactory();
    // Not billing, as far as this POS knows: the plain slip needs nothing from the server, so
    // a weak connection holds the paper up for 2 seconds at most
    final wait = Duration(seconds: await isOn() ? 6 : 2);
    try {
      final found = await client.get(
        Uri.parse('${ApiEndpoints.baseUrl}billing/bills/by-receipt/$receiptId/'),
        headers: {'Authorization': 'Bearer $token'},
      ).timeout(wait);
      if (found.statusCode == 404) return null;
      if (found.statusCode != 200) throw http.ClientException('HTTP ${found.statusCode}');
      // It has a bill, so billing is on: from here a plain slip must not take its place
      await (await SharedPreferences.getInstance()).setBool(_billingOnKey, true);
      final printed = await client.post(
        Uri.parse('${ApiEndpoints.baseUrl}billing/bills/${json.decode(found.body)['bill_id']}/print/'),
        headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer $token'},
      ).timeout(const Duration(seconds: 6));
      if (printed.statusCode != 200) throw http.ClientException('HTTP ${printed.statusCode}');
      return Map<String, dynamic>.from(json.decode(printed.body));
    } finally {
      client.close();
    }
  }

  /// A network error (no HTTP status): the server never answered the checkout.
  static bool isOffline(Map<String, dynamic> checkoutResponse) =>
      checkoutResponse.containsKey('error') &&
      !checkoutResponse.containsKey('status_code');

  /// Whether this mall issues IRD bills, as learnt at login and from online checkouts.
  static Future<bool> isOn() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_billingOnKey) ?? false;
  }

  /// Saves what the server says at login, so even a new or reinstalled POS
  /// marks its offline slips correctly. An older server says nothing.
  static Future<void> rememberFromLogin(Map<String, dynamic> loginResponse) async {
    final billingOn = loginResponse['ird_billing_enabled'];
    if (billingOn is! bool) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_billingOnKey, billingOn);
  }

  static Future<void> _rememberBillingOn(
    Map<String, dynamic> response,
    double amount,
  ) async {
    final bool? billingOn;
    if (response['bill'] is Map) {
      billingOn = true;
    } else if (amount > 0) {
      billingOn = false; // charged but no bill: billing is off (or the server is older)
    } else {
      billingOn = null; // Rs 0 exits never get a bill, so they tell nothing
    }
    if (billingOn == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_billingOnKey, billingOn);
  }

  static Future<Map<String, dynamic>?> _recordPrint(Object? billId) async {
    if (billId == null) return null;
    try {
      final token = await SecureStorage.getAccessToken();
      final response = await http
          .post(
            Uri.parse('${ApiEndpoints.baseUrl}billing/bills/$billId/print/'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $token',
            },
          )
          .timeout(const Duration(seconds: 5));
      if (response.statusCode == 200) {
        return Map<String, dynamic>.from(json.decode(response.body));
      }
      debugPrint('Bill print not recorded: ${response.statusCode}');
    } catch (e) {
      debugPrint('Bill print not recorded: $e');
    }
    return null;
  }

  /// Seller, invoice type and copy label: the top of the bill (IRD Annex 6).
  static List<String> headingLines(Map<String, dynamic> bill) {
    final seller = Map<String, dynamic>.from(bill['seller'] ?? const {});
    return [
      if (_text(seller['name']).isNotEmpty) _text(seller['name']),
      if (_text(seller['address']).isNotEmpty) _text(seller['address']),
      'PAN/VAT No: ${_text(seller['pan'])}',
      if (_text(seller['phone']).isNotEmpty) 'Phone: ${_text(seller['phone'])}',
      '',
      _text(bill['invoice_title']),
      if (_text(bill['copy_label']).isNotEmpty) _text(bill['copy_label']),
      if (bill['is_bill_active'] == false) '*** CANCELLED ***',
    ];
  }

  /// Bill number, dates, buyer, items and the VAT split.
  static List<String> detailLines(Map<String, dynamic> bill) {
    final items = (bill['items'] as List? ?? const [])
        .map((item) => Map<String, dynamic>.from(item as Map));
    final saleDate = _text(bill['transaction_date_bs']);
    final issueDate = _text(bill['invoice_issue_date_bs']);
    return [
      'Bill No: ${_text(bill['bill_no'])}',
      'Fiscal Year: ${_text(bill['fiscal_year'])}',
      'Date: $issueDate (BS)',
      if (saleDate.isNotEmpty && saleDate != issueDate) 'Sale Date: $saleDate (BS)',
      // Annex 6 prints these three on BOTH the tax invoice and the abbreviated one, so
      // the labels are always here and simply stand empty for a visitor who gave nothing.
      "Purchaser's Name: ${_text(bill['customer_name'])}",
      'Address: ${_text(bill['customer_address'])}',
      "Purchaser's PAN: ${_text(bill['customer_pan'])}",
      divider,
      for (final item in items) ...[
        _text(item['description']),
        '${_text(item['quantity'])} x Rs ${_text(item['rate'])} = Rs ${_text(item['amount'])}',
      ],
      divider,
      if (_text(bill['discount']) != '0.00') 'Discount: Rs ${_text(bill['discount'])}',
      'Taxable Amount: Rs ${_text(bill['taxable_amount'])}',
      // Only the full tax invoice carries a VAT line: Annex 6's abbreviated layout goes
      // straight from the taxable amount to the total. The server decides which this is,
      // because the same rule has to hold on the website's print.
      if (bill['show_vat_line'] == true)
        'VAT ${_text(bill['vat_rate'])}%: Rs ${_text(bill['vat_amount'])}',
      'Total: Rs ${_text(bill['total_amount'])}',
      _text(bill['total_in_words']),
      'Paid by: ${_text(bill['payment_method']) == 'QR' ? 'QR' : 'Cash'}',
    ];
  }

  static String _text(Object? value) => (value ?? '').toString().trim();
}
