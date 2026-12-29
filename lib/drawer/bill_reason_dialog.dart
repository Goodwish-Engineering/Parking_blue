import 'package:flutter/material.dart';

/// Asks why a bill is being cancelled, or why money is being given back. Returns the reason, or
/// null when the operator changes their mind. A reason is required: it is kept for the tax office.
Future<String?> askBillReason(
  BuildContext context, {
  required String title,
  required String text,
  required String hint,
  required String action,
}) {
  final reason = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(text),
              const SizedBox(height: 12),
              TextField(
                controller: reason,
                autofocus: true,
                maxLength: 255,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  labelText: 'Reason',
                  hintText: hint,
                  border: const OutlineInputBorder(),
                  counterText: '',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Go back')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red, foregroundColor: Colors.white),
            onPressed: reason.text.trim().isEmpty ? null : () => Navigator.pop(context, reason.text.trim()),
            child: Text(action),
          ),
        ],
      ),
    ),
  );
}
