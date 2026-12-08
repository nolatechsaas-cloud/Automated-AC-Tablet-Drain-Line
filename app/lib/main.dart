import 'package:material_ui/material_ui.dart';

import 'alerts.dart';
import 'cloud.dart';
import 'demo.dart';
import 'screens/home.dart';
import 'screens/setup.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const demo = bool.fromEnvironment('DEMO');
  final cloud = demo ? DemoCloud() : await Cloud.load();
  final p = await SharedPreferences.getInstance();
  final bleStart = p.getBool('ble_only_start') ?? false;
  runApp(DispenserApp(cloud: cloud, bleStart: bleStart));
  if (demo) return;
  try {
    await initAlerts();
  } catch (_) {}
}

class DispenserApp extends StatefulWidget {
  final Cloud cloud;
  final bool bleStart;
  const DispenserApp({super.key, required this.cloud, this.bleStart = false});

  @override
  State<DispenserApp> createState() => _DispenserAppState();
}

class _DispenserAppState extends State<DispenserApp> {
  late bool _bleStart = widget.bleStart;
  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF0E7C86);
    final cloud = widget.cloud;
    return MaterialApp(
      title: 'Tablet Dispenser',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: seed), useMaterial3: true),
      darkTheme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.dark), useMaterial3: true),
      home: (cloud.configured && cloud.signedIn) || _bleStart
          ? HomeScreen(cloud: cloud, onSignedOut: () => setState(() {}))
          : SetupScreen(
              cloud: cloud,
              onDone: () => setState(() {}),
              onBluetoothOnly: () async {
                final p = await SharedPreferences.getInstance();
                await p.setBool('ble_only_start', true);
                setState(() => _bleStart = true);
              },
            ),
    );
  }
}
