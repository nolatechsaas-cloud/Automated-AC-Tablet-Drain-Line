import 'package:material_ui/material_ui.dart';

import 'alerts.dart';
import 'cloud.dart';
import 'demo.dart';
import 'screens/home.dart';
import 'ui.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const demo = bool.fromEnvironment('DEMO');
  final cloud = demo ? DemoCloud() : await Cloud.load();
  runApp(DispenserApp(cloud: cloud));
  if (demo || !cloud.signedIn) return; // alerts only exist in the optional Wi-Fi mode
  try {
    await initAlerts();
  } catch (_) {}
}

class DispenserApp extends StatefulWidget {
  final Cloud cloud;
  const DispenserApp({super.key, required this.cloud});

  @override
  State<DispenserApp> createState() => _DispenserAppState();
}

class _DispenserAppState extends State<DispenserApp> {
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Tablet Dispenser',
      debugShowCheckedModeBanner: false,
      theme: appleTheme(Brightness.light),
      darkTheme: appleTheme(Brightness.dark),
      scrollBehavior: const AppleScroll(),
      // Bluetooth is the default: always open on the dispenser list. Wi-Fi + alerts is optional (menu).
      home: HomeScreen(cloud: widget.cloud, onSignedOut: () => setState(() {})),
    );
  }
}
