import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../api/api_client.dart';
import '../widgets/common.dart';
import 'booking_detail_screen.dart';

/// Month view: bookings per day + blocked dates, with blocking/unblocking.
class CalendarScreen extends StatefulWidget {
  const CalendarScreen({super.key});

  @override
  State<CalendarScreen> createState() => _CalendarScreenState();
}

class _CalendarScreenState extends State<CalendarScreen> {
  DateTime _month = DateTime(DateTime.now().year, DateTime.now().month);
  DateTime _selected = DateTime.now();
  Map<String, List<Map<String, dynamic>>> _byDay = {};
  Map<String, Map<String, dynamic>> _blocked = {};
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final start = DateTime(_month.year, _month.month, 1);
      final end = DateTime(_month.year, _month.month + 1, 0);
      final r = await api.get('/calendar', query: {'start': ymd(start), 'end': ymd(end)});
      final byDay = <String, List<Map<String, dynamic>>>{};
      for (final b in List<Map<String, dynamic>>.from(r['bookings'])) {
        final d = (b['date'] as String? ?? '');
        if (d.length >= 10) byDay.putIfAbsent(d.substring(0, 10), () => []).add(b);
      }
      setState(() {
        _byDay = byDay;
        _blocked = {
          for (final b in List<Map<String, dynamic>>.from(r['blocked_dates'])) b['date'] as String: b,
        };
      });
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _shift(int months) {
    setState(() => _month = DateTime(_month.year, _month.month + months));
    _load();
  }

  Future<void> _blockRange() async {
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime.now().subtract(const Duration(days: 365)),
      lastDate: DateTime(2100),
      initialDateRange: DateTimeRange(start: _selected, end: _selected),
    );
    if (range == null || !mounted) return;
    final reason = await promptText(context, 'Block dates', label: 'Reason', initial: 'Admin Blocked');
    if (reason == null || !mounted) return;
    final r = await guard(
        context,
        () => api.post('/blocked-dates',
            body: {'start_date': ymd(range.start), 'end_date': ymd(range.end), 'reason': reason}));
    if (r != null && mounted) {
      toast(context, 'Blocked ${r['added']} new day(s).');
      _load();
    }
  }

  Future<void> _unblock(Map<String, dynamic> block) async {
    final r = await guard(context, () => api.delete('/blocked-dates/${block['id']}'), success: 'Date unblocked.');
    if (r != null) _load();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final first = DateTime(_month.year, _month.month, 1);
    final daysInMonth = DateTime(_month.year, _month.month + 1, 0).day;
    final leading = first.weekday % 7; // Sunday first
    final selKey = ymd(_selected);
    final dayBookings = _byDay[selKey] ?? [];
    final dayBlock = _blocked[selKey];

    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _blockRange,
        icon: const Icon(Icons.block),
        label: const Text('Block dates'),
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(padding: const EdgeInsets.only(bottom: 88), children: [
          Row(children: [
            IconButton(icon: const Icon(Icons.chevron_left), onPressed: () => _shift(-1)),
            Expanded(
              child: Text(DateFormat('MMMM y').format(_month),
                  textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleMedium),
            ),
            IconButton(icon: const Icon(Icons.chevron_right), onPressed: () => _shift(1)),
          ]),
          if (_loading) const LinearProgressIndicator(),
          if (_error != null) ErrorView(message: _error!, onRetry: _load),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(children: [
              for (final d in ['S', 'M', 'T', 'W', 'T', 'F', 'S'])
                Expanded(child: Center(child: Text(d, style: TextStyle(color: scheme.outline)))),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.all(8),
            child: GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              itemCount: leading + daysInMonth,
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 7),
              itemBuilder: (context, i) {
                if (i < leading) return const SizedBox();
                final day = DateTime(_month.year, _month.month, i - leading + 1);
                final key = ymd(day);
                final bookings = _byDay[key] ?? [];
                final blocked = _blocked.containsKey(key);
                final isSel = key == selKey;
                final isToday = key == ymd(DateTime.now());
                return InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => setState(() => _selected = day),
                  child: Container(
                    margin: const EdgeInsets.all(2),
                    decoration: BoxDecoration(
                      color: isSel
                          ? scheme.primaryContainer
                          : blocked
                              ? scheme.errorContainer.withValues(alpha: .6)
                              : null,
                      border: isToday ? Border.all(color: scheme.primary) : null,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                      Text('${day.day}', style: TextStyle(fontWeight: isToday ? FontWeight.bold : null)),
                      const SizedBox(height: 2),
                      Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                        for (final b in bookings.take(3))
                          Container(
                            width: 6,
                            height: 6,
                            margin: const EdgeInsets.symmetric(horizontal: 1),
                            decoration: BoxDecoration(
                                color: StatusChip.colorFor(b['status']), shape: BoxShape.circle),
                          ),
                      ]),
                    ]),
                  ),
                );
              },
            ),
          ),
          SectionTitle(prettyDate(selKey)),
          if (dayBlock != null)
            Card(
              color: scheme.errorContainer,
              margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              child: ListTile(
                leading: const Icon(Icons.block),
                title: const Text('Blocked'),
                subtitle: Text(dayBlock['reason'] ?? ''),
                trailing: TextButton(onPressed: () => _unblock(dayBlock), child: const Text('Unblock')),
              ),
            ),
          if (dayBookings.isEmpty && dayBlock == null)
            const ListTile(title: Text('No bookings on this day.')),
          for (final b in dayBookings)
            ListTile(
              leading: const Icon(Icons.event),
              title: Text(b['customer_name'] ?? '-'),
              subtitle: Text('${b['time'] ?? ''} · ${b['service_type'] ?? ''}'),
              trailing: StatusChip(b['status']),
              onTap: () async {
                await Navigator.push(
                    context, MaterialPageRoute(builder: (_) => BookingDetailScreen(bookingId: b['id'])));
                _load();
              },
            ),
        ]),
      ),
    );
  }
}
