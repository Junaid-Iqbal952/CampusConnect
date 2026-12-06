import 'dart:convert';

import 'package:http/http.dart' as http;

import 'api_service.dart';
import 'auth_validators.dart';

/// Info for the top bar of the chat.
class ChatHeader {
  final String otherUserName;
  final String listingTitle;
  final bool isClosed;

  ChatHeader({
    required this.otherUserName,
    required this.listingTitle,
    required this.isClosed,
  });
}

/// One message (one bubble).
class ChatMessage {
  final int id;
  final bool isMine;
  final String text;

  ChatMessage({required this.id, required this.isMine, required this.text});

  factory ChatMessage.fromJson(Map<String, dynamic> json) => ChatMessage(
        id: json['message_id'] as int,
        isMine: json['is_mine'] == true,
        text: json['text']?.toString() ?? '',
      );
}

/// Talks to backend/chats.py (SCRUM-29).
class ChatApi {
  final http.Client _client;
  ChatApi({http.Client? client}) : _client = client ?? http.Client();

  /// GET /chats/{threadId}
  Future<ChatHeader> getHeader({required String token, required int threadId}) async {
    final res = await _call(() => _client.get(
          Uri.parse('$apiBaseUrl/chats/$threadId'),
          headers: {'Authorization': 'Bearer $token'},
        ));
    if (res.statusCode != 200) throw _error(res);
    final json = jsonDecode(res.body);
    return ChatHeader(
      otherUserName: json['other_user_name'].toString(),
      listingTitle: json['listing_title'].toString(),
      isClosed: json['is_closed'] == true,
    );
  }

  /// GET /chats/{threadId}/messages?after=...  (only messages newer than "after")
  Future<List<ChatMessage>> getMessages({
    required String token,
    required int threadId,
    int after = 0,
  }) async {
    final res = await _call(() => _client.get(
          Uri.parse('$apiBaseUrl/chats/$threadId/messages?after=$after'),
          headers: {'Authorization': 'Bearer $token'},
        ));
    if (res.statusCode != 200) throw _error(res);
    final items = jsonDecode(res.body)['data']['items'] as List;
    return items.map((json) => ChatMessage.fromJson(json)).toList();
  }

  /// POST /chats/{threadId}/messages
  Future<void> sendMessage({
    required String token,
    required int threadId,
    required String text,
  }) async {
    final res = await _call(() => _client.post(
          Uri.parse('$apiBaseUrl/chats/$threadId/messages'),
          headers: {
            'Authorization': 'Bearer $token',
            'Content-Type': 'application/json',
          },
          body: jsonEncode({'text': text}),
        ));
    if (res.statusCode != 201) throw _error(res);
  }

  /// Runs a request. If the server can't be reached, throws a readable error.
  Future<http.Response> _call(Future<http.Response> Function() send) async {
    try {
      return await send().timeout(const Duration(seconds: 15));
    } catch (_) {
      throw AuthException(AuthMessages.serverUnreachable);
    }
  }

  /// Turns a failed response into an exception with the server's message.
  AuthException _error(http.Response res) {
    var message = 'Something went wrong (${res.statusCode})';
    try {
      final detail = jsonDecode(res.body)['detail'];
      if (detail is String) message = detail;
    } catch (_) {}
    if (res.statusCode == 401) return SessionExpiredException(message);
    return AuthException(message);
  }
}