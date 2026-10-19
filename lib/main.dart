import 'package:flutter/material.dart';

import 'poc/clearance_poc_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const PaheBatcherApp());
}

class PaheBatcherApp extends StatelessWidget {
  const PaheBatcherApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PaheBatcher',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        useMaterial3: true,
      ),
      home: const ClearancePocScreen(),
    );
  }
}
