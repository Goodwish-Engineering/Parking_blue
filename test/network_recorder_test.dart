import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:parking/auth/api_endpoints.dart';
import 'package:parking/services/network_recorder.dart';
import 'package:shared_preferences/shared_preferences.dart';

// The POS writes down its own connection state, so an offline checkout can be explained later
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.example.test/network');
  final recorder = NetworkRecorder.instance;
  late Map<String, dynamic> wifi;
  late int serverStatus;
  late List<Map<String, dynamic>> uploads;

  Future<List<Map<String, dynamic>>> stored() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList('network_events_v1') ?? [])
        .map((e) => jsonDecode(e) as Map<String, dynamic>)
        .toList();
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({'access_token': 'tok'});
    ApiEndpoints.baseUrl = 'http://pc/api/';
    recorder.resetForTest();
    wifi = {
      'wifi_enabled': true,
      'ssid': '"ktmparking_2"',
      'bssid': 'ca:54:4d:c8:93:e1',
      'rssi': -55,
      'supplicant': 'COMPLETED',
      'ip': '192.168.1.68',
    };
    serverStatus = 200;
    uploads = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'snapshot') return wifi;
      if (call.method == 'device') return {'device_id': '202505080194', 'model': 'Q1'};
      return null;
    });
    NetworkRecorder.clientFactory = () => MockClient((request) async {
          if (request.method == 'POST') {
            uploads.add(jsonDecode(request.body) as Map<String, dynamic>);
            return http.Response('{"saved":1}', serverStatus);
          }
          return http.Response('ok', 200);
        });
  });

  tearDown(() {
    NetworkRecorder.clientFactory = http.Client.new;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  test('a working connection is noted once, not every 15 seconds', () async {
    await recorder.checkNow();
    await recorder.checkNow();
    final notes = await stored();
    expect(notes.length, 1);
    expect(notes.single['kind'], 'ok');
    expect(notes.single['bssid'], 'ca:54:4d:c8:93:e1');
    expect(notes.single['server_ok'], true);
  });

  test('Wi-Fi switched off, a jump to the extender and no address are each noted', () async {
    await recorder.checkNow();
    wifi = {...wifi, 'wifi_enabled': false, 'supplicant': 'DISCONNECTED', 'bssid': '', 'ip': ''};
    await recorder.checkNow();
    wifi = {...wifi, 'wifi_enabled': true, 'supplicant': 'COMPLETED', 'bssid': '0c:88:32:66:a6:09', 'ip': ''};
    await recorder.checkNow();
    wifi = {...wifi, 'ip': '192.168.1.68'};
    await recorder.checkNow();
    expect((await stored()).map((n) => n['kind']).toList(), ['ok', 'wifi_off', 'no_ip', 'ok']);
    expect((await stored()).last['bssid'], '0c:88:32:66:a6:09');
  });

  test('a server that does not answer is told apart from a Wi-Fi problem', () async {
    NetworkRecorder.clientFactory = () => MockClient((_) async => throw http.ClientException('refused'));
    await recorder.checkNow();
    final note = (await stored()).single;
    expect(note['kind'], 'server_unreachable');
    expect(note['server_ok'], false);
  });

  test('a failed checkout is noted with its error and the Wi-Fi state at that moment', () async {
    await recorder.note('checkout_failed', detail: 'TimeoutException after 0:00:04');
    final note = (await stored()).single;
    expect(note['kind'], 'checkout_failed');
    expect(note['detail'], contains('Timeout'));
    expect(note['rssi'], -55);
  });

  test('notes go up with the device id and are cleared once the server has them', () async {
    await recorder.note('checkout_failed', detail: 'x');
    await recorder.uploadNow();
    expect(uploads.single['device_id'], '202505080194');
    expect((uploads.single['events'] as List).single['kind'], 'checkout_failed');
    expect(await stored(), isEmpty);
  });

  test('a server without the upload address keeps the notes for later', () async {
    serverStatus = 404;
    await recorder.note('checkout_failed', detail: 'x');
    await recorder.uploadNow();
    expect((await stored()).length, 1);
  });
}
