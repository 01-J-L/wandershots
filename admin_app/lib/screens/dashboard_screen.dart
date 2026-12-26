import 'package:flutter/material.dart';

import '../api/api_client.dart';
import '../widgets/common.dart';
import 'booking_detail_screen.dart';

class DashboardScreen extends StatelessWidget {
  const DashboardScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return AsyncView<Map<String, dynamic>>(
      loader: () => api.get('/dashboard'),
      builder: (context, d, reload) {
        final s = Map<String, dynamic>.from(d['summary']);
        final counts = Map<String, dynamic>.from(d['counts']);
        final upcoming = List<Map<String, dynamic>>.from(d['upcoming_bookings']);
        final messages = List<Map<String, dynamic>>.from(d['recent_messages']);
        final tiles = [
          ('Revenue', money(s['total_revenue']), Icons.payments, Colors.green),
          ('Pending', '${counts['pending_count']}', Icons.hourglass_top, Colors.orange),
          ('Scheduled', '${counts['scheduled_count']}', Icons.event_available, Colors.blue),
          ('Finished', '${counts['finished_count']}', Icons.task_alt, Colors.teal),
          ('Customers', '${s['total_customers']}', Icons.people, Colors.purple),
          ('Inquiries', '${s['unread_messages']}', Icons.mail, Colors.indigo),
          ('Low stock', '${s['low_stock_items']}', Icons.warning_amber, Colors.red),
          ('All bookings', '${s['total_bookings']}', Icons.list_alt, Colors.blueGrey),
        ];
        return ListView(padding: const EdgeInsets.all(12), children: [
          LayoutBuilder(builder: (context, c) {
            final cols = c.maxWidth > 900 ? 4 : 2;
            return GridView.count(
              crossAxisCount: cols,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              childAspectRatio: 2.1,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              children: [
                for (final t in tiles)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Row(children: [
                        CircleAvatar(
                            backgroundColor: t.$4.withValues(alpha: .15), child: Icon(t.$3, color: t.$4)),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                FittedBox(
                                    child: Text(t.$2,
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleLarge
                                            ?.copyWith(fontWeight: FontWeight.bold))),
                                Text(t.$1, style: Theme.of(context).textTheme.bodySmall),
                              ]),
                        ),
                      ]),
                    ),
                  ),
              ],
            );
          }),
          const SectionTitle('Upcoming sessions'),
          if (upcoming.isEmpty) const ListTile(title: Text('No upcoming scheduled sessions.')),
          for (final b in upcoming)
            Card(
              child: ListTile(
                leading: const Icon(Icons.event),
                title: Text(b['customer_name'] ?? '-'),
                subtitle: Text('${prettyDate(b['date'])} · ${b['time'] ?? ''}\n${b['service_type'] ?? ''}'),
                isThreeLine: true,
                onTap: () async {
                  await Navigator.push(context,
                      MaterialPageRoute(builder: (_) => BookingDetailScreen(bookingId: b['id'])));
                  reload();
                },
              ),
            ),
          const SectionTitle('Recent inquiries'),
          if (messages.isEmpty) const ListTile(title: Text('No new inquiries.')),
          for (final m in messages)
            Card(
              child: ListTile(
                leading: const Icon(Icons.mail_outline),
                title: Text(m['name'] ?? '-'),
                subtitle: Text(m['message'] ?? '', maxLines: 2, overflow: TextOverflow.ellipsis),
              ),
            ),
        ]);
      },
    );
  }
}
