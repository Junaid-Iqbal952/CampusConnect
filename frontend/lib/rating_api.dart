import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_service.dart';

class RatingApi {
  final http.Client _client;
  RatingApi({http.Client? client}) : _client = client ?? http.Client();

  Future<void> submitRating({
    required String token,
    required int listingId,
    required int stars,
    required String comment,
    required bool isAnonymous,
  }) async {
    final response = await _client.post(
      Uri.parse('$apiBaseUrl/listings/$listingId/ratings'),
      headers: {
        'Authorization': 'Bearer $token',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'stars': stars,
        'comment': comment,
        'is_anonymous': isAnonymous,
      }),
    );

    if (response.statusCode != 201) {
      final error =
          jsonDecode(response.body)['detail'] ?? 'Failed to submit rating';
      throw AuthException(error);
    }
  }
}
