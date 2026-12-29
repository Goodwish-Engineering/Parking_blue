import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:parking/api/checkincheckout.dart';
import 'package:parking/auth/api_endpoints.dart';
import 'package:parking/database/helper_class.dart';
import 'package:parking/drawer/searchvehicle.dart';
import 'package:parking/checkout/checkout_screen.dart';
import 'package:parking/home/models/vehicleratemodel.dart';
import 'package:parking/services/scanner_input.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
// ignore: depend_on_referenced_packages
import 'package:sqflite_android/sqflite_android.dart';

// Jho Chhen, 21 Dec: car 5113 was checked out from Search, no paper came, Reprint said
// "Copy printed", and a Wi-Fi drop then took the car off the screen.
void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  SqfliteAndroid.registerWith();
  databaseFactory = databaseFactorySqflitePlugin;
  final paper = <String>[], calls = <String>[], saved = <String>[], read = <String>[];
  late bool printerWorks;
  late Future<http.Response> Function(http.Request) server;
  const rate = {
    'id': 1, 'vehicle_type': 'Car', 'icon': null, 'status': true,
    'hourly_rate': 80, 'half_hourly_rate': 80, 'quarter_hourly_rate': 80,
    'fee_plan': {
      'first': [{'price': 80.0, 'up_to': 60}],
      'repeat': {'every': 60, 'steps': [{'price': 80.0, 'up_to': 60}]},
      'daily_max': null, 'free_minutes': 0, 'grace_minutes': 0,
    },
  };
  final checkIn = DateTime.now().subtract(const Duration(minutes: 90));
  Map<String, Object?> car({bool out = false}) => {
        'receipt_id': 'R1', 'vehicle_number': '5113', 'vehicle_type': 'Car',
        'checkin_time': checkIn.toIso8601String(),
        'checkout_time': out ? DateTime.now().toIso8601String() : null,
        'amount': out ? 160.0 : 0, 'payment_method': 'QR',
      };
  http.Response found({bool out = false}) => http.Response(json.encode([car(out: out)]), 200);
  Future<http.Response> silent() => Completer<http.Response>().future; // connected, never answers

  setUp(() async {
    ScannerInput.start(); // as main() does: scans reach the open checkout screen
    paper.clear();
    calls.clear();
    saved.clear();
    read.clear();
    printerWorks = true;
    ApiEndpoints.baseUrl = 'https://24wheels.test/api/';
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({'access_token': 't', 'parking_rates': json.encode([rate])});
    void mock(String name, Future<Object?>? Function(MethodCall) f) =>
        messenger.setMockMethodCallHandler(MethodChannel(name), f);
    mock('plugins.flutter.io/path_provider', (_) async => '.');
    mock('com.example.test/scanner', (_) async => true);
    mock('com.example.test/printer', (c) async {
      if (c.method.startsWith('print') && !printerWorks) throw PlatformException(code: 'PRINTER_NOT_READY');
      if (c.method == 'printText') paper.add(c.arguments['text']);
      return null;
    });
    mock('com.tekartik.sqflite', (c) async {
      if (c.method == 'getDatabasesPath') return '.';
      if (c.method == 'openDatabase') return {'id': 1};
      final args = c.arguments;
      if (c.method == 'update' || c.method == 'insert') saved.add('${(args as Map)['sql']}');
      if (c.method == 'update') return 1;
      if (c.method != 'query') return null;
      read.add('${args['sql']}');
      if ('${(args as Map)['sql']}'.contains('user_version')) {
        return {'columns': ['user_version'], 'rows': [[3]]};
      }
      return {'columns': <String>[], 'rows': <List<Object?>>[]};
    });
    VehicleService.clientFactory = () => MockClient((r) {
          calls.add(r.url.pathSegments.lastWhere((s) => s.isNotEmpty));
          return server(r);
        });
    await DatabaseHelper().database;
  });
  tearDown(() {
    VehicleService.clientFactory = http.Client.new;
    ApiEndpoints.baseUrl = '';
  });

  Future<void> until(WidgetTester t, bool Function() done, {int seconds = 10}) async {
    for (var i = 0; i < seconds * 20 && !done(); i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(done(), isTrue);
  }

  bool shows(String text) => find.textContaining(text).evaluate().isNotEmpty;

  Future<void> search(WidgetTester t) async {
    await t.binding.setSurfaceSize(const Size(800, 1280));
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: SearchLostVehicleScreen())));
    for (var i = 0; i < 10; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 20));
    }
    await t.enterText(find.byType(TextField).first, '5113');
    await t.tap(find.text('Search'));
  }

  testWidgets('one Wi-Fi drop: Search asks again and finds the car', (t) async {
    server = (_) async => calls.length == 1 ? throw http.ClientException('drop') : found();
    await search(t);
    await until(t, () => shows('PARKED INSIDE'));
    expect(calls, hasLength(2));
  });

  testWidgets("no answer is not called 'not found', and this POS's own notes are never shown", (t) async {
    server = (_) => silent();
    await search(t);
    await until(t, () => shows('No answer from the server'));
    expect(shows('Not found'), isFalse);
    expect(read.where((sql) => sql.contains('parking_records')), isEmpty);
  });

  testWidgets('on a mall PC no answer says so, and nothing local is shown', (t) async {
    ApiEndpoints.baseUrl = 'http://192.168.1.220/api/';
    server = (_) => silent();
    await search(t);
    await until(t, () => shows('Cannot reach the mall PC'));
    expect(read.where((sql) => sql.contains('parking_records')), isEmpty);
  });

  testWidgets('the server has no such vehicle: "Not found", asked once', (t) async {
    server = (_) async => http.Response('{}', 404);
    await search(t);
    await until(t, () => shows('Not found'));
    expect(calls, hasLength(1));
  });

  testWidgets('no paper at checkout: says so, keeps the car, and Reprint prints', (t) async {
    var down = false;
    server = (r) async {
      if (down) return silent();
      return r.method == 'POST' ? http.Response('{}', 200) : found();
    };
    printerWorks = false;
    await search(t);
    await until(t, () => shows('PARKED INSIDE'));
    await t.tap(find.text('QR'));
    await until(t, () => shows('the paper did not print'));
    expect(shows('CHECKED OUT'), isTrue);
    expect(saved.where((sql) => sql.startsWith('DELETE')), isNotEmpty, reason: 'this POS forgets the car');
    expect(saved.where((sql) => !sql.startsWith('DELETE')), isEmpty, reason: 'the exit is not kept on the POS');
    down = true; // the Wi-Fi drops: the car stays on the screen
    printerWorks = true;
    final asked = calls.length;
    final started = DateTime.now();
    await t.tap(find.text('Reprint'));
    await until(t, () => paper.any((p) => p.contains('*** COPY ***')), seconds: 4);
    expect(DateTime.now().difference(started).inMilliseconds, lessThan(3500));
    expect(paper.join('\n'), allOf(contains('5113'), contains('160')));
    expect(calls.length, asked + 1);
    await until(t, () => shows('Copy printed'));
  });

  testWidgets('"Cancel bill" shows only to staff allowed to cancel, and only on a car that paid and left', (t) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('ird_billing_on', true);
    server = (_) async => found(out: true);
    await search(t);
    await until(t, () => shows('Reprint'));
    expect(shows('Cancel bill'), isFalse);

    await prefs.setBool('can_cancel_bill', true);
    await t.pumpWidget(const SizedBox());
    await search(t);
    await until(t, () => shows('Cancel bill'));

    server = (_) async => found();
    await t.tap(find.text('Search'));
    await until(t, () => shows('PARKED INSIDE'));
    expect(shows('Cancel bill'), isFalse);
  });

  testWidgets('Search: a credit note asks why, prints, and prints again without asking', (t) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('ird_billing_on', true);
    await prefs.setBool('can_cancel_bill', true);
    Map<String, Object?>? issued;
    const note = {'credit_note_no': 1, 'document_title': 'CREDIT NOTE', 'subtitle': 'Sales Return', 'reason': 'Charged twice'};
    server = (r) async {
      if (r.url.path.contains('by-receipt')) {
        return http.Response(json.encode({'bill_id': 7, 'bill_no': 23, 'is_bill_active': true, 'credit_note': issued}), 200);
      }
      if (r.method == 'POST') {
        issued = note;
        return http.Response(json.encode({'printable': note}), 201);
      }
      return found(out: true);
    };
    await search(t);
    await until(t, () => shows('Credit note'));
    await t.tap(find.text('Credit note'));
    await until(t, () => shows('Give the money back?'));
    await t.enterText(find.byType(TextField).last, 'Charged twice');
    await t.pump();
    await t.tap(find.widgetWithText(ElevatedButton, 'Credit note'));
    await until(t, () => shows('Credit note printed'));
    expect(paper.join('\n'), contains('CREDIT NOTE'));

    paper.clear();
    await until(t, () => !shows('Give the money back?'));
    await t.tap(find.text('Credit note'));
    await until(t, () => paper.isNotEmpty);
    expect(shows('Give the money back?'), isFalse);
  });

  testWidgets('Reprint with no printer does not say "Copy printed"', (t) async {
    server = (r) async => r.url.path.contains('by-receipt') ? http.Response('{}', 404) : found(out: true);
    printerWorks = false;
    await search(t);
    await until(t, () => shows('CHECKED OUT'));
    expect(find.text('Amount: Rs. 160'), findsOneWidget); // not "Rs. 160.0"
    await t.tap(find.text('Reprint'));
    await until(t, () => shows('Not printed'));
    expect(shows('Copy printed'), isFalse);
  });

  testWidgets('billing off and no internet: not checked out, nothing printed or saved', (t) async {
    server = (r) => r.method == 'POST' ? silent() : Future.value(found());
    await search(t);
    await until(t, () => shows('PARKED INSIDE'));
    await t.tap(find.text('CASH'));
    await until(t, () => shows('Not checked out'), seconds: 12);
    expect(paper, isEmpty);
    expect(saved, isEmpty);
    expect(shows('PARKED INSIDE'), isTrue);
  });

  testWidgets('checkout screen, no printer: the server has the exit and this POS forgets the car', (t) async {
    server = (r) async => r.method == 'POST' ? http.Response('{}', 200) : found();
    printerWorks = false;
    await t.binding.setSurfaceSize(const Size(800, 1280));
    await t.pumpWidget(MaterialApp(
      home: CheckoutScreen(parkingSlipDetails: const {}, vehicleRates: [VehicleRate.fromJson(rate)]),
    ));
    for (var i = 0; i < 15; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 20));
    }
    Future<void> scan() => messenger.handlePlatformMessage(
      'com.example.test/scanner', const StandardMethodCodec().encodeMethodCall(MethodCall('onScanData',
        '5113;Car;R1;${checkIn.toIso8601String()}')), (_) {});
    await scan();
    await until(t, () => shows('Rs. 160'));
    saved.clear();
    await t.tap(find.text('CASH'));
    await until(t, () => shows('the paper did not print'));
    expect(saved, [startsWith('DELETE FROM parking_records')]);
  });

  testWidgets('checkout screen, no answer: not checked out, nothing printed or saved', (t) async {
    server = (_) async => throw http.ClientException('offline');
    await t.binding.setSurfaceSize(const Size(800, 1280));
    await t.pumpWidget(MaterialApp(
      home: CheckoutScreen(parkingSlipDetails: const {}, vehicleRates: [VehicleRate.fromJson(rate)]),
    ));
    for (var i = 0; i < 15; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 20));
    }
    await messenger.handlePlatformMessage(
      'com.example.test/scanner', const StandardMethodCodec().encodeMethodCall(MethodCall('onScanData',
        '5113;Car;R1;${checkIn.toIso8601String()}')), (_) {});
    await until(t, () => shows('Rs. 160'));
    saved.clear();
    await t.tap(find.text('CASH'));
    await until(t, () => shows('Not checked out'), seconds: 12);
    expect(saved, isEmpty);
    expect(paper, isEmpty);
  });

  test('a check-in the server has is deleted from this POS; no answer or a refusal keeps it', () async {
    final db = DatabaseHelper();
    await db.forgetIfServerHasIt({'error': 'SocketException'}, 'R9'); // no answer
    await db.forgetIfServerHasIt({'status_code': 400, 'response_body': '{}'}, 'R9'); // refused
    expect(saved, isEmpty, reason: 'kept for the every-minute upload');
    await db.forgetIfServerHasIt({'detail': 'Check-in already saved', 'repeat': true}, 'R9');
    expect(saved, [startsWith('DELETE FROM parking_records')]);
  });
}
