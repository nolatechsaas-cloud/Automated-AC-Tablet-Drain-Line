// Add a dispenser (or change its Wi-Fi): Bluetooth scan -> connect -> send Wi-Fi + account.
import 'dart:async';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';

import '../alerts.dart';
import '../ble.dart';
import '../cloud.dart';
import '../ui.dart';
import '../local.dart';

class PairScreen extends StatefulWidget {
  final Cloud cloud;
  const PairScreen({super.key, required this.cloud});

  @override
  State<PairScreen> createState() => _PairScreenState();
}

enum _Step { scan, connecting, form, sending, done }

class _PairScreenState extends State<PairScreen> {
  _Step _step = _Step.scan;
  List<ScanResult> _found = [];
  StreamSubscription<List<ScanResult>>? _scanSub;
  DispenserLink? _link;
  String? _error;
  final _ssid = TextEditingController();
  final _pass = TextEditingController();
  final _name = TextEditingController(text: 'Dispenser');
  bool _hidePw = true;
  bool _scanning = false;
  bool _bleOnly = true; // Bluetooth is the default

  @override
  void initState() {
    super.initState();
    _scan();
  }

  @override
  void dispose() {
    _scanSub?.cancel();
    FlutterBluePlus.stopScan();
    final l = _link;
    if (l != null) l.exitPairing().whenComplete(l.disconnect);
    super.dispose();
  }

  Future<void> _scan() async {
    setState(() {
      _error = null;
      _found = [];
      _scanning = true;
    });
    try {
      final perms = await [
        Permission.bluetoothScan,
        Permission.bluetoothConnect,
        Permission.locationWhenInUse,
      ].request();
      if (perms[Permission.bluetoothScan]?.isPermanentlyDenied == true ||
          perms[Permission.bluetoothConnect]?.isPermanentlyDenied == true) {
        await openAppSettings();
        throw Exception(
          'Allow "Nearby devices" for this app (Settings > Apps > Dispenser > Permissions), then try again.',
        );
      }
      if (await FlutterBluePlus.adapterState.first != BluetoothAdapterState.on) {
        try {
          await FlutterBluePlus.turnOn();
        } catch (_) {
          throw Exception('Turn Bluetooth on, then tap Search again.');
        }
      }
      _scanSub?.cancel();
      Timer? auto;
      _scanSub = FlutterBluePlus.scanResults.listen((r) {
        if (!mounted) return;
        setState(() => _found = r.where(DispenserLink.isDispenser).toList());
        // only one dispenser around: connect by itself after a moment
        if (_found.length == 1 && auto == null && _step == _Step.scan) {
          auto = Timer(const Duration(seconds: 2), () {
            if (mounted && _found.length == 1 && _step == _Step.scan) _connect(_found.first);
          });
        }
      });
      await DispenserLink.scan();
      await FlutterBluePlus.isScanning.where((s) => !s).first;
    } catch (e) {
      _error = e.toString().replaceFirst('Exception: ', '');
    }
    if (mounted) setState(() => _scanning = false);
  }

  Future<void> _connect(ScanResult r) async {
    await FlutterBluePlus.stopScan();
    setState(() {
      _step = _Step.connecting;
      _error = null;
    });
    final link = DispenserLink(r.device);
    try {
      await link.connect();
      _link = link;
      final info = link.info;
      if ((info['wifi'] ?? '').toString().isNotEmpty) _ssid.text = info['wifi'];
      if ((info['name'] ?? '').toString().isNotEmpty) _name.text = info['name'];
      _bleOnly = info['mode'] != 'cloud' || !widget.cloud.signedIn;
      setState(() => _step = _Step.form);
    } catch (e) {
      setState(() {
        _step = _Step.scan;
        _error = 'Could not connect: $e';
      });
    }
  }

  Future<void> _send() async {
    final link = _link;
    if (link == null) return;
    if (_bleOnly) return _sendBleOnly(link);
    if (!_bleOnly && _ssid.text.trim().isEmpty) {
      setState(() => _error = 'Enter your Wi-Fi name.');
      return;
    }
    setState(() {
      _step = _Step.sending;
      _error = null;
    });
    try {
      final c = widget.cloud;
      await c.token(); // make sure the saved sign-in is fresh before handing it over
      final r = await link.configure(
        ssid: _ssid.text.trim(),
        pass: _pass.text,
        name: _name.text.trim().isEmpty ? 'Dispenser' : _name.text.trim(),
        apiKey: c.apiKey,
        dbUrl: c.dbUrl,
        uid: c.uid,
        refreshToken: c.refreshToken,
      );
      setState(() {
        _step = r == 'ok' ? _Step.done : _Step.form;
        if (r != 'ok') _error = _explain(r);
      });
    } catch (e) {
      setState(() {
        _step = _Step.form;
        _error = 'Lost the Bluetooth link: $e. Short-press the dispenser button again and retry.';
      });
    }
  }

  Future<void> _sendBleOnly(DispenserLink link) async {
    setState(() {
      _step = _Step.sending;
      _error = null;
    });
    try {
      final name = _name.text.trim().isEmpty ? 'Dispenser' : _name.text.trim();
      final r = await link.configureBluetoothOnly(name: name);
      if (r == 'ok') {
        final info = Map<String, dynamic>.from(link.info)..['name'] = name;
        await LocalStore.put((info['id'] ?? link.device.remoteId.str).toString(), link.device.remoteId.str, info);
      }
      setState(() {
        _step = r == 'ok' ? _Step.done : _Step.form;
        if (r != 'ok') _error = _explain(r);
      });
    } catch (e) {
      setState(() {
        _step = _Step.form;
        _error = 'Lost the Bluetooth link: $e. Short-press the dispenser button again and retry.';
      });
    }
  }

  String _explain(String r) {
    switch (r) {
      case 'wifi_failed':
        return "The dispenser couldn't join that Wi-Fi. Check the name and password. It only works on 2.4 GHz Wi-Fi.";
      case 'account_failed':
        return 'Wi-Fi worked, but the dispenser could not sign in to your Firebase project. Sign out and in again, then retry.';
      case 'database_failed':
        return 'Wi-Fi worked, but writing to the database failed. Check the database rules (setup guide).';
      case 'no_time':
        return "The dispenser didn't take the phone's clock. Try again.";
      case 'timeout':
        return 'No answer from the dispenser. Is it still blinking? Short-press its button and retry.';
      default:
        return 'Setup failed ($r).';
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    Widget body;
    switch (_step) {
      case _Step.scan:
        body = ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              'Short-press the front button on the dispenser: one long flash, then it blinks once a second for 10 minutes '
              'while it waits for the phone (solid light = connected). Bluetooth only turns on after this press. '
              '3 quick flashes means it is turned off: hold the button 3 s to turn it on first.',
              style: t.bodyMedium,
            ),
            const SizedBox(height: 16),
            if (_scanning) const LinearProgressIndicator(),
            for (final r in _found)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.bluetooth),
                  title: Text(DispenserLink.nameOf(r)),
                  subtitle: Text('Signal ${r.rssi} dBm'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _connect(r),
                ),
              ),
            if (!_scanning && _found.isEmpty)
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text('No dispenser found yet.', textAlign: TextAlign.center),
              ),
            const SizedBox(height: 8),
            Pressable(
              feedbackOnly: true,
              child: OutlinedButton.icon(
                onPressed: _scanning ? null : _scan,
                icon: const Icon(Icons.search),
                label: const Text('Search again'),
              ),
            ),
          ],
        );
      case _Step.connecting:
        body = const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [CircularProgressIndicator(), SizedBox(height: 12), Text('Connecting...')],
          ),
        );
      case _Step.form:
      case _Step.sending:
        final busy = _step == _Step.sending;
        body = ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text('Connected to ${_link?.info['id'] ?? 'dispenser'}', style: t.titleMedium),
            const SizedBox(height: 4),
            Text(
              '${_link?.info['left'] ?? '?'} tablets left · battery ${_link?.info['battery_v'] ?? '?'} V',
              style: t.bodySmall,
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _name,
              decoration: const InputDecoration(labelText: 'Name (e.g. Attic unit)', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 16),
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(value: true, icon: Icon(Icons.bluetooth), label: Text('Bluetooth only')),
                ButtonSegment(value: false, icon: Icon(Icons.wifi), label: Text('Wi-Fi + alerts')),
              ],
              selected: {_bleOnly},
              onSelectionChanged: busy
                  ? null
                  : (v) {
                      if (!v.first && !widget.cloud.signedIn) {
                        toast(context, 'Wi-Fi mode needs your Firebase account. Set it up from the main menu first.');
                        return;
                      }
                      setState(() => _bleOnly = v.first);
                    },
            ),
            const SizedBox(height: 8),
            Text(
              _bleOnly
                  ? 'No Wi-Fi or account. To see it or control it, stand near it, short-press its button and open it in the app. '
                        'No alerts when you are away.'
                  : 'Reports over Wi-Fi every few hours. You can control it and get alerts from anywhere.',
              style: t.bodySmall,
            ),
            const SizedBox(height: 16),
            if (!_bleOnly) ...[
              TextField(
                controller: _ssid,
                decoration: const InputDecoration(labelText: 'Wi-Fi name (2.4 GHz)', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _pass,
                obscureText: _hidePw,
                decoration: InputDecoration(
                  labelText: 'Wi-Fi password',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    icon: Icon(_hidePw ? Icons.visibility : Icons.visibility_off),
                    onPressed: () => setState(() => _hidePw = !_hidePw),
                  ),
                ),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            ],
            const SizedBox(height: 16),
            Pressable(
              feedbackOnly: true,
              child: FilledButton(
                onPressed: busy ? null : _send,
                child: busy
                    ? const Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          SizedBox(height: 18, width: 18, child: CircularProgressIndicator(strokeWidth: 2)),
                          SizedBox(width: 10),
                          Text('Setting up the dispenser...'),
                        ],
                      )
                    : const Text('Connect dispenser'),
              ),
            ),
          ],
        );
      case _Step.done:
        body = ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Icon(Icons.check_circle, color: Colors.green, size: 64),
            const SizedBox(height: 8),
            Text('${_name.text} is connected', style: t.headlineSmall, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text(
              _bleOnly
                  ? 'Bluetooth only. Next time, short-press its button and open it in the app. You can test the motor now.'
                  : 'It now checks in every few hours. You can test the motor now while it is still connected.',
              textAlign: TextAlign.center,
              style: t.bodyMedium,
            ),
            const SizedBox(height: 24),
            Pressable(
              feedbackOnly: true,
              child: OutlinedButton.icon(
                icon: const Icon(Icons.south),
                label: const Text('Test drop (uses one tablet)'),
                onPressed: () async {
                  await _link?.testDrop();
                  if (context.mounted) toast(context, 'Dropping...');
                },
              ),
            ),
            const SizedBox(height: 8),
            FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
          ],
        );
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Add dispenser')),
      body: body,
    );
  }
}
