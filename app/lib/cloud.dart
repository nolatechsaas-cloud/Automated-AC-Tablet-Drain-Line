// Talks to your own Firebase project over plain REST (no Firebase SDK, so the
// same app works with any project: you type the API key and database URL once).
//
// Database layout (the dispenser writes `state`, the app writes `cmd`):
//   /users/<uid>/devices/<deviceId>/state  {left, slots, battery_v, status, ...}
//   /users/<uid>/devices/<deviceId>/cmd    {drop, refill, interval_days, checkin_hours, name}
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

class CloudError implements Exception {
  final String message;
  CloudError(this.message);
  @override
  String toString() => message;
}

class Device {
  final String id;
  final Map<String, dynamic> state;
  final Map<String, dynamic> cmd;

  /// Bluetooth-only dispenser: kept on this phone, [state] is what it said at the last connection.
  final bool local;
  final String remoteId;
  Device(this.id, this.state, this.cmd, {this.local = false, this.remoteId = ''});

  String get name => (state['name'] ?? id).toString();
  int get left => (state['left'] as num?)?.toInt() ?? 0;
  int get slots => (state['slots'] as num?)?.toInt() ?? 9;
  double get batteryV => (state['battery_v'] as num?)?.toDouble() ?? 0;
  String get status => (state['status'] ?? 'Unknown').toString();
  bool get on => state['on'] != false;
  int get intervalDays => (state['interval_days'] as num?)?.toInt() ?? 30;
  /// >0 = test mode on the dispenser: one drop every this many minutes.
  int get testMinutes => (state['test_minutes'] as num?)?.toInt() ?? 0;
  /// Months with no drops: bit 0 = January ... bit 11 = December.
  int get skipMonths => (state['skip_months'] as num?)?.toInt() ?? 0;
  static const monthNames = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  String get skipText {
    final m = [for (var i = 0; i < 12; i++) if (skipMonths & (1 << i) != 0) monthNames[i]];
    return m.isEmpty ? 'None' : m.join(', ');
  }
  String get intervalText => testMinutes > 0 ? 'every $testMinutes min (test)' : 'every $intervalDays days';
  int get checkinHours => (state['checkin_hours'] as num?)?.toInt() ?? 6;
  String get fw => (state['fw'] ?? '').toString();

  /// 4 x AA alkaline, read while the dispenser is awake (radio on, so a little under the no-load voltage).
  /// Fresh cells read about 6.0-6.2 V there, so 6.0 V and up is 100%. Alkaline voltage drops fast at first
  /// and then flattens, so this follows a discharge curve instead of a straight line.
  /// The dispenser reports "Low battery" below 5.0 V, which is 20% here.
  static const _curve = <List<double>>[
    [6.0, 100], [5.8, 90], [5.6, 80], [5.4, 65], [5.2, 45], [5.0, 20], [4.8, 10], [4.4, 0],
  ];
  /// Board rev 2 on USB power: battery % means nothing then.
  bool get onUsb => state['usb'] == true;
  String get batteryText => onUsb ? 'USB power' : '$batteryPct%';
  String get batteryDetail => onUsb ? 'USB power' : '$batteryPct%  (${batteryV.toStringAsFixed(2)} V)';
  int get batteryPct {
    final v = batteryV;
    if (v >= _curve.first[0]) return 100;
    for (var i = 1; i < _curve.length; i++) {
      final hi = _curve[i - 1], lo = _curve[i];
      if (v >= lo[0]) return (lo[1] + (v - lo[0]) / (hi[0] - lo[0]) * (hi[1] - lo[1])).round();
    }
    return 0;
  }

  static DateTime? _unix(dynamic v) {
    final n = (v as num?)?.toInt() ?? 0;
    return n > 1767225600 ? DateTime.fromMillisecondsSinceEpoch(n * 1000) : null;
  }

  DateTime? get nextDue => _unix(state['next_due']);
  DateTime? get lastDrop => _unix(state['last_drop']);
  DateTime? get lastSeen {
    final n = (state['last_seen'] as num?)?.toInt() ?? 0;
    return n > 0 ? DateTime.fromMillisecondsSinceEpoch(n) : null;
  }

  /// When the dispenser should next check in by itself.
  DateTime? get nextCheckin {
    final s = lastSeen;
    if (s == null || !on || local) return null;
    final byTimer = s.add(Duration(hours: checkinHours));
    final due = nextDue;
    return (due != null && due.isAfter(s) && due.isBefore(byTimer)) ? due : byTimer;
  }

  bool get overdue {
    final s = lastSeen;
    if (s == null || !on || local) return false;
    return DateTime.now().difference(s) > Duration(hours: checkinHours * 2 + 1);
  }

  bool get hasData => state.isNotEmpty;
}

class Cloud {
  String apiKey = '';
  String dbUrl = '';
  String uid = '';
  String email = '';
  String refreshToken = '';
  String _idToken = '';
  DateTime _idExpires = DateTime.fromMillisecondsSinceEpoch(0);

  bool get configured => apiKey.isNotEmpty && dbUrl.isNotEmpty;
  bool get signedIn => uid.isNotEmpty && refreshToken.isNotEmpty;

  static Future<Cloud> load() async {
    final p = await SharedPreferences.getInstance();
    return Cloud()
      ..apiKey = p.getString('apiKey') ?? ''
      ..dbUrl = p.getString('dbUrl') ?? ''
      ..uid = p.getString('uid') ?? ''
      ..email = p.getString('email') ?? ''
      ..refreshToken = p.getString('refreshToken') ?? '';
  }

  Future<void> save() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('apiKey', apiKey);
    await p.setString('dbUrl', dbUrl);
    await p.setString('uid', uid);
    await p.setString('email', email);
    await p.setString('refreshToken', refreshToken);
  }

  static String cleanDbUrl(String s) {
    var u = s.trim();
    if (u.isNotEmpty && !u.startsWith('http')) u = 'https://$u';
    while (u.endsWith('/')) {
      u = u.substring(0, u.length - 1);
    }
    return u;
  }

  static String _friendly(String code) {
    if (code.startsWith('EMAIL_EXISTS')) return 'That email already has an account. Use Sign in.';
    if (code.startsWith('INVALID_LOGIN_CREDENTIALS') ||
        code.startsWith('INVALID_PASSWORD') ||
        code.startsWith('EMAIL_NOT_FOUND')) {
      return 'Wrong email or password.';
    }
    if (code.startsWith('WEAK_PASSWORD')) return 'Password must be at least 6 characters.';
    if (code.startsWith('INVALID_EMAIL')) return 'That email address is not valid.';
    if (code.startsWith('OPERATION_NOT_ALLOWED')) {
      return 'Email/Password sign-in is not turned on in your Firebase project (Authentication > Sign-in method).';
    }
    if (code.contains('API key not valid') || code.startsWith('API_KEY_INVALID')) {
      return 'The Firebase API key is wrong. Check it in Settings.';
    }
    if (code.startsWith('TOKEN_EXPIRED') ||
        code.startsWith('USER_NOT_FOUND') ||
        code.startsWith('INVALID_REFRESH_TOKEN')) {
      return 'Your sign-in expired. Sign in again.';
    }
    return code;
  }

  Never _fail(http.Response r) {
    String msg = 'Error ${r.statusCode}';
    try {
      final j = jsonDecode(r.body);
      final e = j['error'];
      if (e is Map && e['message'] != null) msg = e['message'].toString();
      if (e is String) msg = e;
    } catch (_) {}
    if (r.statusCode == 401 && msg.toLowerCase().contains('permission')) {
      msg = 'Permission denied. Check the database rules (see the setup guide).';
    }
    throw CloudError(_friendly(msg));
  }

  Future<void> signIn(String email, String password, {bool create = false}) async {
    final op = create ? 'signUp' : 'signInWithPassword';
    final r = await http.post(
      Uri.parse('https://identitytoolkit.googleapis.com/v1/accounts:$op?key=$apiKey'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'email': email.trim(), 'password': password, 'returnSecureToken': true}),
    );
    if (r.statusCode != 200) _fail(r);
    final j = jsonDecode(r.body);
    uid = j['localId'];
    this.email = email.trim();
    refreshToken = j['refreshToken'];
    _idToken = j['idToken'];
    _idExpires = DateTime.now().add(Duration(seconds: int.parse(j['expiresIn'].toString()) - 120));
    await save();
  }

  Future<void> signOut() async {
    uid = '';
    refreshToken = '';
    _idToken = '';
    await save();
  }

  Future<String> token() async {
    if (_idToken.isNotEmpty && DateTime.now().isBefore(_idExpires)) return _idToken;
    final r = await http.post(
      Uri.parse('https://securetoken.googleapis.com/v1/token?key=$apiKey'),
      headers: {'Content-Type': 'application/x-www-form-urlencoded'},
      body: {'grant_type': 'refresh_token', 'refresh_token': refreshToken},
    );
    if (r.statusCode != 200) _fail(r);
    final j = jsonDecode(r.body);
    _idToken = j['id_token'];
    final rt = j['refresh_token']?.toString() ?? '';
    if (rt.isNotEmpty && rt != refreshToken) {
      refreshToken = rt;
      await save();
    }
    _idExpires = DateTime.now().add(Duration(seconds: int.parse(j['expires_in'].toString()) - 120));
    return _idToken;
  }

  Future<Uri> _url(String path) async =>
      Uri.parse('$dbUrl/users/$uid/devices$path.json?auth=${Uri.encodeQueryComponent(await token())}');

  Future<List<Device>> devices() async {
    final r = await http.get(await _url(''));
    if (r.statusCode != 200) _fail(r);
    final j = jsonDecode(r.body);
    if (j is! Map) return [];
    final list = <Device>[];
    j.forEach((k, v) {
      final m = v is Map ? v : {};
      list.add(
        Device(
          k.toString(),
          Map<String, dynamic>.from(m['state'] is Map ? m['state'] : {}),
          Map<String, dynamic>.from(m['cmd'] is Map ? m['cmd'] : {}),
        ),
      );
    });
    list.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return list;
  }

  /// Queue a command; the dispenser runs it at its next check-in.
  Future<void> sendCmd(String deviceId, Map<String, dynamic> cmd) async {
    final r = await http.patch(await _url('/$deviceId/cmd'), body: jsonEncode(cmd));
    if (r.statusCode != 200) _fail(r);
  }

  Future<void> cancelCmd(String deviceId, String key) async {
    final r = await http.delete(await _url('/$deviceId/cmd/$key'));
    if (r.statusCode != 200) _fail(r);
  }

  Future<void> removeDevice(String deviceId) async {
    final r = await http.delete(await _url('/$deviceId'));
    if (r.statusCode != 200) _fail(r);
  }
}
