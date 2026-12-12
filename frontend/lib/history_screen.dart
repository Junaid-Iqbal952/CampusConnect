import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_service.dart';
import 'approve_request_dialog.dart' show formatEndTime;
import 'auth_session.dart';
import 'history_api.dart';
import 'rating_popup.dart';
import 'styles.dart';

class HistoryScreen extends StatefulWidget {
  final HistoryApi? api;
  const HistoryScreen({super.key, this.api});

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen>
    with SingleTickerProviderStateMixin {
  late final HistoryApi _api = widget.api ?? HistoryApi();
  late final TabController _tabController = TabController(
    length: 2,
    vsync: this,
  );

  bool _includeActiveBorrowed = false;
  bool _loadingBorrowed = true;
  String? _borrowedError;
  List<BorrowedHistoryItem> _borrowedItems = [];

  String _selectedCategory = 'all';
  bool _loadingAll = true;
  String? _allError;
  List<HistoryEventItem> _allItems = [];

  @override
  void initState() {
    super.initState();
    _loadAllTabs();
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<String?> _token() async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('auth_token');
    if (token == null || token.isEmpty) {
      if (!mounted) return null;
      await clearSessionAndGoToWelcome(
        context,
        message: 'Session expired. Please log in again',
      );
      return null;
    }
    return token;
  }

  Future<void> _loadAllTabs() async {
    await Future.wait([_loadBorrowed(), _loadAllEvents()]);
  }

  Future<void> _loadBorrowed() async {
    setState(() {
      _loadingBorrowed = true;
      _borrowedError = null;
    });
    final token = await _token();
    if (token == null) return;

    try {
      final items = await _api.getBorrowedHistory(
        token: token,
        includeActive: _includeActiveBorrowed,
      );
      if (!mounted) return;
      setState(() {
        _borrowedItems = items;
        _loadingBorrowed = false;
      });
    } on SessionExpiredException catch (e) {
      if (!mounted) return;
      await clearSessionAndGoToWelcome(context, message: e.message);
    } on AuthException catch (e) {
      if (!mounted) return;
      setState(() {
        _borrowedError = e.message;
        _loadingBorrowed = false;
      });
    }
  }

  Future<void> _loadAllEvents() async {
    setState(() {
      _loadingAll = true;
      _allError = null;
    });
    final token = await _token();
    if (token == null) return;

    try {
      final items = await _api.getAllHistory(
        token: token,
        category: _selectedCategory,
      );
      if (!mounted) return;
      setState(() {
        _allItems = items;
        _loadingAll = false;
      });
    } on SessionExpiredException catch (e) {
      if (!mounted) return;
      await clearSessionAndGoToWelcome(context, message: e.message);
    } on AuthException catch (e) {
      if (!mounted) return;
      setState(() {
        _allError = e.message;
        _loadingAll = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.grey[100],
      appBar: AppBar(
        title: const Text(
          'My History',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        backgroundColor: AppStyles.primaryColor,
        foregroundColor: Colors.white,
        bottom: TabBar(
          controller: _tabController,
          labelColor: Colors.white,
          unselectedLabelColor: Colors.white70,
          indicatorColor: Colors.white,
          tabs: const [
            Tab(text: 'Borrowed History'),
            Tab(text: 'All History'),
          ],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [_borrowedTab(), _allHistoryTab()],
      ),
    );
  }

  Widget _borrowedTab() {
    return RefreshIndicator(
      onRefresh: _loadBorrowed,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text('Include active rentals'),
            value: _includeActiveBorrowed,
            activeColor: AppStyles.primaryColor,
            onChanged: (val) {
              setState(() => _includeActiveBorrowed = val);
              _loadBorrowed();
            },
          ),
          const SizedBox(height: 8),
          if (_loadingBorrowed)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_borrowedError != null)
            Center(
              child: Text(
                _borrowedError!,
                style: const TextStyle(color: Colors.red),
              ),
            )
          else if (_borrowedItems.isEmpty)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Text(
                'No borrowed item history yet.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey),
              ),
            )
          else
            ..._borrowedItems.map(_borrowedCard),
        ],
      ),
    );
  }

  Widget _borrowedCard(BorrowedHistoryItem item) {
    return Card(
      elevation: 2,
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _thumb(item.listingPhoto),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              item.listingName,
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 16,
                              ),
                            ),
                          ),
                          _statusBadge(item.status),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Owner: ${item.ownerName} (ERP ${item.ownerErp})',
                        style: TextStyle(color: Colors.grey[700], fontSize: 13),
                      ),
                      Text(
                        '${item.campus} Campus · Condition: ${item.condition}',
                        style: TextStyle(color: Colors.grey[600], fontSize: 12),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Rs ${item.hourlyRate.toStringAsFixed(0)} / hr',
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          color: AppStyles.primaryColor,
                          fontSize: 13,
                        ),
                      ),
                      if (item.startTime != null)
                        Text(
                          'From: ${formatEndTime(item.startTime!)}',
                          style: TextStyle(
                            color: Colors.grey[600],
                            fontSize: 12,
                          ),
                        ),
                      if (item.endTime != null)
                        Text(
                          'Until: ${formatEndTime(item.endTime!)}',
                          style: TextStyle(
                            color: Colors.grey[600],
                            fontSize: 12,
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            // RATE BUTTON (only if not yet rated)
            if (item.status.toLowerCase() == 'complete' && !item.hasRated)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () async {
                    final prefs = await SharedPreferences.getInstance();
                    final token = prefs.getString('auth_token') ?? '';
                    final submitted = await showDialog<bool>(
                      context: context,
                      barrierDismissible: false,
                      builder: (_) => RatingPopup(
                        listingId: item.listingId,
                        listingName: item.listingName,
                        otherPersonName: item.ownerName,
                        token: token,
                      ),
                    );
                    if (submitted == true) {
                      _loadBorrowed();
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(content: Text('Rating submitted!')),
                      );
                    }
                  },
                  child: const Text(
                    'Rate this rental',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            // RATED INDICATOR
            if (item.status.toLowerCase() == 'complete' && item.hasRated)
              const Align(
                alignment: Alignment.centerRight,
                child: Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text(
                    '✓ Rated',
                    style: TextStyle(
                      color: Colors.green,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _allHistoryTab() {
    const filters = [
      ('all', 'All'),
      ('borrowed', 'Borrowed'),
      ('lent', 'Lent'),
      ('listing', 'Listings'),
      ('request', 'Requests'),
    ];

    return RefreshIndicator(
      onRefresh: _loadAllEvents,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: filters.map((entry) {
              final (key, label) = entry;
              final selected = _selectedCategory == key;
              return ChoiceChip(
                label: Text(label),
                selected: selected,
                selectedColor: AppStyles.primaryColor,
                labelStyle: TextStyle(
                  color: selected ? Colors.white : Colors.black87,
                  fontWeight: selected ? FontWeight.bold : FontWeight.normal,
                ),
                onSelected: (_) {
                  if (_selectedCategory == key) return;
                  setState(() => _selectedCategory = key);
                  _loadAllEvents();
                },
              );
            }).toList(),
          ),
          const SizedBox(height: 12),
          if (_loadingAll)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_allError != null)
            Center(
              child: Text(
                _allError!,
                style: const TextStyle(color: Colors.red),
              ),
            )
          else if (_allItems.isEmpty)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Text(
                'No history records found for this filter.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Colors.grey),
              ),
            )
          else
            ..._allItems.map(_eventCard),
        ],
      ),
    );
  }

  Widget _eventCard(HistoryEventItem item) {
    return Card(
      elevation: 2,
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            _thumb(item.photoUrl),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          item.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                          ),
                        ),
                      ),
                      _statusBadge(item.status),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    item.subtitle,
                    style: TextStyle(color: Colors.grey[700], fontSize: 13),
                  ),
                  if (item.hourlyRate != null)
                    Text(
                      'Rs ${item.hourlyRate!.toStringAsFixed(0)} / hr',
                      style: const TextStyle(
                        color: AppStyles.primaryColor,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  if (item.timestamp != null)
                    Text(
                      formatEndTime(item.timestamp!),
                      style: TextStyle(color: Colors.grey[500], fontSize: 12),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _thumb(String url) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Container(
        width: 56,
        height: 56,
        color: Colors.grey[200],
        child: url.isEmpty
            ? const Icon(Icons.image, color: Colors.grey)
            : Image.network(
                url,
                fit: BoxFit.cover,
                errorBuilder: (_, __, ___) =>
                    const Icon(Icons.broken_image, color: Colors.grey),
              ),
      ),
    );
  }

  Widget _statusBadge(String status) {
    final normalized = status.toLowerCase();
    final (Color fg, Color bg) = switch (normalized) {
      'complete' ||
      'completed' ||
      'approved' ||
      'available' => (Colors.green[800]!, Colors.green[50]!),
      'overdue' ||
      'declined' ||
      'rejected' => (Colors.red[700]!, Colors.red[50]!),
      _ => (Colors.grey[800]!, Colors.grey[200]!),
    };
    return Container(
      margin: const EdgeInsets.only(left: 8),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        status,
        style: TextStyle(color: fg, fontSize: 11, fontWeight: FontWeight.w600),
      ),
    );
  }
}
