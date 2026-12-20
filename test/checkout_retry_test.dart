import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:parking/api/checkincheckout.dart';

// A checkout whose answer is lost to a Wi-Fi blip is sent once more instead of failing
void main() {
  final url = Uri.parse('http://pc/api/parkinginfo/checkout/');
  const quick = [Duration(milliseconds: 100), Duration(milliseconds: 100)];
  late List<int> answers; // per attempt: an HTTP status, or 0 for "no answer"
  late int attempts;

  setUp(() {
    attempts = 0;
    VehicleService.clientFactory = () => MockClient((request) async {
          final status = answers[attempts++];
          if (status == 0) {
            await Future<void>.delayed(const Duration(seconds: 1));
          }
          return http.Response('{"detail":"ok"}', status);
        });
  });

  tearDown(() => VehicleService.clientFactory = http.Client.new);

  Future<http.Response> send() => VehicleService.postWithRetry(
        url,
        headers: const {},
        body: '{}',
        attempts: quick,
      );

  test('no answer, then the second attempt gets through', () async {
    answers = [0, 200];
    final response = await send();
    expect(response.statusCode, 200);
    expect(attempts, 2);
  });

  test('a normal answer is used at once, without a second attempt', () async {
    answers = [200, 200];
    expect((await send()).statusCode, 200);
    expect(attempts, 1);
  });

  test('a refusal (already checked out) is not retried', () async {
    answers = [400, 200];
    expect((await send()).statusCode, 400);
    expect(attempts, 1);
  });

  test('the server restarting (502) is retried', () async {
    answers = [502, 200];
    expect((await send()).statusCode, 200);
    expect(attempts, 2);
  });

  test('no answer at all gives up after both attempts, so the screen goes offline', () async {
    answers = [0, 0];
    await expectLater(send(), throwsA(isA<TimeoutException>()));
    expect(attempts, 2);
  });

  test('the server still restarting after both attempts counts as offline', () async {
    answers = [503, 503];
    await expectLater(send(), throwsA(isA<http.ClientException>()));
  });

  // Check-in is sent in the background after the slip prints, so it gets a third try
  test('check-in gets three tries: two lost answers, then the third saves it', () async {
    expect(VehicleService.checkinAttempts.length, 3);
    answers = [0, 0, 201];
    final response = await VehicleService.postWithRetry(
      url,
      headers: const {},
      body: '{}',
      attempts: const [
        Duration(milliseconds: 100),
        Duration(milliseconds: 100),
        Duration(milliseconds: 100),
      ],
    );
    expect(response.statusCode, 201);
    expect(attempts, 3);
  });
}
