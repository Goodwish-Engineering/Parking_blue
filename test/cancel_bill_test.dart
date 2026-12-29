import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:parking/api/checkincheckout.dart';
import 'package:parking/auth/api_endpoints.dart';
import 'package:parking/checkout/company_bill_fields.dart';
import 'package:parking/drawer/bill_reason_dialog.dart';
import 'package:parking/services/ird_bill.dart';
import 'package:parking/services/slip_reprint.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Cancelling a bill, and giving money back with a credit note, on the POS.
void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final paper = <String>[], calls = <String>[];
  late http.Response Function(http.Request) server;
  // As the server sends it (billing/services.printable_credit_note)
  final note = {
    'credit_note_id': 3, 'document_title': 'CREDIT NOTE', 'subtitle': 'Sales Return',
    'seller': {'name': 'Two Four Wheels', 'pan': '623705456', 'address': 'Kathmandu', 'phone': ''},
    'fiscal_year': '2083.084', 'credit_note_no': 1, 'credit_note_date_bs': '2083.09.13',
    'against_bill_no': 23, 'against_bill_date_bs': '2083.09.12',
    'customer_name': '', 'customer_address': '', 'customer_pan': '', 'reason': 'Wrong vehicle',
    'items': [{'description': 'Parking fee - Bike 4526', 'quantity': 1, 'rate': '35.40', 'amount': '35.40'}],
    'discount': '0.00', 'taxable_amount': '35.40', 'vat_rate': '13', 'vat_amount': '4.60',
    'total_amount': '40.00', 'total_in_words': 'Forty Rupees Only',
  };
  final car = {
    'vehicle_number': '4526', 'vehicle_type': 'Bike', 'receipt_id': 'R1', 'amount': 40.0,
    'payment_method': 'CASH', 'checkin_time': '2026-12-28T09:00:00+05:45',
    'checkout_time': '2026-12-28T10:00:00+05:45',
  };

  setUp(() {
    paper.clear();
    calls.clear();
    ApiEndpoints.baseUrl = 'http://test/api/';
    FlutterSecureStorage.setMockInitialValues({'access_token': 't'});
    SharedPreferences.setMockInitialValues({'ird_billing_on': true});
    messenger.setMockMethodCallHandler(const MethodChannel('com.example.test/printer'), (c) async {
      if (c.method == 'printText') paper.add(c.arguments['text']);
      return null;
    });
    VehicleService.clientFactory = () => MockClient((r) async {
          calls.add('${r.method} ${r.url.path}');
          return server(r);
        });
  });
  tearDown(() {
    VehicleService.clientFactory = http.Client.new;
    ApiEndpoints.baseUrl = '';
  });

  http.Response bill(Map<String, Object?> extra) => http.Response(
      json.encode({'bill_id': 7, 'bill_no': 23, 'is_bill_active': true, 'credit_note': null, ...extra}), 200);
  Future<String> why(Future<void> Function() act) async {
    try {
      await act();
    } on BillRefused catch (e) {
      return e.message;
    }
    return 'done';
  }

  test('a credit note sends the reason and prints as a slip', () async {
    String? sent;
    server = (r) {
      sent = json.decode(r.body)['reason'];
      return http.Response(json.encode({'id': 3, 'printable': note}), 201);
    };
    final got = await IrdBill.issueCreditNote(7, '  Wrong vehicle ');
    expect(sent, 'Wrong vehicle');
    expect(calls, ['POST /api/billing/bills/7/credit-note/']);

    await SlipReprint.exit(car, {'full_name': 'Shanti'}, creditNote: got);
    final slip = paper.join('\n');
    for (final line in [
      'CREDIT NOTE', '(Sales Return)', 'PAN/VAT No: 623705456', 'Credit Note No: 1',
      'Against Bill No: 23', 'Bill Date: 2083.09.12 (BS)', 'Taxable Amount: Rs 35.40', 'VAT 13%: Rs 4.60',
      'Total Returned: Rs 40.00', 'Reason: Wrong vehicle', 'Vehicle Number: 4526', 'Issued By: Shanti',
    ]) {
      expect(slip, contains(line));
    }
    expect(slip, isNot(contains('Paid by')));
    expect(calls, hasLength(1)); // printed from the answer, not asked for again
  });

  test('cancelling sends the reason and prints nothing', () async {
    server = (_) => http.Response('{"is_bill_active": false}', 200);
    await IrdBill.cancel(7, 'Wrong vehicle');
    expect(calls, ['POST /api/billing/bills/7/cancel/']);
    expect(paper, isEmpty);
  });

  test('Reprint of a cancelled bill prints nothing at all, not even a plain slip', () async {
    server = (_) => bill({'is_bill_active': false});
    for (final billingOn in [true, false]) {
      SharedPreferences.setMockInitialValues({'ird_billing_on': billingOn});
      expect(await why(() => SlipReprint.exit(car, {})), contains('cancelled'));
    }
    expect(paper, isEmpty);
    expect(calls.where((c) => c.startsWith('POST')), isEmpty); // no print is counted
  });

  test('refusals say why, in the server\'s own words when it has some', () async {
    server = (_) => http.Response('{"error":"This bill is from an earlier month. Issue a credit note instead."}', 400);
    expect(await why(() => IrdBill.cancel(7, 'x')), contains('earlier month'));
    server = (_) => http.Response('{}', 403);
    expect(await why(() => IrdBill.cancel(7, 'x')), contains('not allowed'));
    server = (_) => http.Response('{}', 404);
    expect(await why(() => IrdBill.find('R1')), contains('no bill'));
    server = (_) => throw http.ClientException('drop');
    expect(await why(() => IrdBill.find('R1')), contains('No answer'));
  });

  test('the button follows what the server said at login', () async {
    await IrdBill.rememberFromLogin({'ird_billing_enabled': true, 'can_cancel_bill': true});
    expect(await IrdBill.canCancel(), isTrue);
    await IrdBill.rememberFromLogin({'ird_billing_enabled': true}); // an older server
    expect(await IrdBill.canCancel(), isFalse);
  });

  testWidgets('a reason is required, and "Go back" does nothing', (t) async {
    String? answer = 'untouched';
    await t.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async => answer = await askBillReason(context,
              title: 'Cancel bill 23?', text: 'Vehicle 4526', hint: '', action: 'Cancel bill'),
          child: const Text('open'),
        ),
      ),
    ));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    await t.tap(find.text('Cancel bill'), warnIfMissed: false);
    await t.pumpAndSettle();
    expect(find.text('Cancel bill 23?'), findsOneWidget); // still asking
    await t.tap(find.text('Go back'));
    await t.pumpAndSettle();
    expect(answer, isNull);

    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'Wrong vehicle');
    await t.pump();
    await t.tap(find.text('Cancel bill'));
    await t.pumpAndSettle();
    expect(answer, 'Wrong vehicle');
  });

  test('a PAN is 9 digits or empty', () {
    expect(CompanyBill.panOk(''), isTrue);
    expect(CompanyBill.panOk(' 987654321 '), isTrue);
    for (final wrong in ['98765432', '9876543210', '98765432A']) {
      expect(CompanyBill.panOk(wrong), isFalse, reason: wrong);
    }
    final bill = CompanyBill()..on = true;
    bill.pan.text = '98765432';
    expect(bill.ready, isFalse);
  });
}
