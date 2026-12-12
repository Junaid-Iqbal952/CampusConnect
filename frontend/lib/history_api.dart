import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'api_service.dart';

class BorrowedHistoryItem {
  final int rentalId;
  final int listingId;
  final String listingName;
  final String listingPhoto;
  final String campus;
  final double hourlyRate;
  final String condition;
  final int maxDurationDays;
  final int ownerId;
  final String ownerName;
  final String ownerErp;
  final DateTime? startTime;
  final DateTime? endTime;
  final String status;
  final bool hasRated; // <-- NEW

  BorrowedHistoryItem({
    required this.rentalId,
    required this.listingId,
    required this.listingName,
    required this.listingPhoto,
    required this.campus,
    required this.hourlyRate,
    required this.condition,
    required this.maxDurationDays,
    required this.ownerId,
    required this.ownerName,
    required this.ownerErp,
    required this.startTime,
    required this.endTime,
    required this.status,
    required this.hasRated, // <-- NEW
  });

  factory BorrowedHistoryItem.fromJson(Map<String, dynamic> j) {
    DateTime? parseLocal(dynamic v) {
      if (v == null || v.toString().isEmpty) return null;
      return DateTime.tryParse(v.toString())?.toLocal();
    }

    return BorrowedHistoryItem(
      rentalId: j['rental_id'] as int,
      listingId: j['listing_id'] as int,
      listingName: j['listing_name']?.toString() ?? '',
      listingPhoto: j['listing_photo']?.toString() ?? '',
      campus: j['campus']?.toString() ?? '',
      hourlyRate: (j['hourly_rate'] as num?)?.toDouble() ?? 0.0,
      condition: j['condition']?.toString() ?? 'Not specified',
      maxDurationDays: j['max_duration'] is int ? j['max_duration'] as int : 1,
      ownerId: j['owner_id'] as int,
      ownerName: j['owner_name']?.toString() ?? '',
      ownerErp: j['owner_erp']?.toString() ?? '',
      startTime: parseLocal(j['start_time']),
      endTime: parseLocal(j['end_time']),
      status: j['status']?.toString() ?? 'complete',
      hasRated: j['has_rated'] == true, // <-- NEW
    );
  }
}

class HistoryEventItem {
  final String id;
  final String category;
  final String title;
  final String subtitle;
  final String photoUrl;
  final String status;
  final double? hourlyRate;
  final DateTime? startTime;
  final DateTime? endTime;
  final DateTime? timestamp;

  HistoryEventItem({
    required this.id,
    required this.category,
    required this.title,
    required this.subtitle,
    required this.photoUrl,
    required this.status,
    required this.hourlyRate,
    required this.startTime,
    required this.endTime,
    required this.timestamp,
  });

  factory HistoryEventItem.fromJson(Map<String, dynamic> j) {
    DateTime? parseLocal(dynamic v) {
      if (v == null || v.toString().isEmpty) return null;
      return DateTime.tryParse(v.toString())?.toLocal();
    }

    return HistoryEventItem(
      id: j['id']?.toString() ?? '',
      category: j['category']?.toString() ?? 'request',
      title: j['title']?.toString() ?? '',
      subtitle: j['subtitle']?.toString() ?? '',
      photoUrl: j['photo_url']?.toString() ?? '',
      status: j['status']?.toString() ?? '',
      hourlyRate: (j['hourly_rate'] as num?)?.toDouble(),
      startTime: parseLocal(j['start_time']),
      endTime: parseLocal(j['end_time']),
      timestamp: parseLocal(j['timestamp']),
    );
  }
}

class HistoryApi {
  final http.Client _client;
  HistoryApi({http.Client? client}) : _client = client ?? http.Client();

  Future<http.Response> _send(Future<http.Response> Function() fn) async {
    try {
      return await fn().timeout(const Duration(seconds: 15));
    } on SocketException {
      throw AuthException(
        'Could not reach the server. Check your connection and try again.',
      );
    } on TimeoutException {
      throw AuthException('The request timed out. Please try again.');
    } on http.ClientException {
      throw AuthException(
        'Could not reach the server. Check your connection and try again.',
      );
    }
  }

  Map<String, dynamic> _decodeJson(String body) {
    if (body.isEmpty) return {};
    final decoded = jsonDecode(body);
    if (decoded is Map<String, dynamic>) {
      return decoded;
    }
    return {};
  }

  AuthException _mapError(http.Response res) {
    final decoded = _decodeJson(res.body);
    final detail = decoded['detail']?.toString() ?? 'Something went wrong';
    if (res.statusCode == 401) {
      return SessionExpiredException(detail);
    }
    return AuthException(detail);
  }

  Future<List<BorrowedHistoryItem>> getBorrowedHistory({
    required String token,
    bool includeActive = false,
  }) async {
    final uri = Uri.parse('$apiBaseUrl/history/borrowed')
        .replace(queryParameters: {'include_active': includeActive.toString()});
    final res = await _send(
      () => _client.get(uri, headers: {'Authorization': 'Bearer $token'}),
    );
    if (res.statusCode != 200) throw _mapError(res);
    final decoded = _decodeJson(res.body);
    final data = decoded['data'];
    final items = <BorrowedHistoryItem>[];
    if (data is Map<String, dynamic> && data['items'] is List) {
      for (final entry in (data['items'] as List)) {
        if (entry is Map<String, dynamic>) {
          items.add(BorrowedHistoryItem.fromJson(entry));
        }
      }
    }
    return items;
  }

  Future<List<HistoryEventItem>> getAllHistory({
    required String token,
    String category = 'all',
  }) async {
    final uri = Uri.parse('$apiBaseUrl/history/all').replace(
      queryParameters: category == 'all' ? null : {'category': category},
    );
    final res = await _send(
      () => _client.get(uri, headers: {'Authorization': 'Bearer $token'}),
    );
    if (res.statusCode != 200) throw _mapError(res);
    final decoded = _decodeJson(res.body);
    final data = decoded['data'];
    final items = <HistoryEventItem>[];
    if (data is Map<String, dynamic> && data['items'] is List) {
      for (final entry in (data['items'] as List)) {
        if (entry is Map<String, dynamic>) {
          items.add(HistoryEventItem.fromJson(entry));
        }
      }
    }
    return items;
  }
}
