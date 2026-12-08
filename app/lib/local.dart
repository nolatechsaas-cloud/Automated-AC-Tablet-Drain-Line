// Bluetooth-only dispensers: remembered on this phone (no account, no cloud).
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'cloud.dart';

class LocalStore {
  static const _key = 'ble_devices';

  static Future<Map<String, Map<String, dynamic>>> _all() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(_key);
    if (raw == null) return {};
    final j = jsonDecode(raw) as Map<String, dynamic>;
    return j.map((k, v) => MapEntry(k, Map<String, dynamic>.from(v)));
  }

  static Future<void> _save(Map<String, Map<String, dynamic>> all) async {
    final p = await SharedPreferences.getInstance();
    await p.setString(_key, jsonEncode(all));
  }

  static Future<List<Device>> devices() async {
    final all = await _all();
    final list = all.entries.map((e) => toDevice(e.key, e.value)).toList();
    list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  static Device toDevice(String id, Map<String, dynamic> rec) {
    final info = Map<String, dynamic>.from(rec['info'] ?? {});
    info['last_seen'] = rec['synced'] ?? 0;
    info['name'] ??= rec['name'];
    return Device(id, info, const {}, local: true, remoteId: (rec['remoteId'] ?? '').toString());
  }

  /// Remember a dispenser, or update what it last reported.
  static Future<void> put(String id, String remoteId, Map<String, dynamic> info) async {
    final all = await _all();
    all[id] = {
      'remoteId': remoteId,
      'name': info['name'] ?? all[id]?['name'] ?? id,
      'info': info,
      'synced': DateTime.now().millisecondsSinceEpoch,
    };
    await _save(all);
  }

  static Future<void> remove(String id) async {
    final all = await _all();
    all.remove(id);
    await _save(all);
  }

  static Future<bool> isEmpty() async => (await _all()).isEmpty;
}
