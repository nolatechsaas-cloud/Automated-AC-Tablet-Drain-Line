// A Bluetooth-only dispenser: connect when you're near it (after holding its button 5 s),
// read its status and control it directly. Nothing goes through the internet.
import 'dart:async';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';

import '../alerts.dart';
import '../ble.dart';
import '../cloud.dart';
import '../format.dart';
import '../ui.dart';
import '../local.dart';
import 'pair.dart';

class BleDeviceScreen extends StatefulWidget {
  final Cloud cloud;
  final Device device;
  const BleDeviceScreen({super.key, required this.cloud, required this.device});

  @override
  State<BleDeviceScreen> createState() => _BleDeviceScreenState();
}

enum _Phase { searching, connecting, connected, notFound }

class _BleDeviceScreenState extends State<BleDeviceScreen> {
  late Device _d = widget.device;
  _Phase _phase = _Phase.searching;
  DispenserLink? _link;
  StreamSubscription? _scanSub, _infoSub, _connSub;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _connect();
  }

  @override
  void dispose() {
    _scanSub?.cancel();
    _infoSub?.cancel();
    _connSub?.cancel();
    FlutterBluePlus.stopScan();
    final l = _link;
    if (l != null) l.exitPairing().whenComplete(l.disconnect);
    super.dispose();
  }

  bool _matches(ScanResult r) {
    if (widget.device.remoteId.isNotEmpty && r.device.remoteId.str == widget.device.remoteId) return true;
    final id = widget.device.id;
    return id.length >= 4 && DispenserLink.nameOf(r).endsWith(id.substring(id.length - 4));
  }

  Future<void> _connect() async {
    setState(() {
      _phase = _Phase.searching;
      _error = null;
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
          throw Exception('Turn Bluetooth on, then tap Connect.');
        }
      }
      final found = Completer<ScanResult?>();
      _scanSub?.cancel();
      _scanSub = FlutterBluePlus.scanResults.listen((list) {
        for (final r in list) {
          if (_matches(r) && !found.isCompleted) found.complete(r);
        }
      });
      await DispenserLink.scan();
      unawaited(
        FlutterBluePlus.isScanning.where((s) => !s).first.then((_) {
          if (!found.isCompleted) found.complete(null);
        }),
      );
      final r = await found.future;
      await FlutterBluePlus.stopScan();
      if (r == null) {
        if (mounted) setState(() => _phase = _Phase.notFound);
        return;
      }
      if (mounted) setState(() => _phase = _Phase.connecting);
      final link = DispenserLink(r.device);
      await link.connect();
      _link = link;
      await link.setTime();
      _infoSub = link.infoStream.listen(_onInfo);
      _connSub = r.device.connectionState.listen((s) {
        if (s == BluetoothConnectionState.disconnected && mounted && _phase == _Phase.connected) {
          setState(() {
            _phase = _Phase.notFound;
            _link = null;
            _error = 'Disconnected. The Bluetooth window may have ended: hold the button 5 s and tap Connect.';
          });
        }
      });
      _onInfo(link.info);
      if (mounted) setState(() => _phase = _Phase.connected);
    } catch (e) {
      if (mounted) {
        setState(() {
          _phase = _Phase.notFound;
          _error = e.toString().replaceFirst('Exception: ', '');
        });
      }
    }
  }

  Future<void> _onInfo(Map<String, dynamic> info) async {
    if (info.isEmpty) return;
    await LocalStore.put(widget.device.id, _link?.device.remoteId.str ?? widget.device.remoteId, info);
    final all = await LocalStore.devices();
    final d = all.where((x) => x.id == widget.device.id);
    if (mounted && d.isNotEmpty) setState(() => _d = d.first);
  }

  Future<void> _do(Future<void> Function(DispenserLink) f, String msg) async {
    final l = _link;
    if (l == null) return;
    setState(() => _busy = true);
    try {
      await f(l);
      if (mounted) toast(context, msg);
    } catch (e) {
      if (mounted) toast(context, 'Failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirm(String title, String body, String ok) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(ok)),
        ],
      ),
    );
    return r == true;
  }

  Future<void> _dropNow() async {
    if (await _confirm('Drop one tablet now?', 'The ${_d.intervalDays}-day count restarts from this drop.', 'Drop')) {
      await _do((l) => l.drop(), 'Dropping...');
    }
  }

  Future<void> _testDrop() async {
    if (await _confirm('Test drop?', 'Drops one tablet to test the motor. The dose schedule stays as it is.', 'Test')) {
      await _do((l) => l.testDrop(), 'Dropping...');
    }
  }

  Future<void> _refill() async {
    var n = _d.slots.toDouble();
    final r = await showDialog<int>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('Refilled'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('How many tablets did you load?'),
              Text('${n.round()}', style: Theme.of(c).textTheme.displaySmall),
              Slider(
                value: n,
                min: 1,
                max: _d.slots.toDouble(),
                divisions: _d.slots - 1,
                onChanged: (v) => set(() => n = v),
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, n.round()), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (r != null) await _do((l) => l.refill(r), 'Saved: $r tablets');
  }

  Future<void> _settings() async {
    final name = TextEditingController(text: _d.name);
    var interval = _d.intervalDays.toDouble();
    var testOn = _d.testMinutes > 0;
    var skip = _d.skipMonths;
    final testMin = TextEditingController(text: '${_d.testMinutes > 0 ? _d.testMinutes : 10}');
    final r = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('Settings'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: name,
                decoration: const InputDecoration(labelText: 'Name'),
              ),
              const SizedBox(height: 16),
              Text('One tablet every ${interval.round()} days'),
              Slider(value: interval, min: 1, max: 90, divisions: 89, onChanged: (v) => set(() => interval = v)),
              Text('Counted from the last drop.', style: Theme.of(c).textTheme.bodySmall),
              const SizedBox(height: 12),
              const Text("Don't drop in these months"),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (var i = 0; i < 12; i++)
                    FilterChip(
                      label: Text(Device.monthNames[i]),
                      selected: skip & (1 << i) != 0,
                      onSelected: (v) => set(() => skip = v ? skip | (1 << i) : skip & ~(1 << i)),
                    ),
                ],
              ),
              Text('A drop that falls in one of these moves to the 1st of the next month.',
                  style: Theme.of(c).textTheme.bodySmall),
              const SizedBox(height: 12),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Test mode'),
                subtitle: const Text('Drop every few minutes instead of days. Turn off when done.'),
                value: testOn,
                onChanged: (v) => set(() => testOn = v),
              ),
              if (testOn)
                TextField(
                  controller: testMin,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Drop every (minutes, 2-1440)'),
                ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (r != true) return;
    await _do((l) async {
      final n = name.text.trim();
      if (n.isNotEmpty && n != _d.name) await l.rename(n);
      if (interval.round() != _d.intervalDays) await l.setInterval(interval.round());
      final tm = testOn ? (int.tryParse(testMin.text.trim()) ?? 10).clamp(2, 1440) : 0;
      if (tm != _d.testMinutes) await l.setTestMinutes(tm);
      if (skip == 0xFFF) skip = 0; // all 12 makes no sense: treat as none
      if (skip != _d.skipMonths) await l.setSkipMonths(skip);
    }, 'Saved');
  }

  Future<void> _menu(String v) async {
    if (v == 'remove') {
      if (!await _confirm(
        'Remove from this phone?',
        'The dispenser keeps dosing on its own. You can add it again any time.',
        'Remove',
      )) {
        return;
      }
      await LocalStore.remove(widget.device.id);
      if (mounted) Navigator.pop(context);
    } else if (v == 'wifi') {
      final l = _link;
      _link = null;
      if (l != null) await l.disconnect();
      if (!mounted) return;
      await Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => PairScreen(cloud: widget.cloud)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _d;
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    final live = _phase == _Phase.connected;
    final can = live && !_busy;
    Widget banner;
    switch (_phase) {
      case _Phase.searching:
      case _Phase.connecting:
        banner = Card(
          child: ListTile(
            leading: const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2)),
            title: Text(_phase == _Phase.searching ? 'Looking for ${d.name}...' : 'Connecting...'),
            subtitle: const Text('Hold the front button 5 s (light goes solid) if its light is not blinking.'),
          ),
        );
      case _Phase.connected:
        banner = Card(
          color: cs.primaryContainer,
          child: const ListTile(
            leading: Icon(Icons.bluetooth_connected),
            title: Text('Connected'),
            subtitle: Text('Clock set from your phone.'),
          ),
        );
      case _Phase.notFound:
        banner = Card(
          color: cs.errorContainer,
          child: ListTile(
            leading: const Icon(Icons.bluetooth_disabled),
            title: Text(_error ?? 'Not found nearby'),
            subtitle: const Text('Hold the front button 5 s until the light goes solid, let go (it blinks once a second), then tap Connect.'),
            trailing: FilledButton(onPressed: _connect, child: const Text('Connect')),
          ),
        );
    }
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: GlassBar(
        title: Text(d.name),
        actions: [
          IconButton(icon: const Icon(Icons.tune), tooltip: 'Settings', onPressed: can ? _settings : null),
          PopupMenuButton<String>(
            onSelected: _menu,
            itemBuilder: (_) => [
              if (widget.cloud.signedIn) const PopupMenuItem(value: 'wifi', child: Text('Switch to Wi-Fi mode')),
              const PopupMenuItem(value: 'remove', child: Text('Remove from this phone')),
            ],
          ),
        ],
      ),
      body: ListView(
        padding: EdgeInsets.fromLTRB(16, MediaQuery.paddingOf(context).top + kToolbarHeight + 8, 16, 32),
        children: [
          banner,
          if (d.status == 'Jam')
            Card(
              color: cs.tertiaryContainer,
              child: const ListTile(
                leading: Icon(Icons.build_outlined),
                title: Text(
                  "The carousel didn't get back home. Check for a stuck tablet, then tap Refilled to re-home it.",
                ),
              ),
            ),
          const SizedBox(height: 8),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Text('${d.left}', style: t.displayLarge?.copyWith(color: cs.primary)),
                  Text('of ${d.slots} tablets left', style: t.titleMedium),
                  const SizedBox(height: 12),
                  LinearProgressIndicator(
                    value: d.slots == 0 ? 0 : d.left / d.slots,
                    minHeight: 10,
                    borderRadius: BorderRadius.circular(5),
                  ),
                  const SizedBox(height: 8),
                  Text(live ? 'Live' : 'As of ${dateTime(d.lastSeen)}', style: t.bodySmall),
                ],
              ),
            ),
          ),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.info_outline),
                  title: const Text('Status'),
                  trailing: Text(d.on ? d.status : 'Off'),
                ),
                ListTile(
                  leading: const Icon(Icons.event),
                  title: const Text('Next dose'),
                  trailing: Text('${date(d.nextDue)}\n${inDays(d.nextDue)}', textAlign: TextAlign.right),
                ),
                ListTile(
                  leading: const Icon(Icons.history),
                  title: const Text('Last drop'),
                  trailing: Text(dateTime(d.lastDrop)),
                ),
                ListTile(
                  leading: const Icon(Icons.repeat),
                  title: const Text('Dose interval'),
                  trailing: Text(d.intervalText),
                ),
                if (d.skipMonths != 0)
                  ListTile(
                    leading: const Icon(Icons.event_busy),
                    title: const Text('No drops in'),
                    trailing: Text(d.skipText),
                  ),
                ListTile(
                  leading: const Icon(Icons.battery_std),
                  title: const Text('Battery'),
                  trailing: Text('${d.batteryPct}%  (${d.batteryV.toStringAsFixed(2)} V)'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(
                child: Pressable(
                  feedbackOnly: true,
                  child: FilledButton.icon(
                    onPressed: can && d.on ? _dropNow : null,
                    icon: const Icon(Icons.south),
                    label: const Text('Drop now'),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Pressable(
                  feedbackOnly: true,
                  child: FilledButton.tonalIcon(
                    onPressed: can ? _refill : null,
                    icon: const Icon(Icons.inventory_2_outlined),
                    label: const Text('Refilled'),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Pressable(
            feedbackOnly: true,
            child: OutlinedButton.icon(
              onPressed: can && d.on ? _testDrop : null,
              icon: const Icon(Icons.science_outlined),
              label: const Text('Test drop'),
            ),
          ),
          const SizedBox(height: 24),
          Text('Bluetooth only · firmware ${d.fw} · ${d.id}', style: t.bodySmall, textAlign: TextAlign.center),
        ],
      ),
    );
  }
}
