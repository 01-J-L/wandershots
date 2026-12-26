import 'package:flutter/material.dart';

import '../api/api_client.dart';
import '../widgets/common.dart';

class InventoryScreen extends StatefulWidget {
  const InventoryScreen({super.key});

  @override
  State<InventoryScreen> createState() => _InventoryScreenState();
}

class _InventoryScreenState extends State<InventoryScreen> {
  final _view = GlobalKey<AsyncViewState<List<Map<String, dynamic>>>>();

  Future<void> _edit([Map<String, dynamic>? item]) async {
    final saved = await showDialog<bool>(context: context, builder: (_) => _InventoryDialog(item: item));
    if (saved == true) _view.currentState?.reload();
  }

  Future<void> _adjust(Map<String, dynamic> item, int delta) async {
    final r = await guard(context, () => api.post('/inventory/${item['id']}/adjust', body: {'delta': delta}));
    if (r != null) _view.currentState?.reload();
  }

  Future<void> _adjustBy(Map<String, dynamic> item) async {
    final v = await promptText(context, 'Add or remove stock',
        label: 'Amount (use - to remove, e.g. -3)', keyboard: const TextInputType.numberWithOptions(signed: true));
    final n = int.tryParse(v ?? '');
    if (n != null && n != 0) _adjust(item, n);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
          onPressed: () => _edit(), icon: const Icon(Icons.add), label: const Text('Add item')),
      body: AsyncView<List<Map<String, dynamic>>>(
        key: _view,
        loader: () async => List<Map<String, dynamic>>.from((await api.get('/inventory'))['items']),
        builder: (context, items, reload) {
          if (items.isEmpty) return const EmptyView('No inventory items yet.', icon: Icons.inventory_2_outlined);
          String? lastCat;
          return ListView(padding: const EdgeInsets.only(bottom: 88), children: [
            for (final i in items) ...[
              if ((i['category'] ?? 'Uncategorized') != lastCat)
                SectionTitle(lastCat = (i['category'] as String?)?.isNotEmpty == true ? i['category'] : 'Uncategorized'),
              ListTile(
                leading: Icon(i['low_stock'] == true ? Icons.warning_amber : Icons.check_circle_outline,
                    color: i['low_stock'] == true ? Colors.red : Colors.green),
                title: Text(i['name'] ?? '-'),
                subtitle: Text('Min stock ${i['min_stock']} ${i['unit'] ?? ''}'),
                onTap: () => _edit(i),
                onLongPress: () => _adjustBy(i),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  IconButton(icon: const Icon(Icons.remove_circle_outline), onPressed: () => _adjust(i, -1)),
                  Text('${i['quantity']}', style: Theme.of(context).textTheme.titleMedium),
                  IconButton(icon: const Icon(Icons.add_circle_outline), onPressed: () => _adjust(i, 1)),
                ]),
              ),
            ],
          ]);
        },
      ),
    );
  }
}

class _InventoryDialog extends StatefulWidget {
  const _InventoryDialog({this.item});
  final Map<String, dynamic>? item;

  @override
  State<_InventoryDialog> createState() => _InventoryDialogState();
}

class _InventoryDialogState extends State<_InventoryDialog> {
  late final _name = TextEditingController(text: widget.item?['name'] ?? '');
  late final _cat = TextEditingController(text: widget.item?['category'] ?? '');
  late final _qty = TextEditingController(text: '${widget.item?['quantity'] ?? 0}');
  late final _min = TextEditingController(text: '${widget.item?['min_stock'] ?? 5}');
  late final _unit = TextEditingController(text: widget.item?['unit'] ?? 'pcs');

  @override
  Widget build(BuildContext context) {
    final editing = widget.item != null;
    InputDecoration d(String l) => InputDecoration(labelText: l);
    return AlertDialog(
      title: Text(editing ? 'Edit item' : 'Add item'),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: _name, decoration: d('Name')),
          TextField(controller: _cat, decoration: d('Category')),
          Row(children: [
            Expanded(child: TextField(controller: _qty, decoration: d('Quantity'), keyboardType: TextInputType.number)),
            const SizedBox(width: 12),
            Expanded(child: TextField(controller: _min, decoration: d('Min stock'), keyboardType: TextInputType.number)),
          ]),
          TextField(controller: _unit, decoration: d('Unit (pcs, rolls…)')),
        ]),
      ),
      actions: [
        if (editing)
          TextButton(
            onPressed: () async {
              if (!await confirm(context, 'Delete item?', 'Remove "${widget.item!['name']}" from inventory?',
                  action: 'Delete', destructive: true)) {
                return;
              }
              if (!context.mounted) return;
              final r = await guard(context, () => api.delete('/inventory/${widget.item!['id']}'));
              if (r != null && context.mounted) Navigator.pop(context, true);
            },
            child: Text('Delete', style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () async {
            final body = {
              'name': _name.text.trim(),
              'category': _cat.text.trim(),
              'quantity': int.tryParse(_qty.text) ?? 0,
              'min_stock': int.tryParse(_min.text) ?? 0,
              'unit': _unit.text.trim(),
            };
            final r = await guard(context,
                () => editing ? api.patch('/inventory/${widget.item!['id']}', body: body) : api.post('/inventory', body: body));
            if (r != null && context.mounted) Navigator.pop(context, true);
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}
