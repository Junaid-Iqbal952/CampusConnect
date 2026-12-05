import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_service.dart';
import 'auth_session.dart';
import 'rental_request_api.dart';
import 'styles.dart';

/// SCRUM-39 + SCRUM-49: "Approve request?" with a "Rent until" date and time.
///
/// For the pending requests list (SCRUM-38). Put it on an Approve button:
///
///   onPressed: () async {
///     final approved = await confirmAndApproveRequest(
///       context,
///       requestId: request.requestId,
///       borrowerName: request.borrowerName,
///       listingName: request.listingName,
///       maxDurationDays: listing.maxDuration, // optional: limits the date picker
///     );
///     if (approved) reloadRequests();   // the others are now declined
///   },
///
/// On approve the backend starts the rental now, ends it at the chosen time,
/// declines the other requests and marks the listing Active (it leaves the feed).
/// Returns true if approved. Shows the result (or error) itself.
Future<bool> confirmAndApproveRequest(
  BuildContext context, {
  required int requestId,
  required String borrowerName,
  required String listingName,
  int? maxDurationDays,
  RentalRequestApi? api, // tests pass a fake one
}) async {
  final endTime = await showDialog<DateTime>(
    context: context,
    builder: (_) => _ApproveDialog(
      borrowerName: borrowerName,
      listingName: listingName,
      maxDurationDays: maxDurationDays,
    ),
  );
  if (endTime == null || !context.mounted) return false;

  final messenger = ScaffoldMessenger.of(context);
  try {
    final token = (await SharedPreferences.getInstance()).getString('auth_token') ?? '';
    final message = await (api ?? RentalRequestApi())
        .approveRequest(token: token, requestId: requestId, endTime: endTime);
    messenger.showSnackBar(SnackBar(content: Text(message)));
    return true;
  } on SessionExpiredException catch (e) {
    if (context.mounted) await clearSessionAndGoToWelcome(context, message: e.message);
    return false;
  } on AuthException catch (e) {
    // e.g. "This request is no longer pending", "The end date is longer than ..."
    messenger.showSnackBar(SnackBar(content: Text(e.message)));
    return false;
  }
}

/// The dialog itself. Pops with the chosen end time, or null on Cancel.
class _ApproveDialog extends StatefulWidget {
  final String borrowerName;
  final String listingName;
  final int? maxDurationDays;

  const _ApproveDialog({
    required this.borrowerName,
    required this.listingName,
    required this.maxDurationDays,
  });

  @override
  State<_ApproveDialog> createState() => _ApproveDialogState();
}

class _ApproveDialogState extends State<_ApproveDialog> {
  late DateTime _end;

  DateTime get _latest =>
      DateTime.now().add(Duration(days: widget.maxDurationDays ?? 365));

  @override
  void initState() {
    super.initState();
    // Default: this time tomorrow, on the hour (or the latest allowed, if sooner).
    final now = DateTime.now();
    final tomorrow = DateTime(now.year, now.month, now.day + 1, now.hour);
    _end = tomorrow.isAfter(_latest) ? _latest : tomorrow;
  }

  String? get _problem {
    if (!_end.isAfter(DateTime.now())) return 'Pick a time in the future';
    if (_end.isAfter(_latest.add(const Duration(minutes: 1)))) {
      return 'Longer than the maximum of ${widget.maxDurationDays} day'
          '${widget.maxDurationDays == 1 ? '' : 's'}';
    }
    return null;
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _end,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: _latest,
      helpText: 'Rental ends on',
    );
    if (picked != null) {
      setState(() => _end = DateTime(picked.year, picked.month, picked.day, _end.hour, _end.minute));
    }
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_end),
      helpText: 'Rental ends at',
    );
    if (picked != null) {
      setState(() => _end = DateTime(_end.year, _end.month, _end.day, picked.hour, picked.minute));
    }
  }

  @override
  Widget build(BuildContext context) {
    final problem = _problem;
    return AlertDialog(
      title: const Text('Approve request?'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Rent "${widget.listingName}" to ${widget.borrowerName}?'),
          const SizedBox(height: 16),
          const Text('Rental ends', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          Text(formatEndTime(_end), key: const Key('approve_end_text')),
          Row(
            children: [
              TextButton.icon(
                key: const Key('approve_pick_date'),
                onPressed: _pickDate,
                icon: const Icon(Icons.calendar_today, size: 16),
                label: const Text('Date'),
              ),
              TextButton.icon(
                key: const Key('approve_pick_time'),
                onPressed: _pickTime,
                icon: const Icon(Icons.access_time, size: 16),
                label: const Text('Time'),
              ),
            ],
          ),
          if (problem != null)
            Text(problem, key: const Key('approve_problem'), style: const TextStyle(color: Colors.red)),
          const SizedBox(height: 8),
          const Text(
            'The rental starts now. All other requests for this item will be '
            'declined automatically, and it will leave the listings page.',
            style: TextStyle(fontSize: 13, color: Colors.grey),
          ),
        ],
      ),
      actions: [
        TextButton(
          key: const Key('approve_cancel'),
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          key: const Key('approve_confirm'),
          style: AppStyles.primaryButtonStyle,
          onPressed: problem == null ? () => Navigator.pop(context, _end) : null,
          child: const Text('APPROVE'),
        ),
      ],
    );
  }
}

const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// e.g. "Wed 2 Dec 2026, 5:00 PM" (local time).
String formatEndTime(DateTime d) {
  final hour12 = d.hour % 12 == 0 ? 12 : d.hour % 12;
  final minute = d.minute.toString().padLeft(2, '0');
  final ampm = d.hour < 12 ? 'AM' : 'PM';
  return '${_weekdays[d.weekday - 1]} ${d.day} ${_months[d.month - 1]} ${d.year}, $hour12:$minute $ampm';
}
