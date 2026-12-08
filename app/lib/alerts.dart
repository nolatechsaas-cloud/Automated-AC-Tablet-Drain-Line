// Phone notifications. The dispenser only reports every few hours, so the app
// checks Firebase in the background about once an hour (Android WorkManager) and
// notifies when something changed: tablet dropped, low / empty, jam, low battery,
// or the dispenser stopped checking in.
import 'dart:convert';

import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:workmanager/workmanager.dart';

import 'cloud.dart';

const kTask = 'dispenser-check';
final _notes = FlutterLocalNotificationsPlugin();

@pragma('vm:entry-point')
void callbackDispatcher() {
  Workmanager().executeTask((task, input) async {
    try {
      await checkAndNotify();
    } catch (_) {}
    return true;
  });
}

Future<void> initAlerts() async {
  await _notes.initialize(
    settings: const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
  );
  await _notes
      .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
      ?.requestNotificationsPermission();
  await Workmanager().initialize(callbackDispatcher);
  await Workmanager().registerPeriodicTask(
    kTask,
    kTask,
    frequency: const Duration(hours: 1),
    constraints: Constraints(networkType: NetworkType.connected),
    existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
  );
}

Future<void> _show(int id, String title, String body) async {
  await _notes.initialize(
    settings: const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
  );
  await _notes.show(
    id: id,
    title: title,
    body: body,
    notificationDetails: const NotificationDetails(
      android: AndroidNotificationDetails(
        'dispenser',
        'Dispenser alerts',
        channelDescription: 'Tablets, battery and jam alerts',
        importance: Importance.high,
        priority: Priority.high,
      ),
    ),
  );
}

/// Compares each dispenser with what we saw last time and notifies on changes.
/// Also called when the app refreshes, so the baseline stays current.
Future<void> checkAndNotify({List<Device>? list}) async {
  final cloud = await Cloud.load();
  if (!cloud.configured || !cloud.signedIn) return;
  list ??= await cloud.devices();
  final p = await SharedPreferences.getInstance();
  for (final d in list) {
    if (!d.hasData) continue;
    final key = 'seen_${d.id}';
    final old = p.getString(key);
    final prev = old == null ? null : Map<String, dynamic>.from(jsonDecode(old));
    final now = {'left': d.left, 'status': d.status, 'last_drop': d.state['last_drop'] ?? 0, 'overdue': d.overdue};
    await p.setString(key, jsonEncode(now));
    if (prev == null) continue; // first look: just remember it
    final id = d.id.hashCode & 0xFFFF;
    if (now['last_drop'] != prev['last_drop'] && d.lastDrop != null) {
      await _show(id, '${d.name}: tablet dropped', '${d.left} of ${d.slots} left.');
    }
    if (d.status != prev['status']) {
      switch (d.status) {
        case 'Jam':
          await _show(id + 1, '${d.name}: jammed', "The carousel didn't get back home. Check for a stuck tablet.");
        case 'Empty':
          await _show(id + 2, '${d.name}: empty', 'Out of tablets. Refill it and tap Refilled.');
        case 'Low battery':
          await _show(
            id + 3,
            '${d.name}: low battery',
            'Battery ${d.batteryV.toStringAsFixed(2)} V. Change the AAs soon.',
          );
      }
    }
    if (d.left <= 2 && d.left > 0 && (prev['left'] as int? ?? 99) > 2) {
      await _show(id + 4, '${d.name}: ${d.left} tablets left', 'Time to buy or load more tablets.');
    }
    if (d.overdue && prev['overdue'] != true) {
      await _show(id + 5, "${d.name} hasn't checked in", 'Last seen ${d.lastSeen}. Check the batteries and Wi-Fi.');
    }
  }
}

/// Small helper for screens.
void toast(BuildContext context, String msg) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
