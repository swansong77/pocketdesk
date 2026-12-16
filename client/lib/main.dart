import 'package:flutter/material.dart';

import 'app/theme.dart';
import 'features/home/home_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const PocketDeskApp());
}

class PocketDeskApp extends StatelessWidget {
  const PocketDeskApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PocketDesk',
      debugShowCheckedModeBanner: false,
      theme: PocketDeskTheme.dark(),
      home: const HomeScreen(),
    );
  }
}
