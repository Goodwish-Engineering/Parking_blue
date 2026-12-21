import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:parking/api/checkincheckout.dart';
import 'package:parking/auth/api_endpoints.dart';
import 'package:parking/services/ird_bill.dart';
import 'package:parking/services/slip_reprint.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final paper = <String>[];
  final calls = <String>[];
  late int Function(http.Request) status;
  String? qr;
  const slip = {'heading1': 'Jho Chhen Parking', 'full_name': 'Shanti'};
  final inside = {
    'vehicle_number': '4526', 'vehicle_type': 'Bike', 'receipt_id': 'R1',
    'checkin_time': '2026-12-21T09:52:21.224566+05:45', 'checkout_status': false,
  };
  final left = {
    ...inside, 'checkout_status': true, 'amount': 40.0, 'payment_method': 'QR',
    'checkout_time': '2026-12-21T10:55:00+05:45',
  };

  setUp(() {
    paper.clear();
    calls.clear();
    qr = null;
    status = (_) => 200;
    ApiEndpoints.baseUrl = 'http://test/api/';
    FlutterSecureStorage.setMockInitialValues({'access_token': 't'});
    SharedPreferences.setMockInitialValues({});
    messenger.setMockMethodCallHandler(const MethodChannel('com.example.test/printer'), (c) async {
      if (c.method == 'printText') paper.add(c.arguments['text']);
      if (c.method == 'printQRCode') qr = c.arguments['data'];
      return null;
    });
    VehicleService.clientFactory = () => MockClient((r) async {
          calls.add('${r.method} ${r.url.path}');
          final code = status(r);
          if (code == 0) throw http.ClientException('no answer');
          return http.Response(
            json.encode({
              'bill_id': 7, 'bill_no': 120, 'fiscal_year': '2083.084', 'items': [],
              'invoice_title': 'ABBREVIATED TAX INVOICE', 'seller': {'name': '24 Wheels', 'pan': '1'},
              if (r.method == 'POST') 'copy_label': 'Copy of Original (1)',
            }),
            code,
          );
        });
  });
  tearDown(() {
    VehicleService.clientFactory = http.Client.new;
    ApiEndpoints.baseUrl = '';
  });

  test('a car still inside gets the same receipt and QR, marked COPY, and nothing is sent', () async {
    await SlipReprint.entry(inside, slip);
    final text = paper.join('\n');
    expect(text, contains('*** COPY ***'));
    expect(text, contains('Receipt ID: R1'));
    expect(text, contains('Reprinted By: Shanti'));
    final parts = qr!.split(';');
    expect(parts.take(3), ['4526', 'Bike', 'R1']);
    expect(DateTime.parse(parts[3]).toUtc(), DateTime.utc(2026, 12, 21, 4, 7, 21, 224, 566));
    expect(calls, isEmpty);
  });

  test('a car that left gets its bill as a counted copy', () async {
    await SlipReprint.exit(left, slip);
    expect(calls, ['GET /api/billing/bills/by-receipt/R1/', 'POST /api/billing/bills/7/print/']);
    expect(paper.join('\n'), contains('Copy of Original (1)'));
    expect(paper.join('\n'), contains('120'));
  });

  test('no bill (billing off): the plain slip, marked COPY, with the saved time and money', () async {
    status = (_) => 404;
    await SlipReprint.exit(left, slip);
    final text = paper.join('\n');
    expect(text, contains('*** COPY ***'));
    expect(text, contains('Paid by: QR'));
    expect(text, contains('40'));
    expect(text, isNot(contains('INVOICE')));
  });

  test('billing on and the server does not answer: nothing is printed', () async {
    await IrdBill.rememberFromLogin({'ird_billing_enabled': true});
    status = (_) => 0;
    await expectLater(SlipReprint.exit(left, slip), throwsA(anything));
    expect(paper, isEmpty);
  });

  test('the copy could not be counted: nothing is printed', () async {
    await IrdBill.rememberFromLogin({'ird_billing_enabled': true});
    status = (r) => r.method == 'POST' ? 500 : 200;
    await expectLater(SlipReprint.exit(left, slip), throwsA(anything));
    expect(paper, isEmpty);
  });

  test('billing off and no connection: the plain copy still prints', () async {
    status = (_) => 0;
    await SlipReprint.exit(left, slip);
    expect(paper.join('\n'), contains('*** COPY ***'));
  });
}
