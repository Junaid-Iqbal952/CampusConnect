import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_service.dart';
import 'auth_session.dart';
import 'chat_api.dart';
import 'styles.dart';

/// One chat between the owner and the borrower (SCRUM-29).
/// Open it with: ChatScreen(threadId: 5)
class ChatScreen extends StatefulWidget {
  final int threadId;
  final ChatApi? api; // tests can pass a fake one
  const ChatScreen({super.key, required this.threadId, this.api});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  late final ChatApi _api = widget.api ?? ChatApi();
  final TextEditingController _textController = TextEditingController();

  ChatHeader? _header;
  final List<ChatMessage> _messages = [];
  bool _isLoading = true;
  bool _isFetching = false;
  bool _isSending = false;
  String? _errorMessage;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _refresh();
    // Check for new messages every 3 seconds.
    _timer = Timer.periodic(const Duration(seconds: 3), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    _textController.dispose();
    super.dispose();
  }

  Future<String> _token() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('auth_token') ?? '';
  }

  /// Loads the top bar (first time only) and any new messages.
  Future<void> _refresh() async {
    if (_isFetching) return; // don't load the same messages twice
    _isFetching = true;
    try {
      final token = await _token();
      final header = _header ??
          await _api.getHeader(token: token, threadId: widget.threadId);
      final newMessages = await _api.getMessages(
        token: token,
        threadId: widget.threadId,
        after: _messages.isEmpty ? 0 : _messages.last.id,
      );
      if (!mounted) return;
      setState(() {
        _header = header;
        _messages.addAll(newMessages);
        _isLoading = false;
        _errorMessage = null;
      });
    } on SessionExpiredException catch (e) {
      _timer?.cancel();
      if (!mounted) return;
      await clearSessionAndGoToWelcome(context, message: e.message);
    } on AuthException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.message;
        _isLoading = false;
      });
    } finally {
      _isFetching = false;
    }
  }

  Future<void> _send() async {
    final text = _textController.text.trim();
    if (text.isEmpty || _isSending) return;
    setState(() => _isSending = true);
    try {
      await _api.sendMessage(
        token: await _token(),
        threadId: widget.threadId,
        text: text,
      );
      if (!mounted) return;
      _textController.clear();
      await _refresh(); // show the message we just sent
    } on SessionExpiredException catch (e) {
      if (!mounted) return;
      await clearSessionAndGoToWelcome(context, message: e.message);
    } on AuthException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message)));
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.grey[100],
      appBar: AppBar(
        backgroundColor: AppStyles.primaryColor,
        foregroundColor: Colors.white,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_header?.otherUserName ?? 'Chat'),
            if (_header != null)
              Text(_header!.listingTitle, style: const TextStyle(fontSize: 12)),
          ],
        ),
      ),
      body: Column(
        children: [
          if (_errorMessage != null)
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(_errorMessage!, style: const TextStyle(color: Colors.red)),
            ),
          Expanded(child: _messageList()),
          _bottomRow(),
        ],
      ),
    );
  }

  Widget _messageList() {
    if (_isLoading) return const Center(child: CircularProgressIndicator());
    if (_messages.isEmpty) return const Center(child: Text('No messages yet'));
    return ListView.builder(
      reverse: true, // start at the bottom, like WhatsApp
      padding: const EdgeInsets.all(12),
      itemCount: _messages.length,
      // reverse: true counts from the bottom, so index 0 is the newest message
      itemBuilder: (context, index) =>
          _bubble(_messages[_messages.length - 1 - index]),
    );
  }

  /// My messages go on the right, the other person's on the left.
  Widget _bubble(ChatMessage message) {
    return Align(
      alignment: message.isMine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.7,
        ),
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: message.isMine ? AppStyles.primaryColor : Colors.white,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Text(
          message.text,
          style: TextStyle(color: message.isMine ? Colors.white : Colors.black),
        ),
      ),
    );
  }

  /// Plus icon, text box and send button.
  Widget _bottomRow() {
    if (_header?.isClosed == true) {
      return const SafeArea(
        child: Padding(
          padding: EdgeInsets.all(16),
          child: Text('This chat is closed'),
        ),
      );
    }
    return SafeArea(
      child: Container(
        color: Colors.white,
        padding: const EdgeInsets.all(8),
        child: Row(
          children: [
            IconButton(
              icon: const Icon(Icons.add),
              onPressed: () {}, // empty for now: image sharing comes later
            ),
            Expanded(
              child: TextField(
                key: const Key('chat_input'),
                controller: _textController,
                maxLength: 1000, // same limit as the backend
                decoration: const InputDecoration(
                  hintText: 'Type a message',
                  counterText: '', // hides the "0/1000" counter
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                onSubmitted: (_) => _send(), // Enter key also sends
              ),
            ),
            IconButton(
              key: const Key('chat_send'),
              icon: const Icon(Icons.send, color: AppStyles.primaryColor),
              onPressed: _send,
            ),
          ],
        ),
      ),
    );
  }
}