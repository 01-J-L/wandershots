import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/api_client.dart';
import '../widgets/common.dart';

class MessagesScreen extends StatelessWidget {
  const MessagesScreen({super.key});

  @override
  Widget build(BuildContext context) => const DefaultTabController(
        length: 2,
        child: Column(children: [
          TabBar(tabs: [Tab(text: 'Inbox'), Tab(text: 'Archived')]),
          Expanded(child: TabBarView(children: [_MessageList(archived: false), _MessageList(archived: true)])),
        ]),
      );
}

class _MessageList extends StatelessWidget {
  const _MessageList({required this.archived});
  final bool archived;

  @override
  Widget build(BuildContext context) {
    return AsyncView<List<Map<String, dynamic>>>(
      loader: () async => List<Map<String, dynamic>>.from(
          (await api.get('/messages', query: {'archived': archived ? 1 : 0}))['messages']),
      builder: (context, items, reload) {
        if (items.isEmpty) return EmptyView(archived ? 'No archived inquiries.' : 'Inbox is empty.');
        return ListView.separated(
          itemCount: items.length,
          separatorBuilder: (_, _) => const Divider(height: 1),
          itemBuilder: (context, i) {
            final m = items[i];
            return ListTile(
              title: Text(m['name'] ?? '-'),
              subtitle: Text('${m['email'] ?? ''}\n${m['message'] ?? ''}',
                  maxLines: 3, overflow: TextOverflow.ellipsis),
              isThreeLine: true,
              trailing: Text(prettyDateTime(m['date']).split(' · ').first,
                  style: Theme.of(context).textTheme.bodySmall),
              onTap: () => _open(context, m, reload),
            );
          },
        );
      },
    );
  }

  Future<void> _open(BuildContext context, Map<String, dynamic> m, Future<void> Function() reload) async {
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: .6,
        builder: (ctx, scroll) => ListView(controller: scroll, padding: const EdgeInsets.all(20), children: [
          Text(m['name'] ?? '-', style: Theme.of(ctx).textTheme.titleLarge),
          Text('${m['email'] ?? ''} · ${prettyDateTime(m['date'])}'),
          const SizedBox(height: 16),
          SelectableText(m['message'] ?? ''),
          const SizedBox(height: 24),
          Wrap(spacing: 8, runSpacing: 8, children: [
            FilledButton.icon(
              icon: const Icon(Icons.reply),
              label: const Text('Reply by email'),
              onPressed: () => launchUrl(Uri(
                  scheme: 'mailto',
                  path: m['email'],
                  queryParameters: {'subject': 'Re: Your Wandershots inquiry'})),
            ),
            OutlinedButton.icon(
              icon: Icon(archived ? Icons.unarchive_outlined : Icons.archive_outlined),
              label: Text(archived ? 'Restore' : 'Archive'),
              onPressed: () async {
                final r = await guard(ctx,
                    () => api.post('/messages/${m['id']}/archive', body: {'archived': !archived}));
                if (r != null && ctx.mounted) Navigator.pop(ctx);
              },
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.delete_outline),
              label: const Text('Delete'),
              onPressed: () async {
                if (!await confirm(ctx, 'Delete inquiry?', 'This cannot be undone.',
                    action: 'Delete', destructive: true)) {
                  return;
                }
                if (!ctx.mounted) return;
                final r = await guard(ctx, () => api.delete('/messages/${m['id']}'));
                if (r != null && ctx.mounted) Navigator.pop(ctx);
              },
            ),
          ]),
        ]),
      ),
    );
    reload();
  }
}
