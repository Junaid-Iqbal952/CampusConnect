import 'package:flutter/material.dart';

import 'rating_api.dart';
import 'styles.dart';

class RatingPopup extends StatefulWidget {
  final int listingId;
  final String listingName;
  final String otherPersonName;
  final String token;

  const RatingPopup({
    super.key,
    required this.listingId,
    required this.listingName,
    required this.otherPersonName,
    required this.token,
  });

  @override
  State<RatingPopup> createState() => _RatingPopupState();
}

class _RatingPopupState extends State<RatingPopup> {
  int _selectedStars = 0;
  final TextEditingController _commentController = TextEditingController();
  bool _isAnonymous = false;
  bool _isSubmitting = false;
  String? _errorMessage;

  Future<void> _submit() async {
    if (_selectedStars == 0) return;

    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
    });

    try {
      await RatingApi().submitRating(
        token: widget.token,
        listingId: widget.listingId,
        stars: _selectedStars,
        comment: _commentController.text.trim(),
        isAnonymous: _isAnonymous,
      );
      if (!mounted) return;
      Navigator.pop(context, true); // signal success
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = e.toString();
        _isSubmitting = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      child: Container(
        width: 400,
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Title
            const Text(
              'Rate your rental',
              style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),

            // Subtitle
            Text(
              'How was renting from ${widget.otherPersonName}?',
              style: const TextStyle(fontSize: 14, color: Colors.black87),
            ),
            const SizedBox(height: 4),
            Text(
              '${widget.listingName} · Completed',
              style: TextStyle(fontSize: 12, color: Colors.grey[600]),
            ),
            const SizedBox(height: 20),

            // Rating (required)
            const Text(
              'Rating (required)',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.start,
              children: List.generate(5, (index) {
                final starValue = index + 1;
                return IconButton(
                  iconSize: 36,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  icon: Icon(
                    starValue <= _selectedStars
                        ? Icons.star
                        : Icons.star_border,
                    color: Colors.black87,
                  ),
                  onPressed: () {
                    setState(() => _selectedStars = starValue);
                  },
                );
              }),
            ),
            const SizedBox(height: 4),
            const Text(
              'Select 1–5 stars to enable Submit rating.',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
            const SizedBox(height: 20),

            // Comment (optional)
            const Text(
              'Comment (optional)',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _commentController,
              maxLines: 3,
              decoration: const InputDecoration(
                hintText: 'Share your experience...',
                border: OutlineInputBorder(),
                contentPadding: EdgeInsets.all(12),
              ),
            ),
            const SizedBox(height: 20),

            // Anonymous toggle
            Row(
              children: [
                Checkbox(
                  value: _isAnonymous,
                  onChanged: (val) {
                    setState(() => _isAnonymous = val ?? false);
                  },
                ),
                const Text('Post anonymously', style: TextStyle(fontSize: 14)),
              ],
            ),
            Text(
              'Otherwise shown as ${widget.otherPersonName}',
              style: const TextStyle(fontSize: 12, color: Colors.grey),
            ),

            if (_errorMessage != null) ...[
              const SizedBox(height: 10),
              Text(
                _errorMessage!,
                style: const TextStyle(color: Colors.red, fontSize: 12),
              ),
            ],

            const SizedBox(height: 20),

            // Buttons
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                OutlinedButton(
                  onPressed: () => Navigator.pop(context, false),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 12,
                    ),
                  ),
                  child: const Text('Ignore'),
                ),
                ElevatedButton(
                  onPressed: _selectedStars == 0 || _isSubmitting
                      ? null
                      : _submit,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _selectedStars == 0
                        ? Colors.grey[300]
                        : AppStyles.primaryColor,
                    foregroundColor: _selectedStars == 0
                        ? Colors.grey[600]
                        : Colors.white,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 12,
                    ),
                  ),
                  child: _isSubmitting
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text('Submit rating'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
