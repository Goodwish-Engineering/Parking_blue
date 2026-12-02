import 'dart:async';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parking/database/background_sync.dart';

void main() {
  group('failedRows: which records stay unsent after an upload', () {
    test('all saved: none', () {
      expect(SyncService.failedRows(201, '{"errors": []}'), <int>{});
      expect(SyncService.failedRows(200, ''), <int>{});
    });

    test('saved except some rows: only those', () {
      const body = '{"created": 48, "errors": [{"row_number": 2, "errors": "x"}, {"row_number": 7, "errors": "y"}]}';
      expect(SyncService.failedRows(207, body), {2, 7});
    });

    test('not accepted: all of them', () {
      expect(SyncService.failedRows(400, '{"error": "File must be a CSV"}'), isNull);
      expect(SyncService.failedRows(500, ''), isNull);
      expect(SyncService.failedRows(401, ''), isNull);
    });

    test("a reply it can't read: all of them", () {
      expect(SyncService.failedRows(207, 'not json'), isNull);
    });
  });

  group('upload time limit', () {
    test('a server that never answers is given up on: all stay unsent', () async {
      final hung = MockClient((_) => Completer<http.Response>().future);
      final watch = Stopwatch()..start();
      final result = await SyncService.uploadCsv(
        'receipt_id,1',
        token: 't',
        client: hung,
        timeout: const Duration(milliseconds: 200),
      );
      expect(result, isNull);
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    });

    test('a server that answers in time is read as before', () async {
      final ok = MockClient((_) async => http.Response('{"errors": [{"row_number": 3}]}', 207));
      final result = await SyncService.uploadCsv('receipt_id,1', token: 't', client: ok);
      expect(result, {3});
    });

    test('no connection at all: all stay unsent', () async {
      final down = MockClient((_) async => throw const SocketException('refused'));
      expect(await SyncService.uploadCsv('x', token: 't', client: down), isNull);
    });
  });

  group('batches: a backlog goes up in pieces', () {
    test('cut in order, the last piece smaller', () {
      final b = SyncService.batches(List.generate(250, (i) => i), 100);
      expect(b.map((x) => x.length), [100, 100, 50]);
      expect(b.expand((x) => x).toList(), List.generate(250, (i) => i));
    });

    test('nothing to send: no pieces', () {
      expect(SyncService.batches(<int>[], 100), isEmpty);
    });
  });
}
