import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../alerts.dart';
import '../cloud.dart';
import '../format.dart';
import '../ui.dart';
import 'home.dart' show statusColor, statusLabel;

class DeviceScreen extends StatefulWidget {
  final Cloud cloud;
  final String deviceId;
  const DeviceScreen({super.key, required this.cloud, required this.deviceId});

  @override
  State<DeviceScreen> createState() => _DeviceScreenState();
}

const _cmdNames = {
  'drop': 'Drop one tablet',
  'refill': 'Refilled',
  'interval_days': 'Change dose interval',
  'checkin_hours': 'Change check-in time',
  'name': 'Rename',
};

class _DeviceScreenState extends State<DeviceScreen> {
  Device? _d;
  String? _error;
  Timer? _timer;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _refresh();
    // refresh often: while the dispenser is in pairing mode it syncs every 30 s
    _timer = Timer.periodic(const Duration(seconds: 10), (_) => _refresh());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final list = await widget.cloud.devices();
      final d = list.where((x) => x.id == widget.deviceId);
      if (!mounted) return;
      setState(() {
        _d = d.isEmpty ? null : d.first;
        _error = null;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _send(Map<String, dynamic> cmd, String done) async {
    setState(() => _busy = true);
    try {
      await widget.cloud.sendCmd(widget.deviceId, cmd);
      if (mounted) toast(context, done);
      await _refresh();
    } catch (e) {
      if (mounted) toast(context, e.toString());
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
    if (await _confirm(
      'Drop one tablet?',
      'The dispenser drops a tablet at its next check-in. The 30-day count restarts from that drop.',
      'Drop',
    )) {
      await _send({'drop': DateTime.now().millisecondsSinceEpoch}, 'Drop queued');
    }
  }

  Future<void> _refill() async {
    final d = _d!;
    var n = d.slots.toDouble();
    final r = await showDialog<int>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('Refilled'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('How many tablets did you load?', style: Theme.of(c).textTheme.bodyMedium),
              const SizedBox(height: 8),
              Text('${n.round()}', style: Theme.of(c).textTheme.displaySmall),
              Slider(
                value: n,
                min: 1,
                max: d.slots.toDouble(),
                divisions: d.slots - 1,
                onChanged: (v) => set(() => n = v),
              ),
              Text('The next dose stays on its current date.', style: Theme.of(c).textTheme.bodySmall),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, n.round()), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (r != null) await _send({'refill': r}, 'Refill queued');
  }

  Future<void> _settings() async {
    final d = _d!;
    final name = TextEditingController(text: d.name);
    var interval = d.intervalDays.toDouble();
    var checkin = d.checkinHours.toDouble();
    final r = await showDialog<bool>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: const Text('Settings'),
          content: SingleChildScrollView(
            child: Column(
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
                Text('Check in every ${checkin.round()} h'),
                Slider(value: checkin, min: 1, max: 24, divisions: 23, onChanged: (v) => set(() => checkin = v)),
                Text(
                  'More often = app commands act sooner, but the AA batteries run down faster.',
                  style: Theme.of(c).textTheme.bodySmall,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (r != true) return;
    final cmd = <String, dynamic>{};
    if (name.text.trim().isNotEmpty && name.text.trim() != d.name) cmd['name'] = name.text.trim();
    if (interval.round() != d.intervalDays) cmd['interval_days'] = interval.round();
    if (checkin.round() != d.checkinHours) cmd['checkin_hours'] = checkin.round();
    if (cmd.isNotEmpty) await _send(cmd, 'Settings queued');
  }

  Future<void> _remove() async {
    if (!await _confirm(
      'Remove from the app?',
      'This deletes its data from your account. The dispenser keeps dosing; it shows up again at its next check-in '
          'unless you also pair it to another account.',
      'Remove',
    )) {
      return;
    }
    try {
      await widget.cloud.removeDevice(widget.deviceId);
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) toast(context, e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _d;
    final t = Theme.of(context).textTheme;
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: GlassBar(
        title: Text(d?.name ?? 'Dispenser'),
        actions: [
          if (d != null) IconButton(icon: const Icon(Icons.tune), tooltip: 'Settings', onPressed: _settings),
          PopupMenuButton<String>(
            onSelected: (v) => v == 'remove' ? _remove() : null,
            itemBuilder: (_) => [const PopupMenuItem(value: 'remove', child: Text('Remove from app'))],
          ),
        ],
      ),
      body: d == null
          ? Center(child: _error != null ? Text(_error!) : const CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _refresh,
              child: ListView(
                padding: EdgeInsets.fromLTRB(16, MediaQuery.paddingOf(context).top + kToolbarHeight + 8, 16, 32),
                children: [
                  Row(
                    children: [
                      CircleAvatar(backgroundColor: statusColor(context, d), radius: 8),
                      const SizedBox(width: 8),
                      Text(statusLabel(d), style: t.titleLarge),
                      const Spacer(),
                      Text('seen ${ago(d.lastSeen)}', style: t.bodySmall),
                    ],
                  ),
                  if (d.status == 'Jam')
                    _Hint(
                      icon: Icons.build_outlined,
                      text: "The carousel didn't get back home. Check for a stuck tablet, then tap Refilled to re-home it.",
                    ),
                  if (!d.on)
                    const _Hint(
                      icon: Icons.power_settings_new,
                      text: 'Turned off. Short-press the front button to turn it back on. No doses drop while off.',
                    ),
                  if (d.overdue)
                    const _Hint(
                      icon: Icons.wifi_off,
                      text:
                          "It hasn't checked in for a while. Check the batteries and Wi-Fi, or hold its button 10 s to open Bluetooth.",
                    ),
                  const SizedBox(height: 16),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        children: [
                          Text('${d.left}', style: t.displayLarge?.copyWith(color: cs.primary)),
                          Text('of ${d.slots} tablets left', style: t.titleMedium),
                          const SizedBox(height: 12),
                          LinearProgressIndicator(
                            value: d.left / d.slots,
                            minHeight: 10,
                            borderRadius: BorderRadius.circular(5),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Card(
                    child: Column(
                      children: [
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
                          trailing: Text('every ${d.intervalDays} days'),
                        ),
                        ListTile(
                          leading: const Icon(Icons.battery_std),
                          title: const Text('Battery'),
                          trailing: Text('${d.batteryPct}%  (${d.batteryV.toStringAsFixed(2)} V)'),
                        ),
                        ListTile(
                          leading: const Icon(Icons.sync),
                          title: const Text('Next check-in'),
                          trailing: Text(d.nextCheckin == null ? '-' : dateTime(d.nextCheckin)),
                        ),
                      ],
                    ),
                  ),
                  if (d.cmd.isNotEmpty)
                    Card(
                      color: cs.secondaryContainer,
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Waiting for the dispenser', style: t.titleMedium),
                            const SizedBox(height: 4),
                            for (final k in d.cmd.keys)
                              Row(
                                children: [
                                  const Icon(Icons.schedule, size: 16),
                                  const SizedBox(width: 6),
                                  Expanded(child: Text(_cmdNames[k] ?? k)),
                                  TextButton(
                                    onPressed: () => widget.cloud.cancelCmd(d.id, k).then((_) => _refresh()),
                                    child: const Text('Cancel'),
                                  ),
                                ],
                              ),
                            const SizedBox(height: 4),
                            Text(
                              'It runs at the next check-in'
                              '${d.nextCheckin == null ? '' : ' (about ${dateTime(d.nextCheckin)})'}. '
                              'To do it now, hold the front button 10 s (light flickers): it syncs right away.',
                              style: t.bodySmall,
                            ),
                          ],
                        ),
                      ),
                    ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: Pressable(
                          feedbackOnly: true,
                          child: FilledButton.icon(
                            onPressed: _busy || !d.on ? null : _dropNow,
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
                            onPressed: _busy ? null : _refill,
                            icon: const Icon(Icons.inventory_2_outlined),
                            label: const Text('Refilled'),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 24),
                  Text('Firmware ${d.fw} · ${d.id}', style: t.bodySmall, textAlign: TextAlign.center),
                ],
              ),
            ),
    );
  }
}

class _Hint extends StatelessWidget {
  final IconData icon;
  final String text;
  const _Hint({required this.icon, required this.text});

  @override
  Widget build(BuildContext context) => Card(
    color: Theme.of(context).colorScheme.tertiaryContainer,
    margin: const EdgeInsets.only(top: 12),
    child: ListTile(leading: Icon(icon), title: Text(text)),
  );
}
