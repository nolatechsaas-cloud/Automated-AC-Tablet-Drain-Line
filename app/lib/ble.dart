// Bluetooth pairing with the dispenser (it advertises only while in pairing mode:
// short-press its front button, the LED blinks once a second for 5 minutes).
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

  Future<void> connect() async {
    // Personal, non-commercial use under the flutter_blue_plus licence.
    await device.connect(license: License.nonprofit, timeout: const Duration(seconds: 20));
    final services = await device.discoverServices();
    final svc = services.firstWhere((s) => s.uuid == kService,
        orElse: () => throw Exception('This is not a tablet dispenser.'));
    _cfg = svc.characteristics.firstWhere((c) => c.uuid == kConfig);
    _info = svc.characteristics.firstWhere((c) => c.uuid == kInfo);
    _sub = _info.onValueReceived.listen(_onInfo);
    device.cancelWhenDisconnected(_sub!);
    await _info.setNotifyValue(true);
    _onInfo(await _info.read());
  }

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

  Future<void> testDrop() => _send('drop');
  Future<void> refill(int n) => _send('refill=$n');
  Future<void> exitPairing() async {
    try {
      await _send('exit');
    } catch (_) {}
  }

  Future<void> disconnect() async {
    await _sub?.cancel();
    await device.disconnect();
    await _infoCtl.close();
  }
}
