import 'package:flutter_test/flutter_test.dart';
import 'package:dispenser_app/cloud.dart';
import 'package:dispenser_app/format.dart';
import 'package:dispenser_app/local.dart';

void main() {
  test('device fields and battery percent', () {
    final d = Device('disp-abc123', {
      'name': 'Attic', 'left': 7, 'slots': 12, 'battery_v': 5.4, 'status': 'OK', 'on': true,
      'next_due': 1800000000, 'last_drop': 1790000000, 'checkin_hours': 6,
      'last_seen': DateTime.now().millisecondsSinceEpoch,
    }, {});
    expect(d.name, 'Attic');
    expect(d.left, 7);
    expect(d.batteryPct, 65);
    expect(Device("x", {"battery_v": 6.1}, {}).batteryPct, 100);
    expect(Device("x", {"battery_v": 4.0}, {}).batteryPct, 0);
    expect(d.overdue, false);
    expect(d.nextCheckin, isNotNull);
  });
  test('db url cleanup', () {
    expect(Cloud.cleanDbUrl(' x-default-rtdb.firebaseio.com/ '), 'https://x-default-rtdb.firebaseio.com');
  });
  test('ago', () {
    expect(ago(DateTime.now().subtract(const Duration(hours: 3))), '3 h ago');
  });
  test('bluetooth-only device from saved record', () {
    final d = LocalStore.toDevice('disp-abc123', {
      'remoteId': 'AA:BB', 'name': 'Attic', 'synced': DateTime.now().millisecondsSinceEpoch,
      'info': {'left': 5, 'slots': 9, 'mode': 'ble', 'on': true, 'interval_days': 30},
    });
    expect(d.local, true);
    expect(d.left, 5);
    expect(d.slots, 9);
    expect(d.overdue, false);
    expect(d.nextCheckin, isNull);
  });
}
