import 'dart:async';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'api_service.dart';
import 'auth_session.dart';
import 'chat_api.dart';
import 'online_dot.dart';
import 'styles.dart';

/// Info for the top bar of the chat (extended with otherUserId for OnlineDot).
class ChatHeaderInfo {
  final int? otherUserId;
  final String otherUserName;
  final String listingTitle;
  final bool isClosed;

  ChatHeaderInfo({
    required this.otherUserId,
    required this.otherUserName,
    required this.listingTitle,
    required this.isClosed,
  });
}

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
  final ScrollController _scrollController = ScrollController();

  ChatHeaderInfo? _header;
  final List<ChatMessage> _messages = [];
  bool _isLoading = true;
  bool _isFetching = false;
  bool _isSending = false;
  bool _isTyping = false;
  bool _markedReadOnOpen = false;
  String? _errorMessage;
  Timer? _timer;
  Timer? _typingTimer;

  @override
  void initState() {
    super.initState();
    _markReadOnce();
    _refresh();
    // Check for new messages and typing status every 3 seconds.
    _timer = Timer.periodic(const Duration(seconds: 3), (_) {
      _refresh();
      _checkTyping();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _typingTimer?.cancel();
    _textController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  Future<String> _token() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('auth_token') ?? '';
  }

  Future<void> _markReadOnce() async {
    if (_markedReadOnOpen) return;
    _markedReadOnOpen = true;
    try {
      final token = await _token();
      if (token.isNotEmpty) {
        await _api.markChatRead(token: token, threadId: widget.threadId);
      }
    } catch (_) {}
  }

  /// Loads the top bar (first time only) and any new messages.
  Future<void> _refresh() async {
    if (_isFetching) return;
    _isFetching = true;
    try {
      final token = await _token();
      ChatHeaderInfo? header = _header;
      if (header == null || !header.isClosed) {
        final rawHeader = await _api.getHeader(
          token: token,
          threadId: widget.threadId,
        );
        header = ChatHeaderInfo(
          otherUserId: header?.otherUserId,
          otherUserName: rawHeader.otherUserName,
          listingTitle: rawHeader.listingTitle,
          isClosed: rawHeader.isClosed,
        );
      }
      final newMessages = await _api.getMessages(
        token: token,
        threadId: widget.threadId,
        after: _messages.isEmpty ? 0 : _messages.last.id,
      );
      if (!mounted) return;
      setState(() {
        _header = header;
        _messages.addAll(newMessages);
        if (newMessages.isNotEmpty) {
          _scrollToBottom();
        }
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

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          0.0,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        );
      }
    });
  }

  // --- TYPING DOTS LOGIC ---
  /* Future<void> _checkTyping() async {
    try {
      final token = await _token();
      final isTyping = await _api.checkTypingStatus(
        token: token,
        threadId: widget.threadId,
      );
      if (mounted && isTyping != _isTyping) {
        setState(() => _isTyping = isTyping);
      }
    } catch (_) {}
  } */

  Future<void> _checkTyping() async {
    try {
      final token = await _token();
      final serverSaysTyping = await _api.checkTypingStatus(
        token: token,
        threadId: widget.threadId,
      );
      print("SERVER SAYS TYPING: $serverSaysTyping"); // Check your terminal!

      if (mounted && serverSaysTyping != _isTyping) {
        setState(() => _isTyping = serverSaysTyping);
      }
    } catch (e) {
      print("TYPING CHECK ERROR: $e");
    }
  }

  DateTime _lastTypingPing = DateTime.fromMillisecondsSinceEpoch(0);

  void _onTextChanged(String text) {
    if (text.isEmpty) return;
    final now = DateTime.now();
    if (now.difference(_lastTypingPing) < const Duration(seconds: 2)) return;
    _lastTypingPing = now;
    _token().then((token) {
      _api
          .sendTypingStatus(token: token, threadId: widget.threadId)
          .catchError((e) => debugPrint('typing ping failed: $e'));
    });
  }

  /* void _onTextChanged(String text) {
    if (text.isNotEmpty) {
      _token().then((token) {
        _api.sendTypingStatus(token: token, threadId: widget.threadId);
      });
    }
  } */

  /* void _onTextChanged(String text) {
    print("TYPING DETECTED: $text");
    if (text.isNotEmpty) {
      // 1. Show dots instantly on your own screen
      if (!_isTyping) {
        setState(() => _isTyping = true);
      }

      // 2. Hide dots after 3 seconds of inactivity
      _typingTimer?.cancel();
      _typingTimer = Timer(const Duration(seconds: 3), () {
        if (mounted) setState(() => _isTyping = false);
      });

      // 3. Send ping to the backend (for the other person)
      _token().then((token) {
        _api.sendTypingStatus(token: token, threadId: widget.threadId);
      });
    } else {
      // If the text box is empty, hide the dots immediately
      _typingTimer?.cancel();
      if (mounted) setState(() => _isTyping = false);
    }
  } */
  // ---------------------------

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
      await _refresh();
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
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    _header?.otherUserName ?? 'Chat',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 6),
                OnlineDot(userId: _header?.otherUserId),
              ],
            ),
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
              child: Text(
                _errorMessage!,
                style: const TextStyle(color: Colors.red),
              ),
            ),
          Expanded(child: _messageList()),

          // --- TYPING INDICATOR UI ---
          if (_isTyping)
            const Padding(
              padding: EdgeInsets.only(left: 16, bottom: 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  "typing...",
                  style: TextStyle(
                    fontStyle: FontStyle.italic,
                    color: Colors.grey,
                  ),
                ),
              ),
            ),
          // ---------------------------

          _bottomRow(),
        ],
      ),
    );
  }

  Widget _messageList() {
    if (_isLoading) return const Center(child: CircularProgressIndicator());
    if (_messages.isEmpty) return const Center(child: Text('No messages yet'));
    return ListView.builder(
      controller: _scrollController,
      reverse: true,
      padding: const EdgeInsets.all(12),
      itemCount: _messages.length,
      itemBuilder: (context, index) =>
          _bubble(_messages[_messages.length - 1 - index]),
    );
  }

  Widget _bubble(ChatMessage message) {
    final hasImage = message.imageUrl != null && message.imageUrl!.isNotEmpty;

    return Align(
      alignment: message.isMine ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.65,
        ),
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: hasImage
            ? const EdgeInsets.all(4)
            : const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: message.isMine ? AppStyles.primaryColor : Colors.white,
          borderRadius: BorderRadius.circular(16),
        ),
        child: hasImage
            ? GestureDetector(
                onTap: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => Scaffold(
                        backgroundColor: Colors.black,
                        appBar: AppBar(
                          backgroundColor: Colors.transparent,
                          elevation: 0,
                          iconTheme: const IconThemeData(color: Colors.white),
                        ),
                        extendBodyBehindAppBar: true,
                        body: Center(
                          child: InteractiveViewer(
                            child: Image.network(message.imageUrl!),
                          ),
                        ),
                      ),
                    ),
                  );
                },
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: Image.network(
                    message.imageUrl!,
                    height: 200,
                    width: 200,
                    fit: BoxFit.cover,
                    loadingBuilder: (context, child, progress) {
                      if (progress == null) return child;
                      return Container(
                        height: 200,
                        width: 200,
                        color: Colors.grey[200],
                        child: const Center(child: CircularProgressIndicator()),
                      );
                    },
                    errorBuilder: (context, error, stack) => Container(
                      height: 200,
                      width: 200,
                      color: Colors.grey[300],
                      child: const Icon(Icons.broken_image, color: Colors.grey),
                    ),
                  ),
                ),
              )
            : Text(
                message.text,
                style: TextStyle(
                  color: message.isMine ? Colors.white : Colors.black,
                ),
              ),
      ),
    );
  }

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
              onPressed: _isSending ? null : _pickAndUploadImage,
            ),
            Expanded(
              child: TextField(
                key: const Key('chat_input'),
                controller: _textController,
                maxLength: 1000,
                onChanged: _onTextChanged,
                decoration: const InputDecoration(
                  hintText: 'Type a message',
                  counterText: '',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                onSubmitted: (_) => _send(),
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

  Future<void> _pickAndUploadImage() async {
    final ImagePicker picker = ImagePicker();
    final XFile? image = await picker.pickImage(source: ImageSource.gallery);
    if (image == null) return;

    setState(() => _isSending = true);
    try {
      final bytes = await image.readAsBytes();

      await _api.uploadImage(
        token: await _token(),
        threadId: widget.threadId,
        fileBytes: bytes,
        fileName: image.name,
      );
      await _refresh();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Upload failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }
}
