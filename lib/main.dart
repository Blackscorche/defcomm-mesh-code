import 'package:flutter/material.dart';
import 'package:get_storage/get_storage.dart';

import 'core/navigation/app_navigator.dart';
import 'features/off_grid_mesh/presentation/pages/mesh_home_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await GetStorage.init();
  runApp(const OffGridMeshApp());
}

class OffGridMeshApp extends StatelessWidget {
  const OffGridMeshApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Off-Grid Mesh',
      navigatorKey: navigatorKey,
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF8BC34A),
          brightness: Brightness.dark,
        ),
      ),
      home: const MeshHomePage(),
    );
  }
}
