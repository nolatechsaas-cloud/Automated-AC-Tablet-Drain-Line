// Bluetooth pairing with the dispenser (it advertises only while in pairing mode:
// hold its front button 5 s until the light goes solid, then it blinks once a second for 10 minutes).
// UUIDs and the text protocol must match the firmware (tablet_dispenser_app.ino).
import 'dart:async';
import 'dart:convert';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

final Guid kService = Guid('6e1a0001-7d3c-4f5b-9a20-d15c0ffee001');
final Guid kConfig = Guid('6e1a0002-7d3c-4f5b-9a20-d15c0ffee001');
final Guid kInfo = Guid('6e1a0003-7d3c-4f5b-9a20-d15c0ffee001');

class DispenserLink {
  final BluetoothDevice device;
  late BluetoothCharacteristic _cfg;
  late BluetoothCharacteristic _info;
  StreamSubscription<List<int>>? _sub;
  final _infoCtl = StreamController<Map<String, dynamic>>.broadcast();
  Map<String, dynamic> info = {};

  DispenserLink(this.device);

  Stream<Map<String, dynamic>> get infoStream => _infoCtl.stream;

  /// Connects, retrying: Android often fails the first BLE connection (GATT error 133).
  Future<void> connect({int attempts = 3}) async {
    Object? last;
    for (var i = 0; i < attempts; i++) {
      try {
        await _connectOnce();
        return;
      } catch (e) {
        last = e;
        try {
          await device.disconnect();
        } catch (_) {}
        if (e.toString().contains('not a tablet dispenser')) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 800 + 700 * i));
      }
    }
    throw Exception('Could not connect after $attempts tries ($last)');
  }

  Timer? _poll;

  Future<void> _connectOnce() async {
    // Personal, non-commercial use under the flutter_blue_plus licence.
    await device.connect(license: License.nonprofit, timeout: const Duration(seconds: 15));
    final services = await device.discoverServices();
    final svc = services.firstWhere(
      (s) => s.uuid == kService,
      orElse: () => throw Exception('This is not a tablet dispenser.'),
    );
    _cfg = svc.characteristics.firstWhere((c) => c.uuid == kConfig);
    _info = svc.characteristics.firstWhere((c) => c.uuid == kInfo);
    _sub = _info.onValueReceived.listen(_onInfo);
    device.cancelWhenDisconnected(_sub!);
    try {
      await _info.setNotifyValue(true);
    } catch (_) {
      // no notifications: read the status every 2 s instead
      _poll?.cancel();
      _poll = Timer.periodic(const Duration(seconds: 2), (_) async {
        try {
          if (device.isConnected) _onInfo(await _info.read());
        } catch (_) {}
      });
    }
    _onInfo(await _info.read());
  }

  /// Is this scan result one of our dispensers? Matches the service or the "Dispenser-" name.
  static bool isDispenser(ScanResult r) =>
      r.advertisementData.serviceUuids.contains(kService) ||
      r.device.platformName.startsWith('Dispenser-') ||
      r.advertisementData.advName.startsWith('Dispenser-');

  static String nameOf(ScanResult r) => r.advertisementData.advName.isNotEmpty
      ? r.advertisementData.advName
      : (r.device.platformName.isNotEmpty ? r.device.platformName : r.device.remoteId.str);

  /// Scan without a filter (some phones drop filtered results) and no Location requirement.
  static Future<void> scan({Duration timeout = const Duration(seconds: 20)}) => FlutterBluePlus.startScan(
    timeout: timeout,
    continuousUpdates: true,
    androidCheckLocationServices: false,
    androidScanMode: AndroidScanMode.lowLatency,
  );

  void _onInfo(List<int> v) {
    try {
      info = Map<String, dynamic>.from(jsonDecode(utf8.decode(v)));
      _infoCtl.add(info);
    } catch (_) {}
  }

  Future<void> _send(String line) => _cfg.write(utf8.encode(line), withoutResponse: false);

  /// Sends `key=value`, split into `key+=more` pieces so each write stays small.
  Future<void> _sendField(String key, String value) async {
    const chunk = 150;
    if (value.isEmpty) {
      await _send('$key=');
      return;
    }
    for (var i = 0; i < value.length; i += chunk) {
      final part = value.substring(i, i + chunk > value.length ? value.length : i + chunk);
      await _send(i == 0 ? '$key=$part' : '$key+=$part');
    }
  }

  /// Sends Wi-Fi and account details, then waits for the dispenser's own test.
  /// Returns "ok", "wifi_failed", "account_failed", "database_failed" or "timeout".
  Future<String> configure({
    required String ssid,
    required String pass,
    required String name,
    required String apiKey,
    required String dbUrl,
    required String uid,
    required String refreshToken,
  }) async {
    await useCloudMode();
    await _sendField('ssid', ssid);
    await _sendField('pass', pass);
    await _sendField('name', name);
    await _sendField('key', apiKey);
    await _sendField('db', dbUrl);
    await _sendField('uid', uid);
    await _sendField('tok', refreshToken);
    final done = infoStream
        .map((i) => (i['result'] ?? '').toString())
        .firstWhere((r) => r.isNotEmpty && r != 'testing')
        .timeout(const Duration(seconds: 60), onTimeout: () => 'timeout');
    await _send('save');
    return done;
  }

  /// Bluetooth-only setup: no Wi-Fi or account; the phone sets the clock.
  /// Returns "ok", "no_time" or "timeout".
  Future<String> configureBluetoothOnly({required String name}) async {
    await _sendField('name', name);
    await _send('mode=ble');
    await setTime();
    final done = infoStream
        .map((i) => (i['result'] ?? '').toString())
        .firstWhere((r) => r.isNotEmpty && r != 'testing')
        .timeout(const Duration(seconds: 15), onTimeout: () => 'timeout');
    await _send('save');
    return done;
  }

  /// Phone clock -> dispenser (unix seconds, UTC).
  Future<void> setTime() => _send('time=${DateTime.now().millisecondsSinceEpoch ~/ 1000}');

  /// Drop one now; the dose count restarts from this drop.
  Future<void> drop() => _send('drop');

  /// Drop one to test the motor; the dose schedule stays as it was.
  Future<void> testDrop() => _send('testdrop');
  Future<void> refill(int n) => _send('refill=$n');
  Future<void> setInterval(int days) => _send('interval=$days');
  /// Test mode: one drop every [minutes] (2-1440); 0 turns it off. Needs firmware 1.7.0+.
  Future<void> setTestMinutes(int minutes) => _send('testmin=$minutes');
  /// Months with no drops: bit 0 = January. Needs firmware 1.8.0+.
  Future<void> setSkipMonths(int mask) => _send('skipmonths=$mask');
  Future<void> rename(String name) => _sendField('name', name);
  Future<void> requestStatus() => _send('status');

  /// Wi-Fi mode setup sends mode=cloud first so a Bluetooth-only dispenser switches over.
  Future<void> useCloudMode() => _send('mode=cloud');
  Future<void> exitPairing() async {
    try {
      await _send('exit');
    } catch (_) {}
  }

  Future<void> disconnect() async {
    _poll?.cancel();
    await _sub?.cancel();
    await device.disconnect();
    await _infoCtl.close();
  }
}
