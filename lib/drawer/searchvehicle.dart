// ignore_for_file: avoid_print, unused_field
import 'package:parking/services/fee_plan.dart';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:parking/api/checkincheckout.dart';
import 'package:parking/checkout/company_bill_fields.dart';
import 'package:parking/auth/api_endpoints.dart';
import 'package:parking/auth/auth_service.dart';
import 'package:parking/database/helper_class.dart';
import 'package:parking/drawer/bill_reason_dialog.dart';
import 'package:parking/home/models/vehicleratemodel.dart';
import 'package:parking/services/ird_bill.dart';
import 'package:parking/services/ird_bill_printer.dart';
import 'package:parking/services/slip_reprint.dart';
import 'package:parking/services/slip_text.dart';

class SearchLostVehicleScreen extends StatefulWidget {
  const SearchLostVehicleScreen({super.key});

  @override
  State<SearchLostVehicleScreen> createState() =>
      _SearchLostVehicleScreenState();
}

class _SearchLostVehicleScreenState extends State<SearchLostVehicleScreen> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  static const _channel = MethodChannel('com.example.test/printer');
  final DatabaseHelper _dbHelper = DatabaseHelper();
  final VehicleService vehicleService = VehicleService();

  final TextEditingController _vehicleNumberController =
      TextEditingController();
  List<dynamic> _searchResults = [];
  // Exit time fixed when the results appear, as on the NB55, so the "Fee Due" shown is
  // exactly what is charged and printed.
  DateTime _quotedAt = DateTime.now();
  bool _isLoading = false;
  bool _isCheckingOut = false;
  final CompanyBill _companyBill = CompanyBill();
  bool _canCancelBills = false;
  String _selectedFilter = 'ALL'; // ALL | PARKED | CHECKED_OUT
  int freeTime = 0;

  List<VehicleRate> vehicleRates = [];
  Map<String, String> parkingSlipDetails = {};

  @override
  void initState() {
    super.initState();
    _loadInitialData();
    _loadCancelRight();
  }

  @override
  void dispose() {
    _vehicleNumberController.dispose();
    _companyBill.dispose();
    super.dispose();
  }

  /// Apart from the rates on purpose: a problem here only hides a button, never the fee.
  Future<void> _loadCancelRight() async {
    try {
      final allowed = await IrdBill.isOn() && await IrdBill.canCancel();
      if (mounted) setState(() => _canCancelBills = allowed);
    } catch (e) {
      debugPrint('Cancel bill stays hidden: $e');
    }
  }

  Future<void> _loadInitialData() async {
    try {
      final slip = await SecureStorage.getParkingSlipDetails();
      final ft = await SecureStorage.getFreeTime();
      final rawRates = await SecureStorage.getParkingRates();
      final rates = <VehicleRate>[];
      for (final item in rawRates) {
        try {
          rates.add(VehicleRate.fromJson(item));
        } catch (_) {}
      }

      if (mounted) {
        setState(() {
          parkingSlipDetails = slip;
          freeTime = ft;
          vehicleRates = rates;
        });
      }
    } catch (e) {
      debugPrint("Error loading search initial data: $e");
    }
  }

  /// The price so far, from the vehicle type's fee plan (the same one checkout uses).
  double? calculateParkingFee(Map<String, dynamic> data) {
    try {
      final checkInTimeStr = data['checkin_time'] ?? data['checkInTime'];
      if (checkInTimeStr == null) return null;

      final checkInTime = checkInTimeStr is DateTime
          ? checkInTimeStr
          : DateTime.parse(checkInTimeStr.toString());

      final vehicleType = data['vehicle_type']?.toString() ?? '';
      final vehicleRate = vehicleRates.firstWhere(
        (v) => v.vehicleType.toLowerCase() == vehicleType.toLowerCase(),
        orElse: () => throw Exception('Vehicle type not found'),
      );
      return vehicleRate
          .plan(freeTime: freeTime)
          .fee(FeePlan.stayMinutes(checkInTime, _quotedAt));
    } catch (_) {
      return null;
    }
  }

  /// Shown when the server did not answer a search.
  static String get noAnswerMessage => ApiEndpoints.isOnsitePc
      ? 'Cannot reach the mall PC. Check the Wi-Fi, then press Search again.'
      : 'No answer from the server. Check the internet (hotspot or mobile data), then press Search again.';

  Future<void> _searchVehicle() async {
    FocusScope.of(context).unfocus();
    final query = _vehicleNumberController.text.trim();
    if (query.isEmpty) return;

    setState(() {
      _isLoading = true;
      _searchResults = [];
    });

    try {
      await _searchVehicleOnline(query);
    } catch (e) {
      // Only the server's answer counts, on a mall PC and on the cloud alike. Records kept
      // on this POS can be out of date (paid at another POS, or an old fee), so they are
      // never shown.
      if (mounted) {
        ScaffoldMessenger.of(context).clearSnackBars();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            content: Text(e is _NoMatch ? 'Not found. Check the vehicle number.' : noAnswerMessage),
            backgroundColor: Colors.orange,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _searchVehicleOnline(String query) async {
    final token = await SecureStorage.getAccessToken();
    // Asked twice, on a new connection each time: a Wi-Fi drop usually lasts a second or two
    http.Response? answer;
    for (final wait in VehicleService.checkoutAttempts) {
      final client = VehicleService.clientFactory();
      try {
        answer = await client.get(
          Uri.parse(
            '${ApiEndpoints.baseUrl}parkinginfo/parking-details/search-vehicle/',
          ).replace(queryParameters: {'query': query}),
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token',
          },
        ).timeout(wait);
        break;
      } catch (e) {
        debugPrint('Search got no answer: $e');
      } finally {
        client.close();
      }
    }
    final response = answer;
    if (response == null) throw Exception('No answer from the server');
    if (response.statusCode == 404) throw const _NoMatch();

    if (response.statusCode == 200 || response.statusCode == 201) {
      final data = json.decode(response.body);
      if (data is List && data.isNotEmpty) {
        setState(() {
          _quotedAt = DateTime.now();
          _searchResults = data.map((v) {
            final m = Map<String, dynamic>.from(v);
            m['checkout_status'] =
                m['checkout_status'] == true || m['checkout_time'] != null;
            return m;
          }).toList();
        });
      } else {
        throw const _NoMatch();
      }
    } else {
      throw Exception('Server error: ${response.statusCode}');
    }
  }

  /// A time from the server or this POS as the slips print it (local time); as given if unreadable.
  String _shownTime(Object? value) {
    final t = DateTime.tryParse(value?.toString() ?? '');
    return t == null ? (value?.toString() ?? '') : SlipText.time(t);
  }

  String formatDateTime(DateTime dt) {
    return '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')} '
        '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}:${dt.second.toString().padLeft(2, '0')}';
  }

  Future<void> handleCheckoutAndPrint({
    required Map<String, dynamic> item,
    required String paymentMethod,
    // The company's details when one asked for a VAT bill
    CompanyBill? company,
  }) async {
    final now = _quotedAt; // the fee and the exit time the operator saw
    final fee = calculateParkingFee(item);
    if (fee == null) return;

    setState(() => _isCheckingOut = true);
    var printed = false;

    try {
      final heading1 = parkingSlipDetails['heading1'] ?? '';
      final heading2 = parkingSlipDetails['heading2'] ?? '';
      final heading3 = parkingSlipDetails['heading3'] ?? '';
      final heading4 = parkingSlipDetails['heading4'] ?? '';
      final fullName = parkingSlipDetails['full_name'] ?? 'Operator';

      final rId = item['receipt_id']?.toString() ?? '';
      final vNo = item['vehicle_number']?.toString() ?? '';
      final vType = item['vehicle_type']?.toString() ?? '';
      final cIn =
          DateTime.tryParse(item['checkin_time']?.toString() ?? '') ?? now;

      // 1. Check out on the server first (same as the checkout screen): it rejects
      //    receipts that are already checked out, so no duplicate is printed,
      //    and it returns the IRD bill. With no answer nothing is printed or
      //    saved: the exit waits for the server.
      final response = await vehicleService.checkOut(
        receiptId: rId,
        vehicleNumber: vNo,
        vehicleType: vType,
        checkoutTime: now.toIso8601String(),
        amount: fee,
        paymentMethod: paymentMethod,
        customerName: company?.customerName ?? '',
        customerAddress: company?.customerAddress ?? '',
        customerPan: company?.customerPan ?? '',
        checkinTime: item['checkin_time']?.toString(),
      );
      if (response.containsKey('status_code')) {
        final body = (response['response_body'] ?? '').toString().toLowerCase();
        final alreadyOut = body.contains('already checked out');
        if (!mounted) return;
        ScaffoldMessenger.of(context).clearSnackBars();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            content: Text(
              alreadyOut
                  ? 'This receipt is already checked out.'
                  : IrdBill.isMovedToPc(response)
                      ? IrdBill.movedToPcMessage
                      : 'Checkout was rejected by server. Please retry.',
            ),
            backgroundColor: alreadyOut ? Colors.orange : Colors.red,
          ),
        );
        if (alreadyOut) _searchVehicle();
        return;
      }
      if (await IrdBill.mustWaitForInternet(response, fee)) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).clearSnackBars();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            content: Text(IrdBill.offlineBillMessage),
            backgroundColor: Colors.red,
            duration: Duration(seconds: 6),
          ),
        );
        return; // nothing printed or saved: pressing again online makes the bill
      }

      // 2. Print the IRD bill, or the usual slip when there is none
      try {
        final billed = await IrdBillPrinter.printIfBilled(
          checkoutResponse: response,
          amount: fee,
          // Same lines, in the same order, as the NB55 app's bill
          parkingLines: [
            'Vehicle Number: $vNo',
            'Vehicle Type: $vType',
            'Receipt ID: $rId',
            'Check-in: ${SlipText.time(cIn)}',
            'Check-out: ${SlipText.time(now)}',
            'Duration: ${SlipText.duration(cIn, now)}',
            'Check-out By: $fullName',
          ],
        );
        if (!billed) {
          await _channel.invokeMethod('setPrinterPrintFontSize', {'fontSize': 35});
          await _channel.invokeMethod('setPrinterPrintAlignment', {'alignment': 1});
          await _channel.invokeMethod('printText', {'text': '$heading1\n$heading2\n$heading3\n$heading4'});
          await _channel.invokeMethod('printerPerformPrint', {'feedLines': 20});

          await _channel.invokeMethod('setPrinterPrintFontSize', {'fontSize': 25});
          await _channel.invokeMethod('setPrinterPrintAlignment', {'alignment': 0});
          await _channel.invokeMethod('printText', {
            // Same lines, in the same order, as the NB55 app's checkout slip
            'text': [
              'Vehicle Number: $vNo',
              'Vehicle Type: $vType',
              'Receipt ID: $rId',
              'Check-in: ${SlipText.time(cIn)}',
              'Check-out: ${SlipText.time(now)}',
              'Duration: ${SlipText.duration(cIn, now)}',
              // A free exit was not paid for, by cash or QR
              if (fee > 0) 'Paid by: ${paymentMethod == 'QR' ? 'QR' : 'Cash'}',
              'Check-out By: $fullName',
            ].join('\n'),
          });
          await _channel.invokeMethod('printerPerformPrint', {'feedLines': 20});

          await _channel.invokeMethod('setPrinterPrintFontSize', {'fontSize': 35});
          await _channel.invokeMethod('setPrinterPrintAlignment', {'alignment': 1});
          await _channel.invokeMethod('printText', {'text': SlipText.total(fee)});
          await _channel.invokeMethod('printerPerformPrint', {'feedLines': 80});
        }
        printed = true;
      } catch (printErr) {
        debugPrint("Printing failed: $printErr");
      }

      // 3. This POS forgets the car: its exit is on the server
      await _dbHelper.forgetVehicle(rId.toString());


      if (!mounted) return;
      HapticFeedback.heavyImpact();

      ScaffoldMessenger.of(context).clearSnackBars();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          backgroundColor: printed ? Colors.green : Colors.orange,
          content: Text(
            !printed
                ? 'Checked out, but the paper did not print. Press Reprint.'
                : '✅ Checkout Successful: $vNo | ${paymentMethod == 'QR' ? 'QR' : 'Cash'} Rs. ${fee.toStringAsFixed(0)}',
          ),
          duration: Duration(seconds: printed ? 2 : 6),
        ),
      );

      // Shown as checked out from what this POS just did, not by asking the server again: a
      // Wi-Fi drop at this moment took the vehicle, and its Reprint button, off the screen
      setState(() {
        _searchResults = [
          for (final v in _searchResults)
            if (v['receipt_id']?.toString() == rId)
              {
                ...Map<String, dynamic>.from(v),
                'checkout_status': true,
                'checkout_time': now.toIso8601String(),
                'amount': fee,
                'payment_method': paymentMethod,
              }
            else
              v,
        ];
      });
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            behavior: SnackBarBehavior.floating,
            content: Text('Checkout failed: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isCheckingOut = false);
    }
  }

  /// Prints the bill or exit slip of a vehicle that has left again; records no new exit.
  Future<void> _reprint(Map<String, dynamic> item) async {
    setState(() => _isCheckingOut = true); // the printer is busy: hold the other buttons too
    String? problem;
    try {
      await SlipReprint.exit(item, parkingSlipDetails);
    } catch (e) {
      debugPrint('Reprint failed: $e');
      problem = e is BillRefused
          ? e.message
          : 'Not printed. Check the connection and the printer, then try again.';
    }
    if (!mounted) return;
    setState(() => _isCheckingOut = false);
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(problem ?? 'Copy printed.'),
        backgroundColor: problem == null ? Colors.green : Colors.red,
        duration: Duration(seconds: problem == null ? 2 : 5),
      ),
    );
  }

  /// Runs [work] on the vehicle's bill with the buttons held, and shows what came of it.
  Future<void> _withBill(
    Map<String, dynamic> item,
    Future<String?> Function(Map<String, dynamic> bill) work,
  ) async {
    setState(() => _isCheckingOut = true);
    String? message;
    Color colour = Colors.green;
    try {
      message = await work(await IrdBill.find('${item['receipt_id']}'));
    } on BillRefused catch (refused) {
      message = refused.message;
      colour = Colors.red;
    }
    if (!mounted) return;
    setState(() => _isCheckingOut = false);
    if (message == null) return; // the operator went back
    ScaffoldMessenger.of(context).clearSnackBars();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(message),
        backgroundColor: colour,
        duration: const Duration(seconds: 5),
      ),
    );
  }

  /// A bill made by mistake: cancelled with a reason, nothing printed.
  Future<void> _cancelBill(Map<String, dynamic> item) => _withBill(item, (bill) async {
        if (bill['is_bill_active'] == false) throw const BillRefused('This bill is already cancelled.');
        if (bill['credit_note'] != null) {
          throw const BillRefused('This bill has a credit note, so it cannot be cancelled.');
        }
        if (!mounted) return null;
        final reason = await askBillReason(
          context,
          title: 'Cancel bill ${bill['bill_no']}?',
          text: 'Vehicle ${item['vehicle_number']}, ${'Rs. ${(double.tryParse('${item['amount']}') ?? 0).toStringAsFixed(0)}'}. Only for a bill made by mistake. '
              'Nothing is printed, and this cannot be undone.',
          hint: 'e.g. Wrong vehicle',
          action: 'Cancel bill',
        );
        if (reason == null) return null;
        await IrdBill.cancel(bill['bill_id'], reason);
        return 'Bill ${bill['bill_no']} is cancelled.';
      });

  /// Money given back to the customer: a credit note is issued and printed. Pressed again, it
  /// prints the same credit note again.
  Future<void> _creditNote(Map<String, dynamic> item) => _withBill(item, (bill) async {
        if (bill['is_bill_active'] == false) {
          throw const BillRefused('This bill is cancelled, so there is nothing to give back.');
        }
        var note = bill['credit_note'] as Map?;
        if (note == null) {
          if (!mounted) return null;
          final reason = await askBillReason(
            context,
            title: 'Give the money back?',
            text: 'Vehicle ${item['vehicle_number']}, bill ${bill['bill_no']}, ${'Rs. ${(double.tryParse('${item['amount']}') ?? 0).toStringAsFixed(0)}'}. '
                'A credit note is printed for the customer. This cannot be undone.',
            hint: 'e.g. Customer charged twice',
            action: 'Credit note',
          );
          if (reason == null) return null;
          note = await IrdBill.issueCreditNote(bill['bill_id'], reason);
        }
        try {
          await SlipReprint.exit(item, parkingSlipDetails, creditNote: Map<String, dynamic>.from(note));
        } catch (e) {
          debugPrint('Credit note not printed: $e');
          throw const BillRefused('The credit note is saved but did not print. Press Credit note again.');
        }
        return 'Credit note printed. Give it to the customer.';
      });

  List<dynamic> get _filteredResults {
    if (_selectedFilter == 'PARKED') {
      return _searchResults.where((v) => v['checkout_status'] != true).toList();
    } else if (_selectedFilter == 'CHECKED_OUT') {
      return _searchResults.where((v) => v['checkout_status'] == true).toList();
    }
    return _searchResults;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: const Color(0xFF6E93B3),
      body: SafeArea(
        child: Column(
          children: [
            // Search Input Header Card
            Container(
              margin: const EdgeInsets.all(12),
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                boxShadow: const [
                  BoxShadow(
                    color: Colors.black12,
                    blurRadius: 6,
                    offset: Offset(0, 2),
                  ),
                ],
              ),
              child: Column(
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _vehicleNumberController,
                          // Number keyboard, as on the NB55 and the check-in screen
                          keyboardType: TextInputType.number,
                          textInputAction: TextInputAction.search,
                          decoration: InputDecoration(
                            hintText: "Enter vehicle number (e.g. 1234)",
                            prefixIcon: const Icon(Icons.search, color: Colors.black54),
                            filled: true,
                            fillColor: const Color(0xFFF0F4F8),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(8),
                              borderSide: BorderSide.none,
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 12,
                            ),
                          ),
                          onSubmitted: (_) => _searchVehicle(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        height: 48,
                        child: ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFF004DE8),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          onPressed: _isLoading ? null : _searchVehicle,
                          child: _isLoading
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Text(
                                  "Search",
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                        ),
                      ),
                    ],
                  ),

                  if (_searchResults.isNotEmpty) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        _filterChip("ALL (${_searchResults.length})", 'ALL'),
                        const SizedBox(width: 6),
                        _filterChip(
                          "PARKED (${_searchResults.where((v) => v['checkout_status'] != true).length})",
                          'PARKED',
                        ),
                        const SizedBox(width: 6),
                        _filterChip(
                          "EXITED (${_searchResults.where((v) => v['checkout_status'] == true).length})",
                          'CHECKED_OUT',
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),

            // Search Results List
            Expanded(
              child: _searchResults.isEmpty && !_isLoading
                  ? const Center(
                      child: Text(
                        "Enter a vehicle number or plate to search",
                        style: TextStyle(color: Colors.white, fontSize: 14),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                      itemCount: _filteredResults.length,
                      itemBuilder: (context, index) {
                        final vehicle = _filteredResults[index];
                        final isCheckedOut = vehicle['checkout_status'] == true;
                        final fee = calculateParkingFee(vehicle);

                        return Card(
                          margin: const EdgeInsets.symmetric(vertical: 5),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                          elevation: 2,
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFF090044),
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Text(
                                        vehicle['vehicle_number']?.toString() ?? '',
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontWeight: FontWeight.bold,
                                          fontSize: 15,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      vehicle['vehicle_type']?.toString() ?? '',
                                      style: TextStyle(
                                        fontWeight: FontWeight.w600,
                                        color: Colors.grey.shade700,
                                      ),
                                    ),
                                    const Spacer(),
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 3,
                                      ),
                                      decoration: BoxDecoration(
                                        color: isCheckedOut
                                            ? Colors.grey.shade200
                                            : Colors.green.shade100,
                                        borderRadius: BorderRadius.circular(4),
                                      ),
                                      child: Text(
                                        isCheckedOut ? "CHECKED OUT" : "PARKED INSIDE",
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.bold,
                                          color: isCheckedOut
                                              ? Colors.grey.shade800
                                              : Colors.green.shade900,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  "Check-in: ${_shownTime(vehicle['checkin_time'])}",
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.grey.shade600,
                                  ),
                                ),
                                // When it left, so staff can see a car has already gone
                                if (isCheckedOut && vehicle['checkout_time'] != null)
                                  Text(
                                    "Check-out: ${_shownTime(vehicle['checkout_time'])}",
                                    style: TextStyle(
                                      fontSize: 12,
                                      color: Colors.grey.shade600,
                                    ),
                                  ),
                                if (vehicle['receipt_id'] != null)
                                  Text(
                                    "Receipt ID: ${vehicle['receipt_id']}",
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: Colors.grey.shade500,
                                    ),
                                  ),
                                const Divider(height: 16),
                                Row(
                                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                  children: [
                                    Text(
                                      isCheckedOut
                                          ? "Amount: ${_rupees(vehicle['amount'])}"
                                          : "Fee Due: ${_rupees(fee)}",
                                      style: TextStyle(
                                        fontSize: 16,
                                        fontWeight: FontWeight.bold,
                                        color: isCheckedOut
                                            ? Colors.grey.shade800
                                            : Colors.green.shade800,
                                      ),
                                    ),
                                    if (!isCheckedOut && fee != null)
                                      Row(
                                        children: [
                                          ElevatedButton.icon(
                                            style: ElevatedButton.styleFrom(
                                              backgroundColor: Colors.green.shade800,
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 10,
                                                vertical: 6,
                                              ),
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(6),
                                              ),
                                            ),
                                            icon: const Icon(
                                              Icons.payments,
                                              size: 15,
                                              color: Colors.white,
                                            ),
                                            label: const Text(
                                              "CASH",
                                              style: TextStyle(
                                                color: Colors.white,
                                                fontWeight: FontWeight.bold,
                                                fontSize: 12,
                                              ),
                                            ),
                                            onPressed: _isCheckingOut
                                                ? null
                                                : () => handleCheckoutAndPrint(
                                                      item: vehicle,
                                                      paymentMethod: 'CASH',
                                                    ),
                                          ),
                                          const SizedBox(width: 6),
                                          ElevatedButton.icon(
                                            style: ElevatedButton.styleFrom(
                                              backgroundColor: const Color(0xFF004DE8),
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 10,
                                                vertical: 6,
                                              ),
                                              shape: RoundedRectangleBorder(
                                                borderRadius:
                                                    BorderRadius.circular(6),
                                              ),
                                            ),
                                            icon: const Icon(
                                              Icons.qr_code,
                                              size: 15,
                                              color: Colors.white,
                                            ),
                                            label: const Text(
                                              "QR",
                                              style: TextStyle(
                                                color: Colors.white,
                                                fontWeight: FontWeight.bold,
                                                fontSize: 12,
                                              ),
                                            ),
                                            onPressed: _isCheckingOut
                                                ? null
                                                : () => handleCheckoutAndPrint(
                                                      item: vehicle,
                                                      paymentMethod: 'QR',
                                                    ),
                                          ),
                                        ],
                                      ),
                                  ],
                                ),
                                Wrap(
                                  alignment: WrapAlignment.end,
                                  children: [
                                    if (isCheckedOut)
                                      TextButton.icon(
                                        icon: const Icon(Icons.print, size: 16),
                                        label: const Text(
                                          'Reprint',
                                          style: TextStyle(fontSize: 12),
                                        ),
                                        onPressed: _isCheckingOut
                                            ? null
                                            : () => _reprint(Map<String, dynamic>.from(vehicle)),
                                      ),
                                    if (isCheckedOut &&
                                        _canCancelBills &&
                                        (double.tryParse('${vehicle['amount']}') ?? 0) > 0) ...[
                                      TextButton.icon(
                                        icon: const Icon(Icons.undo, size: 16, color: Colors.red),
                                        label: const Text(
                                          'Credit note',
                                          style: TextStyle(fontSize: 12, color: Colors.red),
                                        ),
                                        onPressed: _isCheckingOut
                                            ? null
                                            : () => _creditNote(Map<String, dynamic>.from(vehicle)),
                                      ),
                                      TextButton.icon(
                                        icon: const Icon(Icons.cancel_outlined, size: 16, color: Colors.red),
                                        label: const Text(
                                          'Cancel bill',
                                          style: TextStyle(fontSize: 12, color: Colors.red),
                                        ),
                                        onPressed: _isCheckingOut
                                            ? null
                                            : () => _cancelBill(Map<String, dynamic>.from(vehicle)),
                                      ),
                                    ],
                                    if (!isCheckedOut && fee != null)
                                      TextButton.icon(
                                        icon: const Icon(Icons.receipt_long, size: 16),
                                        label: const Text(
                                          'Company bill (VAT invoice)',
                                          style: TextStyle(fontSize: 12),
                                        ),
                                        onPressed: _isCheckingOut
                                            ? null
                                            : () async {
                                                final paid = await askCompanyBill(context, _companyBill);
                                                if (paid == null) return;
                                                await handleCheckoutAndPrint(
                                                  item: vehicle,
                                                  paymentMethod: paid,
                                                  company: _companyBill,
                                                );
                                              },
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _filterChip(String label, String value) {
    final isSelected = _selectedFilter == value;
    return InkWell(
      onTap: () => setState(() => _selectedFilter = value),
      borderRadius: BorderRadius.circular(20),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: isSelected ? const Color(0xFF090044) : Colors.grey.shade200,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.bold,
            color: isSelected ? Colors.white : Colors.black87,
          ),
        ),
      ),
    );
  }
}

/// The server answered, and it has no such vehicle (as opposed to not answering).
class _NoMatch implements Exception {
  const _NoMatch();
}

/// An amount as the slips show it: whole rupees ("Rs. 160", not the server's "160.00").
String _rupees(Object? amount) {
  final value = amount is num ? amount : num.tryParse(amount?.toString() ?? '');
  return 'Rs. ${(value ?? 0).toStringAsFixed(0)}';
}
