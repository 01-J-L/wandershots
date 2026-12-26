import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:shared_preferences/shared_preferences.dart';

import '../api/api_client.dart';
import '../notifications/alerts.dart';
import '../widgets/common.dart';
import 'booking_form_screen.dart' show kServices;

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    void go(Widget w) => Navigator.push(context, MaterialPageRoute(builder: (_) => w));
    final sup = api.isSuperAdmin;
    return ListView(children: [
      const SectionTitle('Bookings'),
      ListTile(
        leading: const Icon(Icons.event_seat_outlined),
        title: const Text('Booking capacity'),
        subtitle: const Text('Max AM/PM bookings per day, per service'),
        onTap: () => go(const CapacityScreen()),
      ),
      ListTile(
        leading: const Icon(Icons.sms_outlined),
        title: const Text('SMS reminder template'),
        onTap: () => go(const SmsTemplateScreen()),
      ),
      ListTile(
        leading: const Icon(Icons.calendar_today_outlined),
        title: const Text('Google Calendar'),
        onTap: () => go(const GoogleCalendarScreen()),
      ),
      const SectionTitle('Website'),
      const _MaintenanceTile(),
      ListTile(
        leading: const Icon(Icons.cleaning_services_outlined),
        title: const Text('Clean up expired galleries'),
        subtitle: const Text('Deletes client galleries older than 14 days from Google Drive'),
        onTap: () async {
          if (await confirm(context, 'Run cleanup now?',
              'Expired client galleries will be permanently deleted from Google Drive.',
              action: 'Run cleanup', destructive: true)) {
            if (context.mounted) {
              await guard(context, () => api.post('/system/cleanup-galleries'), success: 'Cleanup finished.');
            }
          }
        },
      ),
      if (sup) ...[
        const SectionTitle('Super admin'),
        ListTile(
          leading: const Icon(Icons.notifications_outlined),
          title: const Text('Notifications'),
          subtitle: const Text('Admin email, phone, reminder timing'),
          onTap: () => go(const NotificationsScreen()),
        ),
        ListTile(
          leading: const Icon(Icons.phone_android),
          title: const Text('SMS gateway (SMSGate)'),
          onTap: () => go(const SmsGateScreen()),
        ),
        ListTile(
          leading: const Icon(Icons.facebook),
          title: const Text('Facebook pages'),
          onTap: () => go(const FacebookScreen()),
        ),
      ],
      const SectionTitle('App'),
      ListTile(
        leading: const Icon(Icons.notifications_active_outlined),
        title: const Text('Phone alerts'),
        subtitle: const Text('Popup + vibration for new bookings and session reminders'),
        onTap: () => go(const PhoneAlertsScreen()),
      ),
      ListTile(leading: const Icon(Icons.dns_outlined), title: const Text('Server'), subtitle: Text(api.baseUrl)),
    ]);
  }
}

class _MaintenanceTile extends StatefulWidget {
  const _MaintenanceTile();

  @override
  State<_MaintenanceTile> createState() => _MaintenanceTileState();
}

class _MaintenanceTileState extends State<_MaintenanceTile> {
  bool? _on;

  @override
  void initState() {
    super.initState();
    api.get('/settings/maintenance').then((r) {
      if (mounted) setState(() => _on = r['enabled'] == true);
    }).catchError((_) {});
  }

  @override
  Widget build(BuildContext context) => SwitchListTile(
        secondary: const Icon(Icons.construction),
        title: const Text('Maintenance mode'),
        subtitle: Text(api.isSuperAdmin
            ? (_on == true ? 'Website is closed to the public' : 'Website is live')
            : 'Only a super admin can change this'),
        value: _on ?? false,
        onChanged: _on == null || !api.isSuperAdmin
            ? null
            : (v) async {
                if (v &&
                    !await confirm(context, 'Close the website?', 'Visitors will see the maintenance page.',
                        action: 'Turn on', destructive: true)) {
                  return;
                }
                if (!context.mounted) return;
                final r = await guard(context, () => api.put('/settings/maintenance', body: {'enabled': v}));
                if (r != null) setState(() => _on = r['enabled'] == true);
              },
      );
}

/// Simple "load a map of settings, edit fields, save" page.
class _SettingsForm extends StatefulWidget {
  const _SettingsForm({
    required this.title,
    required this.path,
    required this.fields,
    this.help,
    this.extra,
  });
  final String title;
  final String path;
  final List<(String key, String label, TextInputType? type, bool secret)> fields;
  final String? help;
  final Widget Function(BuildContext context, Map<String, TextEditingController> c)? extra;

  @override
  State<_SettingsForm> createState() => _SettingsFormState();
}

class _SettingsFormState extends State<_SettingsForm> {
  final _c = <String, TextEditingController>{};
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await api.get(widget.path);
      for (final f in widget.fields) {
        _c[f.$1] = TextEditingController(text: '${r[f.$1] ?? ''}');
      }
    } on ApiException catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(widget.title)),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : _error != null
                ? ErrorView(message: _error!, onRetry: _load)
                : ListView(padding: const EdgeInsets.all(16), children: [
                    if (widget.help != null) Padding(padding: const EdgeInsets.only(bottom: 16), child: Text(widget.help!)),
                    for (final f in widget.fields) ...[
                      _SecretField(controller: _c[f.$1]!, label: f.$2, type: f.$3, secret: f.$4),
                      const SizedBox(height: 12),
                    ],
                    const SizedBox(height: 8),
                    BusyButton(
                      label: 'Save',
                      onPressed: () => guard(context,
                          () => api.put(widget.path, body: {for (final e in _c.entries) e.key: e.value.text.trim()}),
                          success: 'Saved.'),
                    ),
                    if (widget.extra != null) widget.extra!(context, _c),
                  ]),
      );
}

class _SecretField extends StatefulWidget {
  const _SecretField({required this.controller, required this.label, this.type, this.secret = false});
  final TextEditingController controller;
  final String label;
  final TextInputType? type;
  final bool secret;

  @override
  State<_SecretField> createState() => _SecretFieldState();
}

class _SecretFieldState extends State<_SecretField> {
  late bool _hidden = widget.secret;

  @override
  Widget build(BuildContext context) => TextField(
        controller: widget.controller,
        keyboardType: widget.type,
        obscureText: _hidden,
        decoration: InputDecoration(
          labelText: widget.label,
          border: const OutlineInputBorder(),
          suffixIcon: widget.secret
              ? IconButton(
                  icon: Icon(_hidden ? Icons.visibility : Icons.visibility_off),
                  onPressed: () => setState(() => _hidden = !_hidden))
              : null,
        ),
      );
}

class NotificationsScreen extends StatelessWidget {
  const NotificationsScreen({super.key});

  @override
  Widget build(BuildContext context) => const _SettingsForm(
        title: 'Notifications',
        path: '/settings/notifications',
        help: 'New bookings and inquiries are sent to this email. Reminders go out this many hours before a session.',
        fields: [
          ('notification_email', 'Notification email', TextInputType.emailAddress, false),
          ('admin_phone', 'Admin phone (SMS alerts)', TextInputType.phone, false),
          ('reminder_hours', 'Reminder hours before session', TextInputType.number, false),
        ],
      );
}

class SmsGateScreen extends StatelessWidget {
  const SmsGateScreen({super.key});

  @override
  Widget build(BuildContext context) => _SettingsForm(
        title: 'SMS gateway',
        path: '/settings/smsgate',
        help: 'Credentials from the SMSGate app on your Android phone.',
        fields: const [
          ('smsgate_name', 'Name', null, false),
          ('smsgate_url', 'API URL', TextInputType.url, false),
          ('smsgate_username', 'Username', null, false),
          ('smsgate_password', 'Password', null, true),
        ],
        extra: (context, c) => Padding(
          padding: const EdgeInsets.only(top: 12),
          child: OutlinedButton.icon(
            icon: const Icon(Icons.send_to_mobile),
            label: const Text('Send a test SMS'),
            onPressed: () async {
              final phone = await promptText(context, 'Send test SMS',
                  label: 'Phone number', keyboard: TextInputType.phone);
              if (phone == null || phone.trim().isEmpty || !context.mounted) return;
              final r = await guard(context, () => api.post('/settings/smsgate/test', body: {'phone': phone.trim()}));
              if (r != null && context.mounted) toast(context, r['message'] ?? 'Sent.');
            },
          ),
        ),
      );
}

class SmsTemplateScreen extends StatefulWidget {
  const SmsTemplateScreen({super.key});

  @override
  State<SmsTemplateScreen> createState() => _SmsTemplateScreenState();
}

class _SmsTemplateScreenState extends State<SmsTemplateScreen> {
  final _c = TextEditingController();

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('SMS reminder template')),
        body: AsyncView<Map<String, dynamic>>(
          loader: () async {
            final r = await api.get('/settings/sms-template');
            _c.text = r['template'] ?? '';
            return r;
          },
          builder: (context, d, reload) => ListView(padding: const EdgeInsets.all(16), children: [
            TextField(
                controller: _c,
                maxLines: 10,
                decoration: const InputDecoration(border: OutlineInputBorder(), labelText: 'Message')),
            const SizedBox(height: 8),
            const Text('Tap to insert:'),
            Wrap(spacing: 6, children: [
              for (final p in List<String>.from(d['placeholders'] ?? []))
                ActionChip(
                  label: Text(p),
                  onPressed: () {
                    final sel = _c.selection;
                    final pos = sel.isValid ? sel.start : _c.text.length;
                    _c.text = _c.text.replaceRange(pos, sel.isValid ? sel.end : pos, p);
                    _c.selection = TextSelection.collapsed(offset: pos + p.length);
                  },
                ),
            ]),
            const SizedBox(height: 16),
            BusyButton(
                label: 'Save',
                onPressed: () =>
                    guard(context, () => api.put('/settings/sms-template', body: {'template': _c.text}), success: 'Template saved.')),
          ]),
        ),
      );
}

class CapacityScreen extends StatefulWidget {
  const CapacityScreen({super.key});

  @override
  State<CapacityScreen> createState() => _CapacityScreenState();
}

class _CapacityScreenState extends State<CapacityScreen> {
  final _am = TextEditingController();
  final _pm = TextEditingController();
  final _svc = <String, (TextEditingController, TextEditingController)>{};

  Future<Map<String, dynamic>> _load() async {
    final r = await api.get('/settings/capacity');
    _am.text = '${r['global_am_limit'] ?? ''}';
    _pm.text = '${r['global_pm_limit'] ?? ''}';
    for (final s in List<Map<String, dynamic>>.from(r['services'])) {
      _svc[s['service']] = (TextEditingController(text: s['am'] ?? ''), TextEditingController(text: s['pm'] ?? ''));
    }
    return r;
  }

  Widget _pair(String label, TextEditingController am, TextEditingController pm, {String hint = ''}) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Row(children: [
          Expanded(flex: 3, child: Text(label)),
          const SizedBox(width: 8),
          Expanded(
              flex: 2,
              child: TextField(
                  controller: am,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: 'AM', hintText: hint, border: const OutlineInputBorder(), isDense: true))),
          const SizedBox(width: 8),
          Expanded(
              flex: 2,
              child: TextField(
                  controller: pm,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: 'PM', hintText: hint, border: const OutlineInputBorder(), isDense: true))),
        ]),
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Booking capacity')),
        body: AsyncView<Map<String, dynamic>>(
          loader: _load,
          builder: (context, d, reload) => ListView(padding: const EdgeInsets.all(16), children: [
            const Text('How many bookings the website accepts per day, before noon (AM) and after (PM).'),
            const SectionTitle('Default for all services'),
            _pair('All services', _am, _pm),
            const SectionTitle('Per service (leave blank to use the default)'),
            for (final s in kServices)
              if (_svc[s] != null) _pair(s, _svc[s]!.$1, _svc[s]!.$2, hint: 'default'),
            const SizedBox(height: 12),
            BusyButton(
              label: 'Save',
              onPressed: () => guard(
                  context,
                  () => api.put('/settings/capacity', body: {
                        'global_am_limit': _am.text.trim(),
                        'global_pm_limit': _pm.text.trim(),
                        'services': [
                          for (final e in _svc.entries) {'service': e.key, 'am': e.value.$1.text.trim(), 'pm': e.value.$2.text.trim()},
                        ],
                      }),
                  success: 'Capacity saved.'),
            ),
          ]),
        ),
      );
}

class FacebookScreen extends StatefulWidget {
  const FacebookScreen({super.key});

  @override
  State<FacebookScreen> createState() => _FacebookScreenState();
}

class _FacebookScreenState extends State<FacebookScreen> {
  final _pages = <int, Map<String, TextEditingController>>{};

  Future<Map<String, dynamic>> _load() async {
    final r = await api.get('/settings/facebook');
    for (final p in List<Map<String, dynamic>>.from(r['pages'])) {
      _pages[p['index']] = {
        for (final k in ['name', 'page_id', 'access_token']) k: TextEditingController(text: p[k] ?? ''),
      };
    }
    return r;
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Facebook pages')),
        body: AsyncView<Map<String, dynamic>>(
          loader: _load,
          builder: (context, d, reload) => ListView(padding: const EdgeInsets.all(16), children: [
            const Text('Portfolio items can be posted to up to 3 Facebook pages. Use a long-lived Page access token.'),
            for (final e in _pages.entries) ...[
              SectionTitle('Page ${e.key}'),
              _SecretField(controller: e.value['name']!, label: 'Page name'),
              const SizedBox(height: 8),
              _SecretField(controller: e.value['page_id']!, label: 'Page ID', type: TextInputType.number),
              const SizedBox(height: 8),
              _SecretField(controller: e.value['access_token']!, label: 'Access token', secret: true),
            ],
            const SizedBox(height: 16),
            BusyButton(
              label: 'Save',
              onPressed: () => guard(
                  context,
                  () => api.put('/settings/facebook', body: {
                        'pages': [
                          for (final e in _pages.entries)
                            {'index': e.key, for (final f in e.value.entries) f.key: f.value.text.trim()},
                        ],
                      }),
                  success: 'Facebook settings saved.'),
            ),
          ]),
        ),
      );
}

class GoogleCalendarScreen extends StatelessWidget {
  const GoogleCalendarScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final view = GlobalKey<AsyncViewState<Map<String, dynamic>>>();
    return Scaffold(
      appBar: AppBar(title: const Text('Google Calendar')),
      body: AsyncView<Map<String, dynamic>>(
        key: view,
        loader: () async => Map<String, dynamic>.from((await api.get('/google-calendar/status'))['status']),
        builder: (context, s, reload) {
          final connected = s['connected'] == true;
          return ListView(padding: const EdgeInsets.all(16), children: [
            Card(
              child: ListTile(
                leading: Icon(connected ? Icons.check_circle : Icons.link_off,
                    color: connected ? (s['needs_reconnect'] == true ? Colors.orange : Colors.green) : Colors.grey),
                title: Text(connected ? (s['email'] ?? 'Connected') : 'Not connected'),
                subtitle: Text(connected
                    ? 'Last sync: ${prettyDateTime(s['last_sync_at'])}\n'
                        'Synced events: ${s['total'] ?? 0} · Failed: ${s['failed_count'] ?? 0}'
                        '${s['needs_reconnect'] == true ? '\nNeeds reconnect: ${s['last_error'] ?? ''}' : ''}'
                    : (s['configured'] == true
                        ? 'Confirmed bookings can be added to your Google Calendar automatically.'
                        : 'Google sign-in is not configured on the server.')),
                isThreeLine: connected,
              ),
            ),
            const SizedBox(height: 12),
            if (!connected || s['needs_reconnect'] == true)
              FilledButton.icon(
                icon: const Icon(Icons.open_in_browser),
                label: Text(connected ? 'Reconnect in browser' : 'Connect in browser'),
                onPressed: () => launchUrl(Uri.parse(s['connect_url']), mode: LaunchMode.externalApplication),
              ),
            if (!connected || s['needs_reconnect'] == true)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('Google sign-in happens on the website: log in to the admin page there, finish the Google '
                    'prompt, then come back and pull to refresh.'),
              ),
            if (connected) ...[
              FilledButton.tonalIcon(
                icon: const Icon(Icons.sync),
                label: const Text('Sync all confirmed bookings'),
                onPressed: () async {
                  final r = await guard(context, () => api.post('/google-calendar/sync'));
                  if (r != null && context.mounted) {
                    toast(context, '${r['queued']} booking(s) queued.');
                    reload();
                  }
                },
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                icon: const Icon(Icons.link_off),
                label: const Text('Disconnect'),
                onPressed: () async {
                  if (!await confirm(context, 'Disconnect Google Calendar?',
                      'New bookings will stop syncing. Existing events stay in Google Calendar.',
                      action: 'Disconnect', destructive: true)) {
                    return;
                  }
                  if (!context.mounted) return;
                  final r = await guard(context, () => api.post('/google-calendar/disconnect'), success: 'Disconnected.');
                  if (r != null) reload();
                },
              ),
            ],
          ]);
        },
      ),
    );
  }
}

/// This phone's alert settings (stored on the phone, not the website).
class PhoneAlertsScreen extends StatefulWidget {
  const PhoneAlertsScreen({super.key});

  @override
  State<PhoneAlertsScreen> createState() => _PhoneAlertsScreenState();
}

class _PhoneAlertsScreenState extends State<PhoneAlertsScreen> {
  bool? _bookings, _reminders;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) => setState(() {
          _bookings = p.getBool(Alerts.bookingsPrefKey) ?? true;
          _reminders = p.getBool(Alerts.remindersPrefKey) ?? true;
        }));
  }

  Future<void> _set(String key, bool v) async {
    final p = await SharedPreferences.getInstance();
    await p.setBool(key, v);
    setState(() => key == Alerts.bookingsPrefKey ? _bookings = v : _reminders = v);
    if (key == Alerts.remindersPrefKey) await Alerts.sync(); // add or clear scheduled reminders
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Phone alerts')),
      body: _bookings == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(children: [
              SwitchListTile(
                secondary: const Icon(Icons.event_available),
                title: const Text('New bookings'),
                subtitle: const Text('When a client books on the website'),
                value: _bookings!,
                onChanged: (v) => _set(Alerts.bookingsPrefKey, v),
              ),
              SwitchListTile(
                secondary: const Icon(Icons.alarm),
                title: const Text('Session reminders'),
                subtitle: const Text('1 day and 1 hour before each confirmed session'),
                value: _reminders!,
                onChanged: (v) => _set(Alerts.remindersPrefKey, v),
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.vibration),
                title: const Text('Send test alert'),
                subtitle: const Text('Shows a popup and vibrates for 2 seconds'),
                onTap: () async {
                  await Alerts.showTest();
                  if (context.mounted) toast(context, 'Test alert sent.');
                },
              ),
              ListTile(
                leading: _checking
                    ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.sync),
                title: const Text('Check for new bookings now'),
                onTap: _checking
                    ? null
                    : () async {
                        setState(() => _checking = true);
                        final n = await Alerts.sync();
                        if (!context.mounted) return;
                        setState(() => _checking = false);
                        toast(context, n == 0 ? 'No new bookings.' : '$n new booking${n == 1 ? '' : 's'}.');
                      },
              ),
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'Alerts come straight from your website. While the app is open it checks every minute; '
                  'when it is closed, Android checks about every 15 minutes, so a new booking can take up '
                  'to 15 minutes to show. Reminders are set on this phone and arrive on time. '
                  'If alerts stop, check that battery saver is not restricting this app.',
                ),
              ),
            ]),
    );
  }
}
