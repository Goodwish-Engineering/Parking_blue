import 'package:flutter_test/flutter_test.dart';
import 'package:parking/auth/api_endpoints.dart';

void main() {
  test('a mall PC on the local network counts as on-site', () {
    expect(ApiEndpoints.isPrivateAddress('http://192.168.1.220/api/'), isTrue);
    expect(ApiEndpoints.isPrivateAddress('http://10.0.0.5/api/'), isTrue);
    expect(ApiEndpoints.isPrivateAddress('http://172.20.1.2:8000/api/'), isTrue);
  });

  test('the cloud does not', () {
    expect(ApiEndpoints.isPrivateAddress('https://twofour.goodwish.com.np/api/'), isFalse);
    expect(ApiEndpoints.isPrivateAddress('http://202.51.95.238/api/'), isFalse);
    expect(ApiEndpoints.isPrivateAddress('http://172.32.0.1/api/'), isFalse);
    expect(ApiEndpoints.isPrivateAddress(''), isFalse);
  });
}
