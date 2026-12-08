// First run: your Firebase project's Web API key + database URL, then sign in.
import 'package:material_ui/material_ui.dart';

import '../cloud.dart';
import '../ui.dart';

class SetupScreen extends StatefulWidget {
  final Cloud cloud;
  final VoidCallback onDone;
  final VoidCallback? onBluetoothOnly;
  const SetupScreen({super.key, required this.cloud, required this.onDone, this.onBluetoothOnly});

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  late final _key = TextEditingController(text: widget.cloud.apiKey);
  late final _db = TextEditingController(text: widget.cloud.dbUrl);
  late final _email = TextEditingController(text: widget.cloud.email);
  final _pw = TextEditingController();
  bool _busy = false;
  bool _hidePw = true;
  String? _error;

  Future<void> _go({required bool create}) async {
    final c = widget.cloud;
    c.apiKey = _key.text.trim();
    c.dbUrl = Cloud.cleanDbUrl(_db.text);
    if (c.apiKey.isEmpty || c.dbUrl.isEmpty) {
      setState(() => _error = 'Fill in the API key and database URL from your Firebase project.');
      return;
    }
    if (!c.dbUrl.contains('firebasedatabase.app') && !c.dbUrl.contains('firebaseio.com')) {
      setState(() => _error = 'The database URL should end in firebasedatabase.app or firebaseio.com.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await c.signIn(_email.text, _pw.text, create: create);
      await c.devices(); // proves the database URL and rules work
      widget.onDone();
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Set up')),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Icon(Icons.water_drop_outlined, size: 56, color: Theme.of(context).colorScheme.primary),
          const SizedBox(height: 8),
          Text('Tablet Dispenser', style: t.headlineSmall, textAlign: TextAlign.center),
          const SizedBox(height: 4),
          Text(
            'Your dispensers report to your own free Firebase project. '
            'The setup guide shows where to find these two values.',
            style: t.bodyMedium,
            textAlign: TextAlign.center,
          ),
          if (widget.onBluetoothOnly != null) ...[
            const SizedBox(height: 16),
            Card(
              child: ListTile(
                leading: const Icon(Icons.bluetooth),
                title: const Text('Bluetooth only (no account)'),
                subtitle: const Text(
                  'Control it with your phone when you are near it. No Wi-Fi, no alerts while away.',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: widget.onBluetoothOnly,
              ),
            ),
            const SizedBox(height: 8),
            Text('Or use Wi-Fi + alerts from anywhere, with your own free Firebase account:', style: t.bodyMedium),
          ],
          const SizedBox(height: 20),
          Text('1. Firebase project', style: t.titleMedium),
          const SizedBox(height: 8),
          TextField(
            controller: _key,
            decoration: const InputDecoration(
              labelText: 'Web API key',
              hintText: 'AIza...',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _db,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'Realtime Database URL',
              hintText: 'https://your-project-default-rtdb.firebaseio.com',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 24),
          Text('2. Your account', style: t.titleMedium),
          const SizedBox(height: 8),
          TextField(
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            decoration: const InputDecoration(labelText: 'Email', border: OutlineInputBorder()),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _pw,
            obscureText: _hidePw,
            decoration: InputDecoration(
              labelText: 'Password (6+ characters)',
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                icon: Icon(_hidePw ? Icons.visibility : Icons.visibility_off),
                onPressed: () => setState(() => _hidePw = !_hidePw),
              ),
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ],
          const SizedBox(height: 20),
          Pressable(
            feedbackOnly: true,
            child: FilledButton(
              onPressed: _busy ? null : () => _go(create: false),
              child: _busy
                  ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('Sign in'),
            ),
          ),
          const SizedBox(height: 8),
          Pressable(
            feedbackOnly: true,
            child: OutlinedButton(
              onPressed: _busy ? null : () => _go(create: true),
              child: const Text('Create account (first time)'),
            ),
          ),
        ],
      ),
    );
  }
}
