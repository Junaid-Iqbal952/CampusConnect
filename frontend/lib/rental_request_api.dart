import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_service.dart';
import 'auth_validators.dart';

/// What the "Request for Rent" button needs to know (GET /listings/{id}/request-status).
class RequestStatus {
  final bool isOwner;
  final bool alreadyRequested;
  final bool listingAvailable;

  RequestStatus({
    required this.isOwner,
    required this.alreadyRequested,
    required this.listingAvailable,
  });
}

/// One pending request, as the owner sees it (GET /requests/incoming, SCRUM-38).
class IncomingRequest {
  final int requestId;
  final int listingId;
  final String listingName;
  final String listingPhoto;
  final int maxDurationDays;
  final String borrowerName;
  final String borrowerErp;
  final DateTime requestedAt; // local time
  final String status; // "pending" or "approved"
  final DateTime? endTime; // approved only: when the rental ends (local time)
  final int? threadId; // approved only: the chat with this borrower
  final DateTime? expiresAt; // pending only: SCRUM-70, gone after this (local time)

  bool get isApproved => status == 'approved';

  IncomingRequest({
    required this.requestId,
    required this.listingId,
    required this.listingName,
    required this.listingPhoto,
    required this.maxDurationDays,
    required this.borrowerName,
    required this.borrowerErp,
    required this.requestedAt,
    this.status = 'pending',
    this.endTime,
    this.threadId,
    this.expiresAt,
  });

  factory IncomingRequest.fromJson(Map<String, dynamic> j) {
    // The server stores UTC without a zone; mark it as UTC, then show local time.
    DateTime? utc(dynamic value) {
      if (value == null) return null;
      final raw = value.toString();
      return DateTime.tryParse(raw.endsWith('Z') || raw.contains('+') ? raw : '${raw}Z')
          ?.toLocal();
    }
    final parsed = utc(j['requested_at']);
    return IncomingRequest(
      requestId: j['request_id'] as int,
      listingId: j['listing_id'] as int,
      listingName: j['listing_name']?.toString() ?? '',
      listingPhoto: j['listing_photo']?.toString() ?? '',
      maxDurationDays: j['max_duration'] is int ? j['max_duration'] as int : 1,
      borrowerName: j['borrower_name']?.toString() ?? '',
      borrowerErp: j['borrower_erp']?.toString() ?? '',
      requestedAt: parsed ?? DateTime.now(),
      status: j['status']?.toString() ?? 'pending',
      endTime: utc(j['end_time']),
      threadId: j['thread_id'] is int ? j['thread_id'] as int : null,
      expiresAt: utc(j['expires_at']),
    );
  }
}

/// One of MY requests, as the borrower sees it (GET /requests/outgoing, SCRUM-53).
class OutgoingRequest {
  final int requestId;
  final int listingId;
  final String listingName;
  final String listingPhoto;
  final String ownerName;
  final String status; // "pending" / "approved" / "declined" / "expired" (SCRUM-70)
  final DateTime requestedAt; // local time
  final DateTime? endTime; // approved only (local time)
  final int? threadId; // approved only: the chat with the owner
  final String? rentalStatus; // approved only: "active" / "overdue" / "complete"
  final DateTime? expiresAt; // pending only: SCRUM-70, expires after this (local time)

  /// SCRUM-41/43: the owner has confirmed they got the item back.
  bool get isReturned => rentalStatus == 'complete';

  OutgoingRequest({
    required this.requestId,
    required this.listingId,
    required this.listingName,
    required this.listingPhoto,
    required this.ownerName,
    required this.status,
    required this.requestedAt,
    this.endTime,
    this.threadId,
    this.rentalStatus,
    this.expiresAt,
  });

  factory OutgoingRequest.fromJson(Map<String, dynamic> j) {
    DateTime? utc(dynamic value) {
      if (value == null) return null;
      final raw = value.toString();
      return DateTime.tryParse(raw.endsWith('Z') || raw.contains('+') ? raw : '${raw}Z')
          ?.toLocal();
    }
    return OutgoingRequest(
      requestId: j['request_id'] as int,
      listingId: j['listing_id'] as int,
      listingName: j['listing_name']?.toString() ?? '',
      listingPhoto: j['listing_photo']?.toString() ?? '',
      ownerName: j['owner_name']?.toString() ?? '',
      status: j['status']?.toString() ?? 'pending',
      requestedAt: utc(j['requested_at']) ?? DateTime.now(),
      endTime: utc(j['end_time']),
      threadId: j['thread_id'] is int ? j['thread_id'] as int : null,
      rentalStatus: j['rental_status']?.toString(),
      expiresAt: utc(j['expires_at']),
    );
  }
}

/// Talks to backend/rental_requests.py (SCRUM-37, 38, 39, 49, 53).
class RentalRequestApi {
  final http.Client _client;
  RentalRequestApi({http.Client? client}) : _client = client ?? http.Client();

  /// SCRUM-37: returns the success message to show the user.
  Future<String> sendRequest({required String token, required int listingId}) async {
    final res = await _call(() => _client.post(
          Uri.parse('$apiBaseUrl/listings/$listingId/request'),
          headers: {'Authorization': 'Bearer $token'},
        ));
    if (res.statusCode == 201) {
      return _decode(res.body)['message']?.toString() ?? 'Request sent!';
    }
    throw _error(res);
  }

  Future<RequestStatus> getStatus({required String token, required int listingId}) async {
    final res = await _call(() => _client.get(
          Uri.parse('$apiBaseUrl/listings/$listingId/request-status'),
          headers: {'Authorization': 'Bearer $token'},
        ));
    if (res.statusCode != 200) throw _error(res);
    final j = _decode(res.body);
    return RequestStatus(
      isOwner: j['is_owner'] == true,
      alreadyRequested: j['already_requested'] == true,
      listingAvailable: j['listing_available'] != false,
    );
  }

  /// SCRUM-39 + SCRUM-49: owner approves one request and sets when the rental
  /// ends. The backend declines the other pending requests, starts the rental
  /// now and marks the listing Active. Returns the message to show.
  Future<String> approveRequest({
    required String token,
    required int requestId,
    required DateTime endTime,
  }) async {
    final res = await _call(() => _client.post(
          Uri.parse('$apiBaseUrl/requests/$requestId/approve'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          // Sent in UTC ("...Z"); the backend stores UTC.
          body: jsonEncode({'end_time': endTime.toUtc().toIso8601String()}),
        ));
    if (res.statusCode == 200) {
      final j = _decode(res.body);
      final declined = j['declined_count'] is int ? j['declined_count'] as int : 0;
      final base = j['message']?.toString() ?? 'Request approved';
      return declined > 0
          ? '$base. $declined other request${declined == 1 ? '' : 's'} declined.'
          : '$base.';
    }
    throw _error(res);
  }

  /// SCRUM-41 + SCRUM-43: the owner confirms they have the item back.
  /// The rental becomes complete and the item is available to rent again.
  /// Returns the message to show.
  Future<String> completeRental({required String token, required int requestId}) async {
    final res = await _call(() => _client.post(
          Uri.parse('$apiBaseUrl/requests/$requestId/complete'),
          headers: {'Authorization': 'Bearer $token'},
        ));
    if (res.statusCode == 200) {
      return _decode(res.body)['message']?.toString() ?? 'Rental closed';
    }
    throw _error(res);
  }

  /// SCRUM-38: the logged-in owner's pending requests, grouped by listing.
  Future<List<IncomingRequest>> getIncoming({required String token}) async {
    final res = await _call(() => _client.get(
          Uri.parse('$apiBaseUrl/requests/incoming'),
          headers: {'Authorization': 'Bearer $token'},
        ));
    if (res.statusCode != 200) throw _error(res);
    final list = jsonDecode(res.body) as List;
    return list
        .map((e) => IncomingRequest.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  /// SCRUM-53: the logged-in user's own requests, newest first.
  Future<List<OutgoingRequest>> getOutgoing({required String token}) async {
    final res = await _call(() => _client.get(
          Uri.parse('$apiBaseUrl/requests/outgoing'),
          headers: {'Authorization': 'Bearer $token'},
        ));
    if (res.statusCode != 200) throw _error(res);
    final list = jsonDecode(res.body) as List;
    return list
        .map((e) => OutgoingRequest.fromJson(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  // ---------- helpers ----------

  Future<http.Response> _call(Future<http.Response> Function() send) async {
    try {
      return await send().timeout(const Duration(seconds: 15));
    } catch (_) {
      throw AuthException(AuthMessages.serverUnreachable);
    }
  }

  Map<String, dynamic> _decode(String body) {
    try {
      final d = jsonDecode(body);
      return d is Map<String, dynamic> ? d : {};
    } catch (_) {
      return {};
    }
  }

  AuthException _error(http.Response res) {
    final detail = _decode(res.body)['detail'];
    final message = detail is String ? detail : 'Something went wrong (${res.statusCode})';
    if (res.statusCode == 401) return SessionExpiredException(message);
    return AuthException(message);
  }
}
