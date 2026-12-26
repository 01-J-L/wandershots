import 'package:flutter/material.dart';

import '../api/api_client.dart';
import '../widgets/common.dart';

class SalesScreen extends StatefulWidget {
  const SalesScreen({super.key});

  @override
  State<SalesScreen> createState() => _SalesScreenState();
}

class _SalesScreenState extends State<SalesScreen> {
  DateTimeRange? _range;
  Key _key = UniqueKey();

  Future<void> _pickRange() async {
    final r = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2018),
      lastDate: DateTime(2100),
      initialDateRange: _range,
    );
    if (r != null) {
      setState(() {
        _range = r;
        _key = UniqueKey();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AsyncView<Map<String, dynamic>>(
      key: _key,
      loader: () => api.get('/sales', query: {
        if (_range != null) 'start_date': ymd(_range!.start),
        if (_range != null) 'end_date': ymd(_range!.end),
      }),
      builder: (context, d, reload) {
        final rows = List<Map<String, dynamic>>.from(d['bookings']);
        final analytics = Map<String, dynamic>.from(d['analytics'] ?? {});
        final monthly = _monthly(analytics);
        final maxRev = monthly.fold<double>(0, (m, e) => e.$2 > m ? e.$2 : m);
        return ListView(padding: const EdgeInsets.all(12), children: [
          Row(children: [
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.date_range),
                label: Text(_range == null
                    ? 'All time'
                    : '${prettyDate(ymd(_range!.start))} – ${prettyDate(ymd(_range!.end))}'),
                onPressed: _pickRange,
              ),
            ),
            if (_range != null)
              IconButton(
                  icon: const Icon(Icons.clear),
                  onPressed: () => setState(() {
                        _range = null;
                        _key = UniqueKey();
                      })),
          ]),
          const SizedBox(height: 12),
          Card(
            child: ListTile(
              leading: const Icon(Icons.payments, size: 36),
              title: Text(money(d['total_revenue']),
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
              subtitle: Text('From ${d['count']} finished booking(s)'),
            ),
          ),
          if (monthly.isNotEmpty) ...[
            const SectionTitle('Last 12 months'),
            Card(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 16, 8, 8),
                child: SizedBox(
                  height: 160,
                  child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                    for (final m in monthly)
                      Expanded(
                        child: Tooltip(
                          message: '${m.$1}: ${money(m.$2)}',
                          child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                            Container(
                              height: maxRev == 0 ? 2 : 2 + 120 * (m.$2 / maxRev),
                              margin: const EdgeInsets.symmetric(horizontal: 3),
                              decoration: BoxDecoration(
                                color: Theme.of(context).colorScheme.primary,
                                borderRadius: BorderRadius.circular(4),
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(m.$1.split(' ').first, style: const TextStyle(fontSize: 10)),
                          ]),
                        ),
                      ),
                  ]),
                ),
              ),
            ),
          ],
          const SectionTitle('Finished bookings'),
          if (rows.isEmpty) const ListTile(title: Text('No finished bookings in this range.')),
          for (final b in rows)
            ListTile(
              title: Text(b['customer_name'] ?? '-'),
              subtitle: Text('${prettyDate(b['date'])} · ${b['service_type'] ?? ''}\n${b['package_selected'] ?? ''}'),
              isThreeLine: true,
              trailing: Text(money(b['amount']), style: const TextStyle(fontWeight: FontWeight.bold)),
            ),
        ]);
      },
    );
  }

  /// Accepts the analytics shape produced by views.get_revenue_analytics().
  List<(String, double)> _monthly(Map<String, dynamic> a) {
    final m = a['monthly_revenue'];
    final entries = m is Map ? m.values : (m is List ? m : null);
    if (entries != null) {
      return [
        for (final v in entries)
          if (v is Map) ('${v['label']}', (v['revenue'] as num?)?.toDouble() ?? 0),
      ];
    }
    if (a['labels'] is List && a['revenue'] is List) {
      final labels = List.from(a['labels']);
      final values = List.from(a['revenue']);
      return [
        for (var i = 0; i < labels.length && i < values.length; i++)
          ('${labels[i]}', (values[i] as num?)?.toDouble() ?? 0),
      ];
    }
    return [];
  }
}
