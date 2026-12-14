import 'dart:async';

import 'package:flutter/material.dart';

/// SCRUM-40: a live countdown to the end of a rental, shown to both the
/// lender (Requests on My Dashboard) and the borrower (My Requests).
///
///   more than a day  -> "2d 4h left"
///   more than an hour -> "3h 12m left"
///   under an hour    -> "12m 05s left"  (ticks every second)
///
/// When the time runs out it calls [onEnded], so the card can swap to its
/// "Ended ..." line (collect / return the item).
class RentalCountdown extends StatefulWidget {
  final DateTime endTime;
  final VoidCallback? onEnded;
  final Color color;

  const RentalCountdown({
    super.key,
    required this.endTime,
    this.onEnded,
    this.color = const Color(0xFF9004A5), // app purple
  });

  @override
  State<RentalCountdown> createState() => _RentalCountdownState();
}

class _RentalCountdownState extends State<RentalCountdown> {
  Timer? _timer;
  late Duration _left;

  @override
  void initState() {
    super.initState();
    _left = widget.endTime.difference(DateTime.now());
    // One tick a second is cheap: only approved rentals show a countdown.
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  @override
  void didUpdateWidget(RentalCountdown oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.endTime != widget.endTime) {
      _left = widget.endTime.difference(DateTime.now());
    }
  }

  void _tick() {
    if (!mounted) return;
    final left = widget.endTime.difference(DateTime.now());
    if (left <= Duration.zero) {
      _timer?.cancel();
      widget.onEnded?.call(); // the card rebuilds with "Ended ..."
      return;
    }
    setState(() => _left = left);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.timer_outlined, size: 14, color: widget.color),
          const SizedBox(width: 4),
          Text(
            formatTimeLeft(_left),
            style: TextStyle(
              color: widget.color,
              fontSize: 12,
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()], // digits don't jump
            ),
          ),
        ],
      ),
    );
  }
}

/// "2d 4h left" / "3h 12m left" / "12m 05s left" / "0s left".
String formatTimeLeft(Duration left) {
  if (left <= Duration.zero) return '0s left';
  final days = left.inDays;
  final hours = left.inHours % 24;
  final minutes = left.inMinutes % 60;
  final seconds = left.inSeconds % 60;
  if (days > 0) return '${days}d ${hours}h left';
  if (left.inHours > 0) return '${hours}h ${minutes}m left';
  return '${minutes}m ${seconds.toString().padLeft(2, '0')}s left';
}
