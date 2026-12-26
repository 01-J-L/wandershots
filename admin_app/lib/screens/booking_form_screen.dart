import 'package:flutter/material.dart';

import '../api/api_client.dart';
import '../widgets/common.dart';

const kServices = ['On-site Studio Booth', 'Photobooth', 'Photoman', 'Events Photography', 'Studio Photoshoot'];

/// Add a manual record (no client emails) or edit an existing booking.
class BookingFormScreen extends StatefulWidget {
  const BookingFormScreen({super.key, this.booking});
  final Map<String, dynamic>? booking;

  @override
  State<BookingFormScreen> createState() => _BookingFormScreenState();
}

class _BookingFormScreenState extends State<BookingFormScreen> {
  final _form = GlobalKey<FormState>();
  static const _fields = [
    ('customer_name', 'Customer name', true),
    ('customer_email', 'Email', false),
    ('customer_phone', 'Phone', false),
    ('package_selected', 'Package (e.g. Gold - ₱15,000)', false),
    ('location', 'Location', false),
    ('map_url', 'Google Maps link', false),
    ('notes', 'Notes', false),
  ];
  late final Map<String, TextEditingController> _c = {
    for (final f in _fields) f.$1: TextEditingController(text: widget.booking?[f.$1]?.toString() ?? ''),
  };
  late String? _service = widget.booking?['service_type'];
  late DateTime? _date = DateTime.tryParse(widget.booking?['date'] ?? '');
  late TimeOfDay? _time = _parseTime(widget.booking?['time']);
  String _status = 'scheduled';

  bool get _editing => widget.booking != null;

  static TimeOfDay? _parseTime(String? t) {
    if (t == null) return null;
    final m = RegExp(r'^(\d{1,2}):(\d{2})').firstMatch(t);
    if (m == null) return null;
    return TimeOfDay(hour: int.parse(m.group(1)!), minute: int.parse(m.group(2)!));
  }

  String? get _timeStr {
    final t = _time;
    if (t == null) return widget.booking?['time'] as String?;
    return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }

  Future<void> _save() async {
    if (!_form.currentState!.validate()) return;
    if (_date == null) {
      toast(context, 'Pick a date.', error: true);
      return;
    }
    final body = {
      for (final e in _c.entries) e.key: e.value.text.trim(),
      'service_type': _service,
      'date': ymd(_date!),
      'time': _timeStr,
      if (!_editing) 'status': _status,
    };
    final r = await guard(context,
        () => _editing ? api.patch('/bookings/${widget.booking!['id']}', body: body) : api.post('/bookings', body: body),
        success: _editing ? 'Booking updated.' : 'Booking added.');
    if (r != null && mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final services = {...kServices, ?_service}.toList();
    return Scaffold(
      appBar: AppBar(title: Text(_editing ? 'Edit booking' : 'Add record')),
      body: Form(
        key: _form,
        child: ListView(padding: const EdgeInsets.all(16), children: [
          for (final f in _fields.take(3)) ...[
            TextFormField(
              controller: _c[f.$1],
              keyboardType: f.$1 == 'customer_email'
                  ? TextInputType.emailAddress
                  : f.$1 == 'customer_phone'
                      ? TextInputType.phone
                      : null,
              decoration: InputDecoration(labelText: f.$2, border: const OutlineInputBorder()),
              validator: f.$3 ? (v) => (v == null || v.trim().isEmpty) ? 'Required' : null : null,
            ),
            const SizedBox(height: 12),
          ],
          DropdownButtonFormField<String>(
            initialValue: _service,
            decoration: const InputDecoration(labelText: 'Service', border: OutlineInputBorder()),
            items: [for (final s in services) DropdownMenuItem(value: s, child: Text(s))],
            onChanged: (v) => setState(() => _service = v),
          ),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.event),
                label: Text(_date == null ? 'Pick date' : prettyDate(ymd(_date!))),
                onPressed: () async {
                  final d = await showDatePicker(
                    context: context,
                    initialDate: _date ?? DateTime.now(),
                    firstDate: DateTime(2018),
                    lastDate: DateTime(2100),
                  );
                  if (d != null) setState(() => _date = d);
                },
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.schedule),
                label: Text(_timeStr ?? 'Pick time'),
                onPressed: () async {
                  final t = await showTimePicker(context: context, initialTime: _time ?? const TimeOfDay(hour: 9, minute: 0));
                  if (t != null) setState(() => _time = t);
                },
              ),
            ),
          ]),
          const SizedBox(height: 12),
          for (final f in _fields.skip(3)) ...[
            TextFormField(
              controller: _c[f.$1],
              maxLines: f.$1 == 'notes' ? 4 : 1,
              decoration: InputDecoration(labelText: f.$2, border: const OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
          ],
          if (!_editing)
            DropdownButtonFormField<String>(
              initialValue: _status,
              decoration: const InputDecoration(labelText: 'Status', border: OutlineInputBorder()),
              items: const [
                DropdownMenuItem(value: 'scheduled', child: Text('Scheduled')),
                DropdownMenuItem(value: 'pending', child: Text('Pending')),
                DropdownMenuItem(value: 'finished', child: Text('Finished')),
              ],
              onChanged: (v) => setState(() => _status = v ?? 'scheduled'),
            ),
          if (!_editing)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text('Manual records do not send emails to the client.'),
            ),
          const SizedBox(height: 20),
          BusyButton(label: _editing ? 'Save changes' : 'Add booking', onPressed: _save),
        ]),
      ),
    );
  }
}
