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
    if (bill is! Map || bill['is_bill_active'] == false) return null;

    final checkoutBill = Map<String, dynamic>.from(bill);
    return await _recordPrint(checkoutBill['bill_id']) ?? checkoutBill;
  }

  /// The bill of a checked-out ticket, to print again; null when it has none (billing off,
  /// or a free exit). The print is recorded on the server first, so the paper says "Copy of
  /// Original (n)". Throws when the server cannot be reached: an unrecorded copy is never
  /// printed, because it would look like a second original.
  ///
  /// Throws a [BillRefused] for a cancelled bill, which is never printed again.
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
      if (json.decode(found.body)['is_bill_active'] == false) {
        throw const BillRefused('This bill was cancelled. A cancelled bill is not printed.');
      }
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

  static const _canCancelKey = 'can_cancel_bill';

  /// Whether this operator may cancel bills and issue credit notes, as the server said at login. The server checks
  /// again when a bill is cancelled; this only decides whether the button is shown.
  static Future<bool> canCancel() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_canCancelKey) ?? false;
  }

  static const _noAnswer = 'No answer from the server. Check the connection, then try again.';

  /// The bill of a checked-out ticket as it stands now: whether it is still active, and its
  /// credit note if it has one. Throws a [BillRefused] with words for the operator.
  static Future<Map<String, dynamic>> find(String receiptId) async {
    final found = await _ask('GET', 'billing/bills/by-receipt/$receiptId/');
    if (found.statusCode == 404) throw const BillRefused('This exit has no bill.');
    if (found.statusCode != 200) throw BillRefused('Not done (error ${found.statusCode}).');
    return Map<String, dynamic>.from(json.decode(found.body));
  }

  /// Cancels a bill made by mistake. Nothing is printed: the bill stays in the reports.
  static Future<void> cancel(Object? billId, String reason) =>
      _reverse('billing/bills/$billId/cancel/', reason);

  /// Gives a bill's money back and returns the credit note to print.
  static Future<Map<String, dynamic>> issueCreditNote(Object? billId, String reason) async =>
      Map<String, dynamic>.from((await _reverse('billing/bills/$billId/credit-note/', reason))['printable']);

  static Future<Map<String, dynamic>> _reverse(String path, String reason) async {
    final done = await _ask('POST', path, body: {'reason': reason.trim()});
    if (done.statusCode == 200 || done.statusCode == 201) {
      return Map<String, dynamic>.from(json.decode(done.body));
    }
    if (done.statusCode == 403) throw const BillRefused('You are not allowed to do this. Ask the manager.');
    Object? said;
    try {
      said = json.decode(done.body)['error']; // the server says why, in plain words
    } catch (_) {}
    throw BillRefused(said is String ? said : 'Not done (error ${done.statusCode}).');
  }

  static Future<http.Response> _ask(String method, String path, {Object? body}) async {
    final client = VehicleService.clientFactory();
    try {
      final request = http.Request(method, Uri.parse('${ApiEndpoints.baseUrl}$path'))
        ..headers.addAll({
          'Content-Type': 'application/json',
          'Authorization': 'Bearer ${await SecureStorage.getAccessToken()}',
        });
      if (body != null) request.body = json.encode(body);
      return await http.Response.fromStream(await client.send(request)).timeout(const Duration(seconds: 8));
    } catch (_) {
      throw const BillRefused(_noAnswer);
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
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_canCancelKey, loginResponse['can_cancel_bill'] == true);
    final billingOn = loginResponse['ird_billing_enabled'];
    if (billingOn is! bool) return;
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

  /// Whether this paper is a credit note (IRD's Sales Return bill).
  static bool isCreditNote(Map<String, dynamic> paper) => paper['credit_note_no'] != null;

  /// Seller, then the paper's title and copy label: the top of a bill or a credit note.
  static List<String> headingLines(Map<String, dynamic> bill) {
    final seller = Map<String, dynamic>.from(bill['seller'] ?? const {});
    return [
      if (_text(seller['name']).isNotEmpty) _text(seller['name']),
      if (_text(seller['address']).isNotEmpty) _text(seller['address']),
      'PAN/VAT No: ${_text(seller['pan'])}',
      if (_text(seller['phone']).isNotEmpty) 'Phone: ${_text(seller['phone'])}',
      '',
      if (isCreditNote(bill)) ...[
        _text(bill['document_title']),
        '(${_text(bill['subtitle'])})',
      ] else
        _text(bill['invoice_title']),
      if (_text(bill['copy_label']).isNotEmpty) _text(bill['copy_label']),
    ];
  }

  /// Bill number, dates, buyer, items and the price; for a credit note, the bill it reverses
  /// and why. The server decides which price lines a bill shows, so that the POS and the
  /// website cannot drift apart: VAT separately on a tax invoice, VAT included on an
  /// abbreviated one (VAT Rules 2053, Schedules 5 and 6).
  static List<String> detailLines(Map<String, dynamic> bill) {
    final items = (bill['items'] as List? ?? const [])
        .map((item) => Map<String, dynamic>.from(item as Map));
    final note = isCreditNote(bill);
    return [
      if (note) ...[
        'Credit Note No: ${_text(bill['credit_note_no'])}',
        'Fiscal Year: ${_text(bill['fiscal_year'])}',
        'Date: ${_text(bill['credit_note_date_bs'])} (BS)',
        'Against Bill No: ${_text(bill['against_bill_no'])}',
        'Bill Date: ${_text(bill['against_bill_date_bs'])} (BS)',
      ] else ...[
        'Bill No: ${_text(bill['bill_no'])}',
        'Fiscal Year: ${_text(bill['fiscal_year'])}',
        'Transaction Date: ${_text(bill['transaction_date_bs'])}',
        'Invoice Date: ${_text(bill['invoice_issue_date_bs'])}',
      ],
      if (_text(bill['tax_rate_line']).isNotEmpty) _text(bill['tax_rate_line']),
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
      if (_text(bill['discount']).isNotEmpty) 'Discount: Rs ${_text(bill['discount'])}',
      // An older server does not say, and it always wanted the taxable amount
      if (note || bill['show_taxable_line'] != false)
        'Taxable Amount: Rs ${_text(bill['taxable_amount'])}',
      if (note ? _text(bill['vat_rate']) != '0' : bill['show_vat_line'] == true)
        'VAT ${_text(bill['vat_rate'])}%: Rs ${_text(bill['vat_amount'])}',
      '${note ? 'Total Returned' : 'Total'}: Rs ${_text(bill['total_amount'])}',
      _text(bill['total_in_words']),
      if (note)
        'Reason: ${_text(bill['reason'])}'
      else
        'Paid by: ${_text(bill['payment_method']) == 'QR' ? 'QR' : 'Cash'}',
    ];
  }

  static String _text(Object? value) => (value ?? '').toString().trim();
}

/// The server did not do what was asked with a bill; [message] tells the operator why.
class BillRefused implements Exception {
  final String message;
  const BillRefused(this.message);

  @override
  String toString() => message;
}
