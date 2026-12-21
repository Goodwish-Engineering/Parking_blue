import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parking/services/scanner_input.dart';

// The native side sends a scan the same way: into Flutter's channel buffer
Future<void> scan(String code) async {
  ui.channelBuffers.push(
    ScannerInput.channel.name,
    const StandardMethodCodec().encodeMethodCall(MethodCall('onScanData', code)),
    (_) {},
  );
  await Future<void>.delayed(const Duration(milliseconds: 20));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('without the fix, an earlier scan waits for the next listener', () async {
    final seen = <Object?>[];
    ScannerInput.channel.setMethodCallHandler(null);
    await scan('4526');
    ScannerInput.channel.setMethodCallHandler((call) async => seen.add(call.arguments));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(seen, ['4526']);
  });

  test('a scan made before the checkout screen opens is dropped', () async {
    final seen = <String>[];
    ScannerInput.start();
    await scan('4526');
    ScannerInput.listen(seen.add);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(seen, isEmpty);
    await scan('8896');
    expect(seen, ['8896']);
  });

  test('closing the old screen does not silence the new one', () async {
    final first = <String>[], second = <String>[];
    void a(String s) => first.add(s);
    void b(String s) => second.add(s);
    ScannerInput.start();
    ScannerInput.listen(a);
    ScannerInput.listen(b);
    ScannerInput.stop(a);
    await scan('8896');
    expect(second, ['8896']);
    ScannerInput.stop(b);
    await scan('4526');
    expect(first, isEmpty);
    expect(second, ['8896']);
  });
}
