import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_service.dart';
import 'approve_request_dialog.dart' show formatEndTime;
import 'auth_session.dart';
import 'chat_screen.dart';
import 'rental_countdown.dart';
import 'rental_request_api.dart';
import 'styles.dart';

/// SCRUM-53: "My Requests" on My Dashboard, the borrower's side.
///
/// Everything I asked to rent, newest first, with its status:
///   Pending (grey) / Accepted (green, "Rental ends ..." + Chat) / Rejected (red).
/// After the end time an accepted rental shows "Ended ... · Please return the item".
/// (Marking it Overdue properly is SCRUM-42.)
class MyRequestsSection extends StatefulWidget {
  final RentalRequestApi? api; // tests pass a fake one

  const MyRequestsSection({super.key, this.api});

  @override
  State<MyRequestsSection> createState() => MyRequestsSectionState();
}

class MyRequestsSectionState extends State<MyRequestsSection> {
  late final RentalRequestApi _api = widget.api ?? RentalRequestApi();

  List<OutgoingRequest> _requests = [];
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    reload();
  }

  /// Public so the dashboard's pull-to-refresh can reload this section too.
  Future<void> reload() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    final token = (await SharedPreferences.getInstance()).getString('auth_token');
    if (token == null) {
      if (mounted) setState(() => _loading = false);
      return; // the dashboard itself sends the user to log in
    }
    try {
      final items = await _api.getOutgoing(token: token);
      if (!mounted) return;
      setState(() {
        _requests = items;
        _loading = false;
      });
    } on SessionExpiredException catch (e) {
      if (!mounted) return;
      await clearSessionAndGoToWelcome(context, message: e.message);
    } on AuthException {
      if (!mounted) return;
      setState(() {
        _failed = true;
        _loading = false;
      });
    }
  }

  void _openChat(OutgoingRequest r) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => ChatScreen(threadId: r.threadId!)),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_failed) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Text(
          "Couldn't load your requests. Pull down to refresh.",
          key: Key('my_requests_error'),
          textAlign: TextAlign.center,
          style: TextStyle(color: Colors.red),
        ),
      );
    }
    if (_requests.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Text(
          "You haven't requested anything yet",
          key: Key('my_requests_empty'),
          textAlign: TextAlign.center,
          style: TextStyle(color: Colors.grey),
        ),
      );
    }
    return Column(children: _requests.map(_card).toList());
  }

  Widget _card(OutgoingRequest r) {
    return Card(
      key: Key('my_request_${r.requestId}'),
      elevation: 2,
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Container(
                width: 56,
                height: 56,
                color: Colors.grey[200],
                child: r.listingPhoto.isEmpty
                    ? const Icon(Icons.image, color: Colors.grey)
                    : Image.network(
                        r.listingPhoto,
                        fit: BoxFit.cover,
                        errorBuilder: (context, error, stack) =>
                            const Icon(Icons.broken_image, color: Colors.grey),
                      ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    r.listingName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                  Text('Owner: ${r.ownerName}',
                      style: TextStyle(color: Colors.grey[700], fontSize: 13)),
                  Text('Requested ${formatEndTime(r.requestedAt)}',
                      style: TextStyle(color: Colors.grey[600], fontSize: 12)),
                  ..._rentalLine(r),
                ],
              ),
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                _statusChip(
                  r.isReturned
                      ? 'returned'
                      : (r.status == 'approved' &&
                              r.endTime != null &&
                              !r.endTime!.isAfter(DateTime.now()))
                          ? 'overdue'
                          : r.status,
                ),
                if (r.status == 'approved' && r.threadId != null) ...[
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    key: Key('my_chat_${r.requestId}'),
                    onPressed: () => _openChat(r),
                    icon: const Icon(Icons.chat_bubble_outline, size: 18),
                    label: const Text('Chat'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppStyles.primaryColor,
                      side: const BorderSide(color: AppStyles.primaryColor),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }

  /// For an accepted request: when the rental ends (or that it has ended).
  List<Widget> _rentalLine(OutgoingRequest r) {
    // SCRUM-41/43: the owner confirmed they have the item back.
    if (r.status == 'approved' && r.isReturned) {
      return [
        Text(
          'Rental complete · Item returned',
          key: Key('my_returned_${r.requestId}'),
          style: TextStyle(color: Colors.blue[800], fontSize: 12, fontWeight: FontWeight.w600),
        ),
      ];
    }
    // SCRUM-70: no reply within 3 days.
    if (r.status == 'pending' && r.expiresAt != null) {
      return [
        Text(
          'No reply yet · expires ${formatEndTime(r.expiresAt!)}',
          key: Key('my_expires_${r.requestId}'),
          style: TextStyle(color: Colors.grey[600], fontSize: 12),
        ),
      ];
    }
    if (r.status == 'expired') {
      return [
        Text(
          'The owner didn\'t reply in 3 days. You can request it again.',
          key: Key('my_expired_${r.requestId}'),
          style: TextStyle(color: Colors.orange[800], fontSize: 12),
        ),
      ];
    }
    if (r.status != 'approved' || r.endTime == null) return const [];
    if (r.endTime!.isAfter(DateTime.now())) {
      return [
        Text(
          'Rental ends ${formatEndTime(r.endTime!)}',
          key: Key('my_end_${r.requestId}'),
          style: TextStyle(color: Colors.green[800], fontSize: 12, fontWeight: FontWeight.w600),
        ),
        // SCRUM-40: live countdown; at zero the card switches to "Ended ...".
        RentalCountdown(
          key: Key('my_countdown_${r.requestId}'),
          endTime: r.endTime!,
          onEnded: () {
            if (mounted) setState(() {});
          },
        ),
      ];
    }
    return [
      Text(
        'Overdue',
        key: Key('my_overdue_${r.requestId}'),
        style: const TextStyle(color: Colors.red, fontSize: 13, fontWeight: FontWeight.bold),
      ),
      Text(
        'Ended ${formatEndTime(r.endTime!)} · Please return the item',
        key: Key('my_ended_${r.requestId}'),
        style: TextStyle(color: Colors.grey[700], fontSize: 12),
      ),
    ];
  }

  /// Pending (grey) / Accepted (green) / Rejected (red) / Returned (blue) / Expired (orange).
  Widget _statusChip(String status) {
    final (String label, Color text, Color background) = switch (status) {
      'approved' => ('Accepted', Colors.green[800]!, Colors.green[50]!),
      'declined' => ('Rejected', Colors.red[700]!, Colors.red[50]!),
      'returned' => ('Returned', Colors.blue[800]!, Colors.blue[50]!),
      'expired' => ('Expired', Colors.orange[800]!, Colors.orange[50]!),
      _ => ('Pending', Colors.grey[800]!, Colors.grey[200]!),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(12)),
      child: Text(label, style: TextStyle(color: text, fontSize: 12, fontWeight: FontWeight.w600)),
    );
  }
}
