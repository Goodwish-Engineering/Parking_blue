import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:parking/services/printer_ready.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.example.test/printer');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  void answer(Object? value) => messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'getPrinterStatus') return value;
        return null;
      });
  void fail() => messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: 'NO_PRINTER');
      });

  test('no paper stops the check-in or checkout', () async {
    answer(1);
    expect(await PrinterReady.problem(), PrinterReady.noPaper);
  });

  test('a printer with paper lets it go ahead', () async {
    answer(0);
    expect(await PrinterReady.problem(), isNull);
  });

  test('an unclear answer never holds a car', () async {
    answer(null);
    expect(await PrinterReady.problem(), isNull);
    fail();
    expect(await PrinterReady.problem(), isNull);
  });

}
