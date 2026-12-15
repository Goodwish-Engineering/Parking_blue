import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:parking/auth/api_endpoints.dart';
import 'package:parking/auth/auth_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Notes about this POS's own connection, so an offline checkout can be explained later.
///
/// Every 15 seconds it reads the Wi-Fi state (on/off, which box, signal, address) and asks
/// the server a cheap question. A note is kept only when something CHANGES, plus one every
/// five minutes, so a quiet day is a few hundred short rows. Notes wait on the device and go
/// up once a minute; Android's own Wi-Fi history only reaches back about a day.
///
/// It must never disturb the parking work: every step is caught, nothing here throws, and
/// a server without the upload address (older version) simply leaves the notes waiting.
class NetworkRecorder {
  NetworkRecorder._();
  static final NetworkRecorder instance = NetworkRecorder._();

  static const MethodChannel _channel = MethodChannel('com.example.test/network');
  static const String _storeKey = 'network_events_v1';
  static const int _maxStored = 1000;
  static const int _maxPerUpload = 200;
  static const String appVersion = 'netlog-1';
  static const Duration _checkEvery = Duration(seconds: 15);
  static const Duration _heartbeatEvery = Duration(minutes: 5);

  /// Swapped for a fake in tests.
  @visibleForTesting
  static http.Client Function() clientFactory = http.Client.new;

  Timer? _checkTimer;
  Timer? _uploadTimer;
  bool _checking = false;
  bool _uploading = false;
  String _lastSignature = '';
  DateTime _lastNote = DateTime.fromMillisecondsSinceEpoch(0);
  Map<String, dynamic>? _device;

  void start() {
    if (_checkTimer != null) return;
    _checkTimer = Timer.periodic(_checkEvery, (_) => _check());
    _uploadTimer = Timer.periodic(const Duration(minutes: 1), (_) => _upload());
    _check();
  }

  @visibleForTesting
  Future<void> checkNow() => _check();

  @visibleForTesting
  Future<void> uploadNow() => _upload();

  @visibleForTesting
  void resetForTest() {
    _checkTimer?.cancel();
    _uploadTimer?.cancel();
    _checkTimer = null;
    _uploadTimer = null;
    _checking = false;
    _uploading = false;
    _lastSignature = '';
    _lastNote = DateTime.fromMillisecondsSinceEpoch(0);
    _device = null;
  }

  /// Something the app itself saw fail, e.g. a checkout that had to be saved offline.
  Future<void> note(String kind, {String detail = ''}) async {
    try {
      final snap = await _snapshot();
      await _store({...snap, 'kind': kind, 'detail': _clip(detail), 'at': _now()});
    } catch (_) {}
  }

  Future<void> _check() async {
    if (_checking) return;
    _checking = true;
    try {
      final snap = await _snapshot();
      final probe = await _probe();
      final kind = _kindFor(snap, probe);
      final signature = [kind, snap['bssid'], snap['ip']].join('|');
      final now = DateTime.now();
      final changed = signature != _lastSignature;
      if (changed || now.difference(_lastNote) >= _heartbeatEvery) {
        _lastSignature = signature;
        _lastNote = now;
        await _store({
          ...snap,
          ...probe,
          'kind': changed ? kind : 'heartbeat',
          'detail': _clip('${probe['detail']} sup=${snap['supplicant']} f=${snap['freq']} link=${snap['link_mbps']}'),
          'at': _now(),
        });
      }
    } catch (_) {
    } finally {
      _checking = false;
    }
  }

  String _kindFor(Map<String, dynamic> snap, Map<String, dynamic> probe) {
    if (snap['error'] != null) return 'probe_error';
    if (snap['wifi_enabled'] == false) return 'wifi_off';
    if (snap['supplicant'] != 'COMPLETED') return 'wifi_not_connected';
    if ((snap['ip'] ?? '').toString().isEmpty) return 'no_ip';
    if (probe['server_ok'] != true) return 'server_unreachable';
    return 'ok';
  }

  Future<Map<String, dynamic>> _snapshot() async {
    try {
      return await _channel.invokeMapMethod<String, dynamic>('snapshot') ?? {};
    } catch (e) {
      return {'error': e.toString()};
    }
  }

  Future<Map<String, dynamic>> _probe() async {
    final watch = Stopwatch()..start();
    if (ApiEndpoints.baseUrl.isEmpty) return {'server_ok': null, 'detail': 'no server address yet'};
    final client = clientFactory();
    try {
      final response = await client
          .get(Uri.parse('${ApiEndpoints.baseUrl}tenant/central-resolver/'))
          .timeout(const Duration(seconds: 3));
      return {
        'server_ok': response.statusCode < 500,
        'latency_ms': watch.elapsedMilliseconds,
        'detail': 'http ${response.statusCode}',
      };
    } on TimeoutException {
      return {'server_ok': false, 'latency_ms': watch.elapsedMilliseconds, 'detail': 'no answer in 3s'};
    } catch (e) {
      return {'server_ok': false, 'latency_ms': watch.elapsedMilliseconds, 'detail': _clip('${e.runtimeType}: $e')};
    } finally {
      client.close();
    }
  }

  Future<Map<String, dynamic>> _deviceInfo() async {
    if (_device != null) return _device!;
    try {
      _device = await _channel.invokeMapMethod<String, dynamic>('device') ?? {};
    } catch (_) {
      _device = {};
    }
    return _device!;
  }

  Future<void> _store(Map<String, dynamic> event) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList(_storeKey) ?? <String>[];
      list.add(jsonEncode(event));
      if (list.length > _maxStored) list.removeRange(0, list.length - _maxStored);
      await prefs.setStringList(_storeKey, list);
    } catch (_) {}
  }

  Future<void> _upload() async {
    if (_uploading || ApiEndpoints.baseUrl.isEmpty) return;
    _uploading = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList(_storeKey) ?? <String>[];
      if (list.isEmpty) return;
      final token = await SecureStorage.getAccessToken();
      if (token == null || token.isEmpty) return;
      final batch = list.take(_maxPerUpload).toList();
      final device = await _deviceInfo();
      final client = clientFactory();
      final http.Response response;
      try {
        response = await client
          .post(
            Uri.parse('${ApiEndpoints.baseUrl}parkinginfo/pos-network-log/'),
            headers: {'Content-Type': 'application/json', 'Authorization': 'Bearer $token'},
            body: jsonEncode({
              'device_id': device['device_id'] ?? 'unknown',
              'device_model': device['model'] ?? '',
              'app_version': appVersion,
              'events': batch.map((e) => jsonDecode(e)).toList(),
            }),
          )
          .timeout(const Duration(seconds: 10));
      } finally {
        client.close();
      }
      if (response.statusCode >= 200 && response.statusCode < 300) {
        // Re-read: notes may have been added while this batch was on its way
        final now = prefs.getStringList(_storeKey) ?? <String>[];
        await prefs.setStringList(_storeKey, now.length >= batch.length ? now.sublist(batch.length) : <String>[]);
      }
    } catch (e) {
      debugPrint('network notes not sent: $e');
    } finally {
      _uploading = false;
    }
  }

  static String _now() => DateTime.now().toIso8601String();

  static String _clip(String text) => text.length > 250 ? text.substring(0, 250) : text;
}
