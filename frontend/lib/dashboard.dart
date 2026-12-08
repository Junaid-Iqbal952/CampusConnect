import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'notification_bell.dart';
import 'api_service.dart';
import 'auth_session.dart';
import 'create_listing_screen.dart';
import 'listing_api.dart';
import 'listing_model.dart';
import 'my_requests_section.dart';
import 'pending_requests_section.dart';
import 'rental_request_api.dart';
import 'styles.dart';
import 'go_to_listings_button.dart'; 
import 'app_drawer.dart';

/// "My Dashboard" (opened from the hamburger menu).
///
/// The page is a list of SECTIONS, one under the other:
///   1. My Listings (SCRUM-51)
///   2. Requests to me, the owner (SCRUM-38): pending_requests_section.dart
///   3. My Requests, what I asked to rent (SCRUM-53): my_requests_section.dart
class MyDashboardScreen extends StatefulWidget {
  final ListingApi? api; // tests can pass a fake one
  final RentalRequestApi? requestsApi; // tests can pass a fake one
  const MyDashboardScreen({super.key, this.api, this.requestsApi});

  @override
  State<MyDashboardScreen> createState() => _MyDashboardScreenState();
}

class _MyDashboardScreenState extends State<MyDashboardScreen> {
  late final ListingApi _api = widget.api ?? ListingApi();
  final _requestsKey = GlobalKey<PendingRequestsSectionState>();
  final _myRequestsKey = GlobalKey<MyRequestsSectionState>();

  List<Listing> _myListings = [];
  bool _isLoading = true;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _loadMyListings();
  }

  Future<void> _loadMyListings() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('auth_token');
    if (token == null) {
      if (!mounted) return;
      await clearSessionAndGoToWelcome(context,
          message: 'Session expired. Please log in again');
      return;
    }

    try {
      final items = await _api.getMyListings(token);
      if (!mounted) return;
      setState(() {
        _myListings = items;
        _isLoading = false;
      });
    } on SessionExpiredException catch (e) {
      // must come BEFORE AuthException (it is a child of it)
      if (!mounted) return;
      await clearSessionAndGoToWelcome(context, message: e.message);
    } on AuthException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.message;
        _isLoading = false;
      });
    }
  }

  /// Opens the form filled with this listing. Reloads the list if it was saved.
  Future<void> _openEdit(Listing item) async {
    final saved = await Navigator.push<bool>(
      context,
      MaterialPageRoute(
        builder: (_) => CreateListingScreen(api: widget.api, listing: item),
      ),
    );
    if (saved == true && mounted) {
      _loadMyListings();
    }
  }

  /// Asks "are you sure?". If yes, deletes on the server, then removes the card.
  Future<void> _confirmDelete(Listing item) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete listing?'),
        content: Text(
          '"${item.name}" will be removed for good. '
          'Any rental requests on it will be removed too.',
        ),
        actions: [
          TextButton(
            key: const Key('cancel_delete'),
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            key: const Key('confirm_delete'),
            onPressed: () => Navigator.pop(dialogContext, true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;

    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('auth_token');
    if (token == null) {
      if (!mounted) return;
      await clearSessionAndGoToWelcome(context,
          message: 'Session expired. Please log in again');
      return;
    }

   try {
      await _api.deleteListing(token: token, listingId: item.id);
      if (!mounted) return;
      setState(() => _myListings.removeWhere((l) => l.id == item.id));
      refreshNotificationBells(); // <- add this line
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Listing deleted')),
      );
    } on SessionExpiredException catch (e) {
      // must come BEFORE AuthException (it is a child of it)
      if (!mounted) return;
      await clearSessionAndGoToWelcome(context, message: e.message);
    } on AuthException catch (e) {
      // e.g. "This listing has been rented before, so it can't be deleted"
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message)),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.grey[100],
      appBar: AppBar(
        centerTitle: true,
        title: const Text(
          'My Dashboard',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        backgroundColor: AppStyles.primaryColor,
        foregroundColor: Colors.white,
        actions: const [NotificationBell(onDashboard: true)],
      ),
      drawer: const AppDrawer(),
      floatingActionButton: const GoToListingsButton(),
      body: RefreshIndicator(
        onRefresh: () async {
          // pull down to reload every section
          await Future.wait([
            _loadMyListings(),
            _requestsKey.currentState?.reload() ?? Future.value(),
            _myRequestsKey.currentState?.reload() ?? Future.value(),
          ]);
        },
        child: ListView(
          key: const Key('dashboard_list'),
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
          children: [
            _sectionTitle('My Listings'),
            _myListingsSection(),

            const SizedBox(height: 24),
            _sectionTitle('Requests'),
            PendingRequestsSection(
              key: _requestsKey,
              api: widget.requestsApi,
              // Approving makes the item Active: reload My Listings to show it.
              onApproved: _loadMyListings,
            ),

            const SizedBox(height: 24),
            _sectionTitle('My Requests'),
            MyRequestsSection(key: _myRequestsKey, api: widget.requestsApi),
          ],
        ),
      ),
    );
  }

  Widget _sectionTitle(String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.bold,
          color: AppStyles.primaryColor,
        ),
      ),
    );
  }

  /// Spinner, error, "nothing yet", or the list of cards.
  Widget _myListingsSection() {
    if (_isLoading) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    }

    if (_errorMessage != null) {
      return Column(
        children: [
          Text(
            _errorMessage!,
            key: const Key('my_listings_error'),
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.red),
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: _loadMyListings,
            child: const Text('Try again'),
          ),
        ],
      );
    }

    if (_myListings.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Text(
          "You haven't posted any listings yet.",
          key: Key('my_listings_empty'),
          textAlign: TextAlign.center,
          style: TextStyle(color: Colors.grey),
        ),
      );
    }

    return Column(
      children: _myListings.map(_myListingCard).toList(),
    );
  }

  /// One row: photo on the left, name / campus / price / status on the right.
  Widget _myListingCard(Listing item) {
    return Card(
      key: Key('my_listing_${item.id}'),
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
                  width: 72,
                  height: 72,
                  color: Colors.grey[200],
                  child: item.imageUrl.isEmpty
                      ? const Icon(Icons.image, color: Colors.grey)
                      : Image.network(
                          item.imageUrl,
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
                      item.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '${item.campus} Campus',
                      style: TextStyle(color: Colors.grey[600], fontSize: 12),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Rs ${item.hourlyRate.toInt()} / hr',
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        color: AppStyles.primaryColor,
                      ),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  _statusChip(item.status),
                  // Only available listings can be edited or deleted
                  // (the backend says 409 otherwise).
                  if (item.status == 'available') ...[
                    TextButton.icon(
                      key: Key('edit_listing_${item.id}'),
                      onPressed: () => _openEdit(item),
                      icon: const Icon(Icons.edit, size: 18),
                      label: const Text('Edit'),
                    ),
                    TextButton.icon(
                      key: Key('delete_listing_${item.id}'),
                      onPressed: () => _confirmDelete(item),
                      style: TextButton.styleFrom(foregroundColor: Colors.red),
                      icon: const Icon(Icons.delete_outline, size: 18),
                      label: const Text('Delete'),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
    );
  }

  /// Small label like "Available". Green when available, grey otherwise.
  Widget _statusChip(String status) {
    final isAvailable = status == 'available';
    final label = status.isEmpty
        ? ''
        : status[0].toUpperCase() + status.substring(1); // available -> Available
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: isAvailable ? Colors.green[50] : Colors.grey[200],
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          color: isAvailable ? Colors.green[800] : Colors.grey[700],
        ),
      ),
    );
  }
}