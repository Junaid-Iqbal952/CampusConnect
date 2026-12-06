import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_service.dart';
import 'auth_validators.dart';

/// One alert in the bell dropdown (GET /notifications).
class NotificationItem {
  final int id;
  final int requestId;
  final int listingId;
  final String listingName;
  final String borrowerName;

  NotificationItem({
    required this.id,
    required this.requestId,
    required this.listingId,
    required this.listingName,
    required this.borrowerName,
  });

  factory NotificationItem.fromJson(Map<String, dynamic> j) => NotificationItem(
        id: j['notification_id'] as int,
        requestId: j['request_id'] as int,
        listingId: j['listing_id'] as int,
        listingName: j['listing_name']?.toString() ?? '',
        borrowerName: j['borrower_name']?.toString() ?? '',
      );

  /// The line shown in the dropdown, e.g. "Ali: I'm interested in Casio Calculator"
  String get text => "$borrowerName: I'm interested in $listingName";
}

/// Talks to backend/notifications.py.
class NotificationApi {
  final http.Client _client;
  NotificationApi({http.Client? client}) : _client = client ?? http.Client();

  Future<List<NotificationItem>> getAll(String token) async {
    final res = await _call(() => _client.get(
          Uri.parse('$apiBaseUrl/notifications'),
          headers: {'Authorization': 'Bearer $token'},
        ));
    if (res.statusCode != 200) throw _error(res);
    final data = jsonDecode(res.body);
    if (data is! List) return [];
    return data
        .map((e) => NotificationItem.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<void> delete(String token, int notificationId) async {
    final res = await _call(() => _client.delete(
          Uri.parse('$apiBaseUrl/notifications/$notificationId'),
          headers: {'Authorization': 'Bearer $token'},
        ));
    if (res.statusCode != 200) throw _error(res);
  }

  Future<http.Response> _call(Future<http.Response> Function() send) async {
    try {
      return await send().timeout(const Duration(seconds: 15));
    } catch (_) {
      throw AuthException(AuthMessages.serverUnreachable);
    }
  }

  AuthException _error(http.Response res) {
    String message = 'Something went wrong (${res.statusCode})';
    try {
      final detail = jsonDecode(res.body)['detail'];
      if (detail is String) message = detail;
    } catch (_) {}
    if (res.statusCode == 401) return SessionExpiredException(message);
    return AuthException(message);
  }
}