import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'api_service.dart';

/// Green dot when the given user was active in the last 60 seconds (SCRUM-35).
class OnlineDot extends StatefulWidget {
  final int? userId;
  final double size;

  const OnlineDot({
    super.key,
    required this.userId,
    this.size = 10,
  });

  @override
  State<OnlineDot> createState() => _OnlineDotState();
}

class _OnlineDotState extends State<OnlineDot> {
  bool _isOnline = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _checkStatus();
    _timer = Timer.periodic(const Duration(seconds: 15), (_) => _checkStatus());
  }

  @override
  void didUpdateWidget(covariant OnlineDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.userId != widget.userId) {
      _checkStatus();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _checkStatus() async {
    final uid = widget.userId;
    if (uid == null) {
      if (mounted && _isOnline) setState(() => _isOnline = false);
      return;
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final token = prefs.getString('auth_token') ?? '';
      if (token.isEmpty) return;

      final res = await http
          .get(
            Uri.parse('$apiBaseUrl/users/$uid/online-status'),
            headers: {'Authorization': 'Bearer $token'},
          )
          .timeout(const Duration(seconds: 10));

      if (res.statusCode != 200) return;
      final body = jsonDecode(res.body);

      bool online = body['is_online'] == true;
      if (!online && body['last_seen'] != null) {
        final parsed = DateTime.tryParse(body['last_seen'].toString());
        if (parsed != null) {
          final diffSeconds =
              DateTime.now().toUtc().difference(parsed.toUtc()).inSeconds;
          online = diffSeconds <= 60;
        }
      }

      if (mounted && online != _isOnline) {
        setState(() => _isOnline = online);
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    if (!_isOnline) return const SizedBox.shrink();
    return Container(
      key: Key('online_dot_${widget.userId}'),
      width: widget.size,
      height: widget.size,
      decoration: const BoxDecoration(
        color: Colors.green,
        shape: BoxShape.circle,
      ),
    );
  }
}