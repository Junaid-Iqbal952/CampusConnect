import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_service.dart';
import 'auth_session.dart';
import 'dashboard.dart';
import 'notification_api.dart';
import 'styles.dart';

/// Bell for the AppBar. Put it in `actions:` on any page.
/// Red dot = there is at least one alert. Tap the bell to open the dropdown.
/// Tap an alert = remove it and go to the dashboard. Tap ✕ = just remove it.
/// One list shared by every bell in the app. Removing an alert on one page
// updates the bell on all the other pages too.
final ValueNotifier<List<NotificationItem>> _sharedAlerts = ValueNotifier([]);

// Anything that changes alerts on the server (like deleting a listing)
// calls refreshNotificationBells() so every bell reloads.
final ValueNotifier<int> _refreshTick = ValueNotifier(0);
void refreshNotificationBells() => _refreshTick.value++;

class NotificationBell extends StatefulWidget {
  final NotificationApi? api; // tests can pass a fake one
  final bool onDashboard; // true on the dashboard: don't open it again
  const NotificationBell({super.key, this.api, this.onDashboard = false});

  @override
  State<NotificationBell> createState() => _NotificationBellState();
}

class _NotificationBellState extends State<NotificationBell> {
  late final NotificationApi _api = widget.api ?? NotificationApi();

    // The bell and the dropdown listen to the shared list.
  ValueNotifier<List<NotificationItem>> get _items => _sharedAlerts;

    @override
  void initState() {
    super.initState();
    _load();
    _refreshTick.addListener(_load); // reload when someone calls refreshNotificationBells()
  }

  @override
  void dispose() {
    _refreshTick.removeListener(_load);
    super.dispose();
  }

  Future<String?> _token() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('auth_token');
  }

  Future<void> _load() async {
     final token = await _token();
    if (token == null) {
      _items.value = []; // logged out: show nothing
      return;
    }
    try {
      final list = await _api.getAll(token);
      if (!mounted) return;
      _items.value = list;
    } on SessionExpiredException catch (e) {
      // must come BEFORE AuthException (it is a child of it)
      if (!mounted) return;
      await clearSessionAndGoToWelcome(context, message: e.message);
    } on AuthException {
      // the bell stays quiet if the server is not reachable
    }
  }

  /// Deletes one alert on the server, then from the list. Returns true if it worked.
  Future<bool> _remove(NotificationItem item) async {
    final token = await _token();
    if (token == null) return false;
    try {
      await _api.delete(token, item.id);
    } on AuthException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message)));
      }
      return false;
    }
    _items.value = _items.value.where((n) => n.id != item.id).toList();
    return true;
  }

  /// Tapping an alert: remove it, close the dropdown, go to the dashboard.
  Future<void> _openAlert(BuildContext menuContext, NotificationItem item) async {
    final ok = await _remove(item);
    if (!ok) return;
    if (menuContext.mounted) Navigator.pop(menuContext); // close the dropdown
    if (!mounted || widget.onDashboard) return;
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const MyDashboardScreen()),
    );
  }

  /// What is inside the dropdown box.
  Widget _panel() {
    return ValueListenableBuilder<List<NotificationItem>>(
      valueListenable: _items,
      builder: (menuContext, items, _) {
        // Small box for "No alerts"
        if (items.isEmpty) {
          return const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Text(
              'No alerts',
              style: TextStyle(color: Colors.black, fontSize: 14),
            ),
          );
        }
        // Wider box when there are alerts
        return SizedBox(
          width: 250,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 360),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (int i = 0; i < items.length; i++) ...[
                    if (i > 0) const Divider(height: 0.5, thickness: 0.5),
                    InkWell(
                      key: Key('notification_${items[i].id}'),
                      onTap: () => _openAlert(menuContext, items[i]),
                      child: Padding(
                        padding: const EdgeInsets.only(left: 14, top: 4, bottom: 4),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                items[i].text,
                                style: const TextStyle(
                                  color: Colors.black,
                                  fontSize: 14,
                                ),
                              ),
                            ),
                            IconButton(
                              key: Key('notification_x_${items[i].id}'),
                              icon: const Icon(
                                Icons.close,
                                size: 18,
                                color: AppStyles.primaryColor, // purple ✕
                              ),
                              tooltip: 'Remove',
                              onPressed: () => _remove(items[i]),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<List<NotificationItem>>(
      valueListenable: _items,
      builder: (context, items, _) => PopupMenuButton<void>(
        tooltip: 'Alerts',
        position: PopupMenuPosition.under, // opens BELOW the bell, not on top of it
        color: Colors.white, // plain white, not the pink tint
        surfaceTintColor: Colors.transparent,
        elevation: 4,
        menuPadding: EdgeInsets.zero, // no extra space around the box
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        onOpened: _load, // refresh the list every time it opens
        itemBuilder: (_) => [
          PopupMenuItem<void>(
            enabled: false, // the item itself is not a button; its insides are
            padding: EdgeInsets.zero,
            height: 0,
            child: _panel(),
          ),
        ],
        icon: Stack(
          clipBehavior: Clip.none,
          children: [
            const Icon(Icons.notifications_none),
            if (items.isNotEmpty)
              Positioned(
                right: 1,
                top: 0,
                child: Container(
                  key: const Key('notification_dot'),
                  width: 9,
                  height: 9,
                  decoration: const BoxDecoration(
                    color: Colors.red,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}