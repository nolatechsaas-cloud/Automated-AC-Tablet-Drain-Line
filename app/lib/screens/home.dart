import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../alerts.dart';
import '../cloud.dart';
import '../format.dart';
import '../local.dart';
import 'ble_device.dart';
import 'setup.dart';
import '../ui.dart';
import 'device.dart';
import 'pair.dart';

class HomeScreen extends StatefulWidget {
  final Cloud cloud;
  final VoidCallback onSignedOut;
  const HomeScreen({super.key, required this.cloud, required this.onSignedOut});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  List<Device>? _devices;
  String? _error;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _refresh();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    final local = await LocalStore.devices();
    var cloudList = <Device>[];
    String? err;
    if (widget.cloud.configured && widget.cloud.signedIn) {
      try {
        cloudList = await widget.cloud.devices();
        unawaited(checkAndNotify(list: cloudList).catchError((_) {}));
      } catch (e) {
        err = e.toString();
      }
    }
    if (!mounted) return;
    setState(() {
      _devices = [...cloudList.where((c) => !local.any((l) => l.id == c.id)), ...local];
      _error = err;
    });
  }

  Future<void> _pair() async {
    await Navigator.of(context).push(MaterialPageRoute(builder: (_) => PairScreen(cloud: widget.cloud)));
    _refresh();
  }

  Future<void> _setupCloud() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (c) => SetupScreen(cloud: widget.cloud, onDone: () => Navigator.of(c).pop()),
      ),
    );
    if (mounted) setState(() {});
    if (widget.cloud.signedIn) unawaited(initAlerts().catchError((_) {}));
    _refresh();
  }

  Future<void> _signOut() async {
    await widget.cloud.signOut();
    widget.onSignedOut();
  }

  @override
  Widget build(BuildContext context) {
    final devices = _devices;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: GlassBar(
        actions: [
          PopupMenuButton<String>(
            onSelected: (v) => v == 'out'
                ? _signOut()
                : v == 'cloud'
                ? _setupCloud()
                : null,
            itemBuilder: (_) => widget.cloud.signedIn
                ? [
                    PopupMenuItem(enabled: false, child: Text(widget.cloud.email)),
                    const PopupMenuItem(value: 'out', child: Text('Sign out')),
                  ]
                : [const PopupMenuItem(value: 'cloud', child: Text('Optional: Wi-Fi + alerts away from home'))],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _pair,
        icon: const Icon(Icons.add),
        label: const Text('Add dispenser'),
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: ListView(
          padding: EdgeInsets.fromLTRB(16, MediaQuery.paddingOf(context).top + kToolbarHeight, 16, 110),
          children: [
            const LargeTitle('Dispensers'),
            if (_error != null)
              Card(
                color: Theme.of(context).colorScheme.errorContainer,
                child: ListTile(leading: const Icon(Icons.cloud_off), title: Text(_error!)),
              ),
            if (devices == null && _error == null)
              const Padding(
                padding: EdgeInsets.all(48),
                child: Center(child: CircularProgressIndicator()),
              ),
            if (devices != null && devices.isEmpty)
              Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  children: [
                    const Icon(Icons.bluetooth_searching, size: 48),
                    const SizedBox(height: 12),
                    const Text(
                      'No dispensers yet.\nHold the front button on the dispenser 5 s until the light goes solid '
                      '(then it blinks once a second), then tap Add dispenser.',
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            for (final d in devices ?? <Device>[]) _DeviceCard(device: d, onTap: () => _open(d)),
          ],
        ),
      ),
    );
  }

  Future<void> _open(Device d) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => d.local
            ? BleDeviceScreen(cloud: widget.cloud, device: d)
            : DeviceScreen(cloud: widget.cloud, deviceId: d.id),
      ),
    );
    _refresh();
  }
}

Color statusColor(BuildContext context, Device d) {
  final cs = Theme.of(context).colorScheme;
  if (!d.on) return cs.outline;
  if (d.overdue) return Colors.orange;
  switch (d.status) {
    case 'OK':
      return Colors.green;
    case 'Low battery':
      return Colors.orange;
    default:
      return cs.error;
  }
}

String statusLabel(Device d) {
  if (!d.hasData) return d.local ? 'Not read yet' : 'Waiting for first check-in';
  if (!d.on) return 'Off';
  if (d.overdue) return 'Not checking in';
  return d.status;
}

class _DeviceCard extends StatelessWidget {
  final Device device;
  final VoidCallback onTap;
  const _DeviceCard({required this.device, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final d = device;
    final t = Theme.of(context).textTheme;
    final pending = d.cmd.isNotEmpty;
    return Pressable(
      onTap: onTap,
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(child: Text(d.name, style: t.titleLarge)),
                  _StatusPill(label: statusLabel(d), color: statusColor(context, d)),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: _Stat(icon: Icons.medication_outlined, label: 'Tablets', value: '${d.left} / ${d.slots}'),
                  ),
                  Expanded(
                    child: _Stat(icon: d.onUsb ? Icons.power : Icons.battery_std, label: 'Power', value: d.batteryText),
                  ),
                  Expanded(
                    child: _Stat(icon: Icons.event, label: 'Next dose', value: inDays(d.nextDue)),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              LinearProgressIndicator(
                value: d.slots == 0 ? 0 : d.left / d.slots,
                minHeight: 6,
                borderRadius: BorderRadius.circular(3),
              ),
              const SizedBox(height: 8),
              Text(
                d.local
                    ? 'Bluetooth only · last connected ${ago(d.lastSeen)}'
                    : pending
                    ? 'Command waiting for next check-in'
                    : 'Checked in ${ago(d.lastSeen)}',
                style: t.bodySmall,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatusPill extends StatelessWidget {
  final String label;
  final Color color;
  const _StatusPill({required this.label, required this.color});

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    decoration: BoxDecoration(color: color.withValues(alpha: 0.14), borderRadius: BorderRadius.circular(20)),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, letterSpacing: -0.1, color: color),
        ),
      ],
    ),
  );
}

class _Stat extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  const _Stat({required this.icon, required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 16),
            const SizedBox(width: 4),
            Text(label, style: t.labelMedium),
          ],
        ),
        const SizedBox(height: 2),
        Text(value, style: t.titleMedium),
      ],
    );
  }
}
