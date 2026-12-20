import 'package:parking/services/network_recorder.dart';
import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:parking/auth/api_endpoints.dart';
import 'package:parking/auth/auth_service.dart';

class VehicleService {

  /// How long each checkout attempt waits. A Wi-Fi blip usually lasts a second or two, so
  /// when the first attempt gets no answer the POS sends the same checkout once more, on a
  /// new connection, instead of giving up. The server recognises the repeat (same receipt,
  /// exit time, amount and payment) and answers with the saved result and the same bill,
  /// so a retry can never record a second exit or issue a second bill.
  static const List<Duration> checkoutAttempts = [
    Duration(seconds: 3),
    Duration(seconds: 4),
  ];

  /// How long each check-in attempt waits. The check-in is sent in the background after
  /// the slip prints, so it can afford one more try than checkout: three tries cover a
  /// Wi-Fi blip of up to about ten seconds. The server answers a repeated receipt with
  /// "Check-in already saved", so a retry can never make a second record. If all three
  /// fail, the every-minute sync still sends it.
  static const List<Duration> checkinAttempts = [
    Duration(seconds: 3),
    Duration(seconds: 4),
    Duration(seconds: 5),
  ];

  /// Slips whose last checkout got no answer at all. The server may have saved it and the
  /// answer was lost, so the next press for the same slip says so ('pressed_again'), and
  /// the server hands back the saved checkout and its bill instead of "already checked out".
  static final Set<String> _unanswered = {};

  /// Opens the connection for each attempt; tests replace it.
  static http.Client Function() clientFactory = http.Client.new;

  static const Set<int> _gatewayErrors = {502, 503, 504};

  /// POSTs [body], trying again when no answer comes or the server is restarting (a
  /// gateway error). Returns the server's answer, or throws when every attempt failed,
  /// which the screens treat as offline.
  static Future<http.Response> postWithRetry(
    Uri url, {
    required Map<String, String> headers,
    required String body,
    List<Duration> attempts = checkoutAttempts,
  }) async {
    Object lastError = TimeoutException('No attempt was made');
    for (final wait in attempts) {
      final client = clientFactory();
      try {
        final response =
            await client.post(url, headers: headers, body: body).timeout(wait);
        if (!_gatewayErrors.contains(response.statusCode)) return response;
        lastError = http.ClientException(
          'Server not ready (HTTP ${response.statusCode})',
          url,
        );
      } catch (e) {
        lastError = e;
      } finally {
        // Closing also abandons an attempt that is still waiting
        client.close();
      }
    }
    throw lastError;
  }
  Future<Map<String, dynamic>> checkIn({
    required String receiptId,
    required String vehicleNumber,
    required String vehicleType,
    required String checkinTime,
  }) async {
    final url = Uri.parse('${ApiEndpoints.baseUrl}parkinginfo/checkin/');
    final body = json.encode({
      'receipt_id': receiptId,
      'vehicle_number': vehicleNumber,
      'vehicle_type': vehicleType,
      'checkin_time': checkinTime,
    });

    try {
      final token = await SecureStorage.getAccessToken();
      final response = await postWithRetry(
        url,
        headers: {
          "Content-Type": "application/json",
          "Authorization": "Bearer $token",
        },
        body: body,
        attempts: checkinAttempts,
      );

      if (response.statusCode == 200 || response.statusCode == 201) {
        return json.decode(response.body);
      } else {
        return {
          'status_code': response.statusCode,
          'response_body': response.body,
        };
      }
    } catch (e) {
      NetworkRecorder.instance.note('checkin_failed', detail: e.toString());
      return {'error': e.toString()};
    }
  }

  // Updated checkOut method to be async
  Future<Map<String, dynamic>> checkOut({
    required String receiptId,
    required String vehicleNumber,
    required String vehicleType,
    required String checkoutTime,
    required double amount,
    required String paymentMethod,
    // IRD Annex 6: with a buyer's PAN the slip prints as a TAX INVOICE, which is the only
    // version the buyer's employer can reclaim the VAT on. Without one it is an
    // ABBREVIATED TAX INVOICE, which is what a visitor wants and all a visitor needs.
    String customerName = '',
    String customerAddress = '',
    String customerPan = '',
    // From the slip's QR. If the check-in is still waiting on a POS (saved offline), the
    // server saves it from these details just before the checkout.
    String? checkinTime,
  }) async {
    final url = Uri.parse('${ApiEndpoints.baseUrl}parkinginfo/checkout/');
    final pressedAgain = _unanswered.contains(receiptId);
    final body = json.encode({
      'receipt_id': receiptId,
      'vehicle_number': vehicleNumber,
      'vehicle_type': vehicleType,
      'checkout_time': checkoutTime,
      'amount': amount,
      'payment_method': paymentMethod,
      if (customerName.trim().isNotEmpty) 'customer_name': customerName.trim(),
      if (customerAddress.trim().isNotEmpty) 'customer_address': customerAddress.trim(),
      if (customerPan.trim().isNotEmpty) 'customer_pan': customerPan.trim(),
      if (checkinTime != null && checkinTime.isNotEmpty) 'checkin_time': checkinTime,
      if (pressedAgain) 'pressed_again': true,
    });

    try {
      final token = await SecureStorage.getAccessToken();

      final response = await postWithRetry(
        url,
        headers: {
          "Content-Type": "application/json",
          "Authorization": "Bearer $token",
        },
        body: body,
      );
      _unanswered.remove(receiptId);

      if (response.statusCode == 200 || response.statusCode == 201) {
        return json.decode(response.body);
      } else {
        return {
          'error': 'Failed to check out',
          'status_code': response.statusCode,
          'response_body': response.body,
        };
      }
    } catch (e) {
      _unanswered.add(receiptId);
      NetworkRecorder.instance.note('checkout_failed', detail: e.toString());
      return {'error': e.toString()};
    }
  }

  Future<List<dynamic>> searchVehicle({required String query}) async {
    try {
      final token = await SecureStorage.getAccessToken();
      final response = await http
          .get(
            Uri.parse(
              '${ApiEndpoints.baseUrl}parkinginfo/parking-details/search-vehicle/?query=$query',
            ),
            headers: {
              "Content-Type": "application/json",
              "Authorization": "Bearer $token",
            },
          )
          .timeout(const Duration(seconds: 5));

      if (response.statusCode == 200 || response.statusCode == 201) {
        final data = json.decode(response.body);
        if (data is List) return data;
        return [];
      }
      return [];
    } catch (_) {
      return [];
    }
  }
}
