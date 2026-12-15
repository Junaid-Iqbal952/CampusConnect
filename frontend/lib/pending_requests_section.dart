import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_service.dart';
import 'approve_request_dialog.dart';
import 'auth_session.dart';
import 'chat_screen.dart';
import 'rental_countdown.dart';
import 'rental_request_api.dart';
import 'styles.dart';

/// SCRUM-38: "Pending requests" on My Dashboard.
///
/// Requests are grouped by item so the owner can compare who asked
/// ("Lab Coat · 3 requests"). Each one has an Approve button
/// (approve_request_dialog.dart, SCRUM-39/49). After approving, the list
/// reloads: the other requests for that item are declined, so they disappear,
/// and the approved one stays as "Rented to <name> · until <end>" with a Chat
/// button (the chat opened on approve, SCRUM-54/55). [onApproved] lets the
/// dashboard reload My Listings (the item is Active now).
class PendingRequestsSection extends StatefulWidget {
  final RentalRequestApi? api; // tests pass a fake one
  final VoidCallback? onApproved;

  const PendingRequestsSection({super.key, this.api, this.onApproved});

  @override
  State<PendingRequestsSection> createState() => PendingRequestsSectionState();
}

class PendingRequestsSectionState extends State<PendingRequestsSection> {
  late final RentalRequestApi _api = widget.api ?? RentalRequestApi();

  List<IncomingRequest> _requests = [];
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
      final items = await _api.getIncoming(token: token);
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

  Future<void> _approve(IncomingRequest r) async {
    final approved = await confirmAndApproveRequest(
      context,
      requestId: r.requestId,
      borrowerName: r.borrowerName,
      listingName: r.listingName,
      maxDurationDays: r.maxDurationDays,
      api: widget.api,
    );
    if (approved && mounted) {
      await reload();
      widget.onApproved?.call();
    }
  }

  bool _closing = false; // stops a double tap while the request is sent

  /// SCRUM-41 ("Returned early") + SCRUM-43 ("Item collected"): after a
  /// confirmation, the rental is closed and the item is available again.
  Future<void> _closeRental(IncomingRequest r, {required bool ended}) async {
    if (_closing) return;
    final sure = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(ended ? 'Item collected?' : 'Returned early?'),
        content: Text(
          'Confirm you have ${r.listingName} back from ${r.borrowerName}. '
          'The rental ends now and ${r.listingName} becomes available to rent again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('confirm_close_rental'),
            onPressed: () => Navigator.pop(dialogContext, true),
            style: FilledButton.styleFrom(backgroundColor: AppStyles.primaryColor),
            child: const Text('Yes, I have it'),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;

    final token = (await SharedPreferences.getInstance()).getString('auth_token');
    if (token == null || !mounted) return;
    setState(() => _closing = true);
    try {
      final message = await _api.completeRental(token: token, requestId: r.requestId);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
      await reload();
      widget.onApproved?.call(); // My Listings: the item is no longer Active
    } on SessionExpiredException catch (e) {
      if (!mounted) return;
      await clearSessionAndGoToWelcome(context, message: e.message);
    } on AuthException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _closing = false);
    }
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
          "Couldn't load requests. Pull down to refresh.",
          key: Key('requests_error'),
          textAlign: TextAlign.center,
          style: TextStyle(color: Colors.red),
        ),
      );
    }
    if (_requests.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Text(
          'No requests yet',
          key: Key('requests_empty'),
          textAlign: TextAlign.center,
          style: TextStyle(color: Colors.grey),
        ),
      );
    }

    // Group by listing, keeping the order the server sent.
    final groups = <int, List<IncomingRequest>>{};
    for (final r in _requests) {
      groups.putIfAbsent(r.listingId, () => []).add(r);
    }
    return Column(
      children: groups.values.map(_listingGroup).toList(),
    );
  }

  /// One card per item: photo + name + "3 requests" (or "Rented out"),
  /// then one row per borrower.
  Widget _listingGroup(List<IncomingRequest> requests) {
    final first = requests.first;
    final rentedOut = requests.any((r) => r.isApproved);
    final count = requests.where((r) => !r.isApproved).length;
    return Card(
      key: Key('requests_for_${first.listingId}'),
      elevation: 2,
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    width: 48,
                    height: 48,
                    color: Colors.grey[200],
                    child: first.listingPhoto.isEmpty
                        ? const Icon(Icons.image, color: Colors.grey)
                        : Image.network(
                            first.listingPhoto,
                            fit: BoxFit.cover,
                            errorBuilder: (context, error, stack) =>
                                const Icon(Icons.broken_image, color: Colors.grey),
                          ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    first.listingName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                ),
                Text(
                  rentedOut ? 'Rented out' : '$count request${count == 1 ? '' : 's'}',
                  style: TextStyle(
                    color: rentedOut ? Colors.green[700] : Colors.grey[700],
                    fontSize: 13,
                    fontWeight: rentedOut ? FontWeight.w600 : FontWeight.normal,
                  ),
                ),
              ],
            ),
            const Divider(height: 20),
            ...requests.map(_requestRow),
          ],
        ),
      ),
    );
  }

  void _openChat(IncomingRequest r) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => ChatScreen(threadId: r.threadId!)),
    );
  }

  /// An approved request: who has it, until when, and a Chat button.
  Widget _approvedRow(IncomingRequest r) {
    return Padding(
      key: Key('approved_${r.requestId}'),
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Icon(Icons.check_circle, color: Colors.green[700]),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Rented to ${r.borrowerName} (ERP ${r.borrowerErp})',
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                if (r.endTime != null && r.endTime!.isAfter(DateTime.now())) ...[
                  Text(
                    'Until ${formatEndTime(r.endTime!)}',
                    style: TextStyle(color: Colors.grey[600], fontSize: 12),
                  ),
                  // SCRUM-40: live countdown; when it hits zero the card
                  // rebuilds and shows "Ended ... · Collect your item!".
                  RentalCountdown(
                    key: Key('countdown_${r.requestId}'),
                    endTime: r.endTime!,
                    onEnded: () {
                      if (mounted) setState(() {});
                    },
                  ),
                  // SCRUM-41: the borrower brought it back before the end time.
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      key: Key('returned_early_${r.requestId}'),
                      onPressed: _closing ? null : () => _closeRental(r, ended: false),
                      icon: const Icon(Icons.assignment_return_outlined, size: 18),
                      label: const Text('Returned early'),
                      style: TextButton.styleFrom(
                        foregroundColor: AppStyles.primaryColor,
                        padding: EdgeInsets.zero,
                      ),
                    ),
                  ),
                ]
                // FR-4.2: once the time is up, the owner is told to collect the item.
                // (Marking the rental overdue/complete is SCRUM-41/42/43.)
                else if (r.endTime != null) ...[
                  Text(
                    'Ended ${formatEndTime(r.endTime!)} · Collect your item!',
                    key: Key('collect_${r.requestId}'),
                    style: TextStyle(
                      color: Colors.green[700],
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  // SCRUM-43: once collected, close the rental.
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: FilledButton.icon(
                      key: Key('collected_${r.requestId}'),
                      onPressed: _closing ? null : () => _closeRental(r, ended: true),
                      icon: const Icon(Icons.check, size: 18),
                      label: const Text('Item collected'),
                      style: FilledButton.styleFrom(backgroundColor: Colors.green[700]),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (r.threadId != null)
            OutlinedButton.icon(
              key: Key('chat_${r.requestId}'),
              onPressed: () => _openChat(r),
              icon: const Icon(Icons.chat_bubble_outline, size: 18),
              label: const Text('Chat'),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppStyles.primaryColor,
                side: const BorderSide(color: AppStyles.primaryColor),
              ),
            ),
        ],
      ),
    );
  }

  Widget _requestRow(IncomingRequest r) {
    if (r.isApproved) return _approvedRow(r);
    return Padding(
      key: Key('request_${r.requestId}'),
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          const Icon(Icons.person_outline, color: AppStyles.primaryColor),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${r.borrowerName} (ERP ${r.borrowerErp})',
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                Text(
                  'Requested ${formatEndTime(r.requestedAt)}',
                  style: TextStyle(color: Colors.grey[600], fontSize: 12),
                ),
                // SCRUM-70: unanswered requests expire after 3 days.
                if (r.expiresAt != null)
                  Text(
                    'Expires ${formatEndTime(r.expiresAt!)} if you don\'t reply',
                    key: Key('expires_${r.requestId}'),
                    style: TextStyle(color: Colors.orange[800], fontSize: 12),
                  ),
              ],
            ),
          ),
          ElevatedButton(
            key: Key('approve_${r.requestId}'),
            style: AppStyles.primaryButtonStyle.copyWith(
              padding: const WidgetStatePropertyAll(
                EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              ),
            ),
            onPressed: () => _approve(r),
            child: const Text('Approve'),
          ),
        ],
      ),
    );
  }
}
