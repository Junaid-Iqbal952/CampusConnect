import 'package:flutter/material.dart';

import 'splash_screen.dart';
import 'chat_screen.dart';

void main() {
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'CampusConnect',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color.fromARGB(255, 236, 81, 54),
        ),
        useMaterial3: true,
      ),
      // Splash checks the saved login: logged in -> Listings, otherwise -> Welcome.
      home: const ChatScreen(
        threadId: 1,
      ), // TODO: remove this, just for testing
    );
  }
}
