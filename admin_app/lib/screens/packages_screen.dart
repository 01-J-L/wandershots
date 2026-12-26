import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../api/api_client.dart';
import '../widgets/common.dart';
import 'portfolio_screen.dart' show NetThumb, PickedThumb;

class PackagesScreen extends StatefulWidget {
  const PackagesScreen({super.key});

  @override
  State<PackagesScreen> createState() => _PackagesScreenState();
}

class _PackagesScreenState extends State<PackagesScreen> {
  List<Map<String, dynamic>>? _items;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await api.get('/packages');
      final items = List<Map<String, dynamic>>.from(r['packages'])
        ..sort((a, b) => ((a['order'] ?? 0) as int).compareTo((b['order'] ?? 0) as int));
      setState(() {
        _items = items;
        _error = null;
      });
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    }
  }

  Future<void> _reorder(int oldIndex, int newIndex) async {
    final items = _items!;
    setState(() => items.insert(newIndex, items.removeAt(oldIndex)));
    await guard(context, () => api.post('/packages/reorder', body: {'order': [for (final p in items) p['id']]}),
        success: 'Order saved.');
  }

  Future<void> _edit([Map<String, dynamic>? p]) async {
    final saved = await Navigator.push<bool>(context, MaterialPageRoute(builder: (_) => _PackageForm(package: p)));
    if (saved == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    final base = api.baseUrl;
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
          onPressed: () => _edit(), icon: const Icon(Icons.add), label: const Text('Add package')),
      body: _items == null
          ? (_error != null ? ErrorView(message: _error!, onRetry: _load) : const Center(child: CircularProgressIndicator()))
          : RefreshIndicator(
              onRefresh: _load,
              child: _items!.isEmpty
                  ? const EmptyView('No packages yet.')
                  : ReorderableListView.builder(
                      padding: const EdgeInsets.only(bottom: 88),
                      header: const Padding(
                        padding: EdgeInsets.all(12),
                        child: Text('Drag the handle to change the order shown on the website.'),
                      ),
                      itemCount: _items!.length,
                      onReorderItem: _reorder,
                      itemBuilder: (context, i) {
                        final p = _items![i];
                        final img = p['image_filename'] as String?;
                        return ListTile(
                          key: ValueKey(p['id']),
                          leading: NetThumb(img == null || img.isEmpty
                              ? null
                              : (img.startsWith('http') ? img : '$base/static/images/$img')),
                          title: Text(p['name'] ?? '-'),
                          subtitle: Text('${p['package_type'] ?? ''} · ${p['price'] ?? ''}'),
                          onTap: () => _edit(p),
                          trailing: ReorderableDragStartListener(index: i, child: const Icon(Icons.drag_handle)),
                        );
                      },
                    ),
            ),
    );
  }
}

class _PackageForm extends StatefulWidget {
  const _PackageForm({this.package});
  final Map<String, dynamic>? package;

  @override
  State<_PackageForm> createState() => _PackageFormState();
}

class _PackageFormState extends State<_PackageForm> {
  late final _name = TextEditingController(text: widget.package?['name'] ?? '');
  late final _price = TextEditingController(text: widget.package?['price'] ?? '');
  late final _type = TextEditingController(text: widget.package?['package_type'] ?? '');
  late final _desc = TextEditingController(text: widget.package?['description'] ?? '');
  XFile? _image;

  bool get _editing => widget.package != null;

  Future<void> _save() async {
    if (_name.text.trim().isEmpty || _price.text.trim().isEmpty) {
      toast(context, 'Name and price are required.', error: true);
      return;
    }
    final body = {
      'name': _name.text.trim(),
      'price': _price.text.trim(),
      'package_type': _type.text.trim(),
      'description': _desc.text.trim(),
    };
    final r = await guard(context,
        () => _editing ? api.patch('/packages/${widget.package!['id']}', body: body) : api.post('/packages', body: body));
    if (r == null || !mounted) return;
    if (_image != null) {
      final id = r['package']['id'];
      final up = await guard(context, () => api.multipart('/packages/$id/image', files: [UploadFile('file', _image!)]));
      if (up == null) return;
    }
    if (mounted) {
      toast(context, 'Package saved.');
      Navigator.pop(context, true);
    }
  }

  Future<void> _delete() async {
    if (!await confirm(context, 'Delete package?', 'Remove "${widget.package!['name']}" from the website?',
        action: 'Delete', destructive: true)) {
      return;
    }
    if (!mounted) return;
    final r = await guard(context, () => api.delete('/packages/${widget.package!['id']}'), success: 'Deleted.');
    if (r != null && mounted) Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    final img = widget.package?['image_filename'] as String?;
    InputDecoration d(String l) => InputDecoration(labelText: l, border: const OutlineInputBorder());
    return Scaffold(
      appBar: AppBar(
        title: Text(_editing ? 'Edit package' : 'Add package'),
        actions: [if (_editing) IconButton(icon: const Icon(Icons.delete_outline), onPressed: _delete)],
      ),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        TextField(controller: _name, decoration: d('Name')),
        const SizedBox(height: 12),
        TextField(controller: _price, decoration: d('Price (e.g. 15,000)')),
        const SizedBox(height: 12),
        TextField(controller: _type, decoration: d('Type / service (e.g. Wedding)')),
        const SizedBox(height: 12),
        TextField(controller: _desc, maxLines: 5, decoration: d('Description / inclusions')),
        const SectionTitle('Image'),
        Row(children: [
          _image != null
              ? PickedThumb(_image!, size: 96)
              : NetThumb(img == null || img.isEmpty ? null : '${api.baseUrl}/static/images/$img', size: 96),
          const SizedBox(width: 16),
          OutlinedButton.icon(
            icon: const Icon(Icons.photo),
            label: const Text('Choose image'),
            onPressed: () async {
              final f = await ImagePicker().pickImage(source: ImageSource.gallery);
              if (f != null) setState(() => _image = f);
            },
          ),
        ]),
        const SizedBox(height: 24),
        BusyButton(label: 'Save', onPressed: _save),
      ]),
    );
  }
}
