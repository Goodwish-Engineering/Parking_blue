import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:parking/api/checkincheckout.dart';
import 'package:parking/checkout/checkout_screen.dart';
import 'package:parking/database/helper_class.dart';
import 'package:parking/drawer/searchvehicle.dart';
import 'package:parking/home/models/vehicleratemodel.dart';
import 'package:parking/services/scanner_input.dart';
import 'package:sqflite/sqflite.dart';
// ignore: depend_on_referenced_packages
import 'package:sqflite_android/sqflite_android.dart';

// The customer looks for cash and the stay passes into the next price step before CASH is
// pressed: what was shown is what is charged, and the exit time sent belongs to that fee.
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  late DateTime checkIn;
  SqfliteAndroid.registerWith(); // the app's database, answered by the fake below
  databaseFactory = databaseFactorySqflitePlugin;
  final sent = <Map<String, dynamic>>[];
  const rate = {
    'id': 1, 'vehicle_type': 'Bike', 'icon': null, 'status': true,
    'hourly_rate': 25, 'half_hourly_rate': 25, 'quarter_hourly_rate': 25,
    'fee_plan': {
      'first': [{'price': 25.0, 'up_to': 60}],
      'repeat': {'every': 60, 'steps': [{'price': 15.0, 'up_to': 15}, {'price': 25.0, 'up_to': 60}]},
      'daily_max': null, 'free_minutes': 0, 'grace_minutes': 0,
    },
  };

  setUp(() async {
    ScannerInput.start(); // as main() does: scans reach the open checkout screen
    sent.clear();
    // 60 min 50 s ago: Rs 25 now, Rs 40 from the 61st minute, 10 seconds later
    checkIn = DateTime.now().subtract(const Duration(minutes: 60, seconds: 50));
    FlutterSecureStorage.setMockInitialValues({'access_token': 't', 'parking_rates': json.encode([rate])});
    void mock(String name, Future<Object?>? Function(MethodCall) f) =>
        messenger.setMockMethodCallHandler(MethodChannel(name), f);
    mock('plugins.flutter.io/path_provider', (_) async => '.');
    mock('com.example.test/printer', (_) async => 0);
    mock('com.example.test/scanner', (_) async => true);
    mock('com.tekartik.sqflite', (c) async {
      if (c.method == 'getDatabasesPath') return '.';
      if (c.method == 'openDatabase') return {'id': 1};
      if (c.method != 'query') return null;
      final sql = '${(c.arguments as Map)['sql']}';
      if (sql.contains('user_version')) return {'columns': ['user_version'], 'rows': [[3]]};
      return {'columns': <String>[], 'rows': <List<Object?>>[]};
    });
    VehicleService.clientFactory = () => MockClient((r) async {
          if (r.method == 'GET') {
            // Search: the server knows the car
            return http.Response(json.encode([{'receipt_id': 'R1', 'vehicle_number': '4526',
              'vehicle_type': 'Bike', 'checkin_time': checkIn.toIso8601String(), 'checkout_time': null}]), 200);
          }
          sent.add(json.decode(r.body));
          return http.Response('{"detail":"no"}', 400);
        });
    await DatabaseHelper().database; // opened before the screens, outside the test's fake clock
  });
  tearDown(() => VehicleService.clientFactory = http.Client.new);

  // Real time passes in small steps, so every fake platform answer is delivered
  Future<void> settle(WidgetTester t, [int ms = 300]) async {
    for (var i = 0; i < ms ~/ 20; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 20));
    }
  }

  Future<void> untilFeeShown(WidgetTester t) async {
    for (var i = 0; i < 40 && find.textContaining('Rs. 25').evaluate().isEmpty; i++) {
      await settle(t, 100);
    }
    expect(find.textContaining('Rs. 25'), findsWidgets);
  }

  // Waits by the clock until the stay is in the 61st minute
  Future<void> untilNextStep(WidgetTester t) async {
    while (DateTime.now().difference(checkIn).inMinutes < 61) {
      await settle(t, 100);
    }
  }

  void check() {
    expect(sent, hasLength(1));
    expect(sent.single['amount'], 25.0);
    final out = DateTime.parse(sent.single['checkout_time']);
    expect(out.difference(checkIn).inMinutes, 60, reason: 'exit time must be when the fee was shown');
  }

  testWidgets('checkout screen: fee and exit time are both from the scan', (t) async {
    await t.binding.setSurfaceSize(const Size(800, 1280));
    await t.pumpWidget(MaterialApp(
      home: CheckoutScreen(parkingSlipDetails: const {}, vehicleRates: [VehicleRate.fromJson(rate)]),
    ));
    await settle(t);
    await binding.defaultBinaryMessenger.handlePlatformMessage(
      'com.example.test/scanner', const StandardMethodCodec().encodeMethodCall(MethodCall('onScanData',
        '4526;Bike;R1;${checkIn.toIso8601String()}')), (_) {});
    await untilFeeShown(t);
    await untilNextStep(t);
    await t.tap(find.text('CASH'));
    for (var i = 0; i < 40 && sent.isEmpty; i++) {
      await settle(t, 100);
    }
    check();
  });

  testWidgets('search screen: the fee shown is the fee charged', (t) async {
    await t.binding.setSurfaceSize(const Size(800, 1280));
    await t.pumpWidget(const MaterialApp(home: SearchLostVehicleScreen()));
    await settle(t);
    await t.enterText(find.byType(TextField).first, '4526');
    await t.tap(find.text('Search'));
    await untilFeeShown(t);
    expect(find.text('Reprint'), findsNothing); // an entry slip is never reprinted
    await untilNextStep(t);
    await t.tap(find.text('CASH'));
    for (var i = 0; i < 40 && sent.isEmpty; i++) {
      await settle(t, 100);
    }
    check();
  });
}
