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

/// Summary row for the My Chats inbox (SCRUM-32 & SCRUM-33).
class ChatSummary {
  final int threadId;
  final int? otherUserId;
  final String otherUserName;
  final int? listingId;
  final String listingTitle;
  final String lastMessage;
  final String? lastMessageAt;
  final int unreadCount;

  ChatSummary({
    required this.threadId,
    required this.otherUserId,
    required this.otherUserName,
    required this.listingId,
    required this.listingTitle,
    required this.lastMessage,
    required this.lastMessageAt,
    required this.unreadCount,
  });

  factory ChatSummary.fromJson(Map<String, dynamic> json) => ChatSummary(
    threadId: json['thread_id'] as int,
    otherUserId: json['other_user_id'] as int?,
    otherUserName: json['other_user_name']?.toString() ?? 'Unknown user',
    listingId: json['listing_id'] as int?,
    listingTitle: json['listing_title']?.toString() ?? 'Item',
    lastMessage: json['last_message']?.toString() ?? '',
    lastMessageAt: json['last_message_at']?.toString(),
    unreadCount: (json['unread_count'] as int?) ?? 0,
  );
}

/// One message (one bubble).
class ChatMessage {
  final int id;
  final bool isMine;
  final String text;
  final String? imageUrl;

  ChatMessage({
    required this.id,
    required this.isMine,
    required this.text,
    this.imageUrl,
  });

  factory ChatMessage.fromJson(Map<String, dynamic> json) => ChatMessage(
    id: json['message_id'] as int,
    isMine: json['is_mine'] == true,
    text: json['text']?.toString() ?? '',
    imageUrl: json['image_url'],
  );
}

/// Talks to backend/chats.py (SCRUM-29, SCRUM-32, SCRUM-33).
class ChatApi {
  final http.Client _client;
  ChatApi({http.Client? client}) : _client = client ?? http.Client();

  /// GET /chats
  Future<List<ChatSummary>> getChats({required String token}) async {
    final res = await _call(
      () => _client.get(
        Uri.parse('$apiBaseUrl/chats'),
        headers: {'Authorization': 'Bearer $token'},
      ),
    );
    if (res.statusCode != 200) throw _error(res);
    final items = jsonDecode(res.body)['data']['items'] as List;
    return items.map((json) => ChatSummary.fromJson(json)).toList();
  }

  /// POST /chats/{threadId}/read
  Future<void> markChatRead({
    required String token,
    required int threadId,
  }) async {
    final res = await _call(
      () => _client.post(
        Uri.parse('$apiBaseUrl/chats/$threadId/read'),
        headers: {'Authorization': 'Bearer $token'},
      ),
    );
    if (res.statusCode != 200) throw _error(res);
  }

  /// GET /chats/{threadId}
  Future<ChatHeader> getHeader({
    required String token,
    required int threadId,
  }) async {
    final res = await _call(
      () => _client.get(
        Uri.parse('$apiBaseUrl/chats/$threadId'),
        headers: {'Authorization': 'Bearer $token'},
      ),
    );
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
    final res = await _call(
      () => _client.get(
        Uri.parse('$apiBaseUrl/chats/$threadId/messages?after=$after'),
        headers: {'Authorization': 'Bearer $token'},
      ),
    );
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
    final res = await _call(
      () => _client.post(
        Uri.parse('$apiBaseUrl/chats/$threadId/messages'),
        headers: {
          'Authorization': 'Bearer $token',
          'Content-Type': 'application/json',
        },
        body: jsonEncode({'text': text}),
      ),
    );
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

  Future<void> uploadImage({
    required String token,
    required int threadId,
    required List<int> fileBytes, // <-- Changed from String filePath
    required String fileName,
  }) async {
    final uri = Uri.parse('$apiBaseUrl/chats/$threadId/upload-image');
    final request = http.MultipartRequest('POST', uri);
    request.headers['Authorization'] = 'Bearer $token';

    // Use fromBytes instead of fromPath for Web compatibility
    request.files.add(
      http.MultipartFile.fromBytes('file', fileBytes, filename: fileName),
    );

    final streamedResponse = await request.send();
    final res = await http.Response.fromStream(streamedResponse);

    if (res.statusCode != 200) throw _error(res);
  }

  Future<void> sendTypingStatus({
    required String token,
    required int threadId,
  }) async {
    await _client
        .post(
          Uri.parse('$apiBaseUrl/chats/$threadId/typing'),
          headers: {'Authorization': 'Bearer $token'},
        )
        .timeout(const Duration(seconds: 15));
  }

  Future<bool> checkTypingStatus({
    required String token,
    required int threadId,
  }) async {
    final res = await _client
        .get(
          Uri.parse('$apiBaseUrl/chats/$threadId/typing'),
          headers: {'Authorization': 'Bearer $token'},
        )
        .timeout(const Duration(seconds: 15));
    if (res.statusCode != 200) return false;
    return jsonDecode(res.body)['is_typing'] == true;
  }
}