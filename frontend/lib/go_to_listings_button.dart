import 'package:flutter/material.dart';

import 'listings_screen.dart';
import 'styles.dart';

/// Floating button that takes the user back to the Listings page.
/// Add it to any page with:
///   Scaffold(floatingActionButton: const GoToListingsButton(), ...)
class GoToListingsButton extends StatelessWidget {
  const GoToListingsButton({super.key});

  void _goToListings(BuildContext context) {
    Navigator.pushAndRemoveUntil(
      context,
      MaterialPageRoute(builder: (context) => const ListingsScreen()),
      (route) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    return FloatingActionButton(
      heroTag: 'go_to_listings',
      tooltip: 'Go to Listings',
      backgroundColor: AppStyles.primaryColor,
      foregroundColor: Colors.white,
      onPressed: () => _goToListings(context),
      child: const Icon(Icons.home),
    );
  }
}