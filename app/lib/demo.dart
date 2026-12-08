// Demo data for screenshots: flutter run --dart-define=DEMO=true
import 'cloud.dart';

class DemoCloud extends Cloud {
  DemoCloud() {
    apiKey = 'demo';
    dbUrl = 'https://demo.firebaseio.com';
    uid = 'demo';
    email = 'you@example.com';
    refreshToken = 'demo';
  }

  @override
  Future<List<Device>> devices() async {
    final now = DateTime.now();
    int s(DateTime t) => t.millisecondsSinceEpoch ~/ 1000;
    return [
      Device(
        'disp-a1b2c3',
        {
          'name': 'Attic air handler',
          'left': 7,
          'slots': 9,
          'battery_v': 5.92,
          'status': 'OK',
          'on': true,
          'next_due': s(now.add(const Duration(days: 18, hours: 3))),
          'last_drop': s(now.subtract(const Duration(days: 12))),
          'interval_days': 30,
          'checkin_hours': 6,
          'fw': 'app-1.0.0',
          'last_seen': now.subtract(const Duration(hours: 2)).millisecondsSinceEpoch,
        },
        {'drop': 1},
      ),
      Device('disp-d4e5f6', {
        'name': 'Garage unit',
        'left': 2,
        'slots': 9,
        'battery_v': 4.95,
        'status': 'Low battery',
        'on': true,
        'next_due': s(now.add(const Duration(days: 4))),
        'last_drop': s(now.subtract(const Duration(days: 26))),
        'interval_days': 30,
        'checkin_hours': 6,
        'fw': 'app-1.0.0',
        'last_seen': now.subtract(const Duration(minutes: 40)).millisecondsSinceEpoch,
      }, {}),
    ];
  }

  @override
  Future<void> sendCmd(String deviceId, Map<String, dynamic> cmd) async {}
}
