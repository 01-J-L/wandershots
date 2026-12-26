import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../api/api_client.dart';
import '../widgets/common.dart';

class NetThumb extends StatelessWidget {
  const NetThumb(this.url, {super.key, this.size = 56, this.fit = BoxFit.cover});
  final String? url;
  final double size;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    final placeholder = Container(
      width: size,
      height: size,
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Icon(
          (url ?? '').toLowerCase().contains(RegExp(r'\.(mp4|mov|webm)$')) ? Icons.movie_outlined : Icons.image_outlined),
    );
    if (url == null || url!.isEmpty) return placeholder;
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Image.network(url!, width: size, height: size, fit: fit, errorBuilder: (_, _, _) => placeholder),
    );
  }
}

/// Preview for a freshly picked (not yet uploaded) file.
class PickedThumb extends StatelessWidget {
  const PickedThumb(this.file, {super.key, this.size = 72});
  final XFile file;
  final double size;

  @override
  Widget build(BuildContext context) {
    final isVideo = file.name.toLowerCase().contains(RegExp(r'\.(mp4|mov|webm)$'));
    if (isVideo) {
      return Container(width: size, height: size, color: Colors.black12, child: const Icon(Icons.movie_outlined));
    }
    return FutureBuilder<Uint8List>(
      future: file.readAsBytes(),
      builder: (context, s) => s.hasData
          ? ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.memory(s.data!, width: size, height: size, fit: BoxFit.cover))
          : SizedBox(width: size, height: size),
    );
  }
}

class PortfolioScreen extends StatefulWidget {
  const PortfolioScreen({super.key});

  @override
  State<PortfolioScreen> createState() => _PortfolioScreenState();
}

class _PortfolioScreenState extends State<PortfolioScreen> {
  final _view = GlobalKey<AsyncViewState<List<Map<String, dynamic>>>>();

  Future<void> _openForm([int? id]) async {
    final saved = await Navigator.push<bool>(
        context, MaterialPageRoute(builder: (_) => PortfolioFormScreen(itemId: id)));
    if (saved == true) _view.currentState?.reload();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
          onPressed: () => _openForm(), icon: const Icon(Icons.add_photo_alternate), label: const Text('Add work')),
      body: AsyncView<List<Map<String, dynamic>>>(
        key: _view,
        loader: () async => List<Map<String, dynamic>>.from((await api.get('/portfolio'))['items']),
        builder: (context, items, reload) {
          if (items.isEmpty) return const EmptyView('No portfolio items yet.', icon: Icons.photo_library_outlined);
          return LayoutBuilder(builder: (context, c) {
            final cols = (c.maxWidth / 220).floor().clamp(2, 6);
            return GridView.builder(
              padding: const EdgeInsets.fromLTRB(8, 8, 8, 88),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: cols, childAspectRatio: .8, mainAxisSpacing: 8, crossAxisSpacing: 8),
              itemCount: items.length,
              itemBuilder: (context, i) {
                final p = items[i];
                final urls = List<String>.from(p['image_urls'] ?? []);
                return Card(
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => _openForm(p['id']),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Expanded(
                        child: LayoutBuilder(
                            builder: (_, bc) => NetThumb(urls.isEmpty ? null : urls.first, size: bc.maxWidth)),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(10, 8, 10, 2),
                        child: Text(p['title'] ?? '-', maxLines: 1, overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600)),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
                        child: Row(children: [
                          Expanded(
                              child: Text(p['category'] ?? '',
                                  maxLines: 1, style: Theme.of(context).textTheme.bodySmall)),
                          if (p['has_facebook_post'] == true) const Icon(Icons.facebook, size: 16, color: Colors.blue),
                        ]),
                      ),
                    ]),
                  ),
                );
              },
            );
          });
        },
      ),
    );
  }
}

class PortfolioFormScreen extends StatefulWidget {
  const PortfolioFormScreen({super.key, this.itemId});
  final int? itemId;

  @override
  State<PortfolioFormScreen> createState() => _PortfolioFormScreenState();
}

class _PortfolioFormScreenState extends State<PortfolioFormScreen> {
  final _title = TextEditingController();
  final _desc = TextEditingController();
  final _cat = TextEditingController();
  final _link = TextEditingController();
  Map<String, dynamic>? _item;
  List<Map<String, dynamic>> _fbPages = [];
  final _fbSelected = <String>{};
  final _slots = <String, XFile?>{'image_file': null, 'image_file_2': null, 'image_file_3': null};
  final _newExtra = <XFile>[];
  final _deleteExtra = <String>{};
  bool _loading = true;
  String? _error;

  bool get _editing => widget.itemId != null;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      if (_editing) {
        final it = Map<String, dynamic>.from((await api.get('/portfolio/${widget.itemId}'))['item']);
        _item = it;
        _title.text = it['title'] ?? '';
        _desc.text = it['description'] ?? '';
        _cat.text = it['category'] ?? '';
        _link.text = it['link'] ?? '';
        _fbPages = List<Map<String, dynamic>>.from(it['fb_pages'] ?? []);
      } else {
        _fbPages = List<Map<String, dynamic>>.from((await api.get('/portfolio/fb-pages'))['pages']);
      }
    } on ApiException catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _pickSlot(String slot) async {
    final f = await ImagePicker().pickMedia();
    if (f != null) setState(() => _slots[slot] = f);
  }

  Future<void> _pickExtra() async {
    final files = await ImagePicker().pickMultipleMedia();
    if (files.isNotEmpty) setState(() => _newExtra.addAll(files));
  }

  Future<void> _save() async {
    if (_title.text.trim().isEmpty) {
      toast(context, 'Title is required.', error: true);
      return;
    }
    if (!_editing && _slots['image_file'] == null) {
      toast(context, 'Pick the main photo (slot 1).', error: true);
      return;
    }
    final files = <UploadFile>[
      for (final e in _slots.entries)
        if (e.value != null) UploadFile(e.key, e.value!),
      for (final f in _newExtra) UploadFile('extra_media', f),
    ];
    final fields = <String, Object?>{
      'title': _title.text.trim(),
      'description': _desc.text.trim(),
      'category': _cat.text.trim(),
      'link': _link.text.trim(),
      if (_fbSelected.isNotEmpty) 'post_to_fb': _fbSelected.toList(),
      if (_deleteExtra.isNotEmpty) 'delete_extra_media': _deleteExtra.toList(),
    };
    final r = await guard(
        context,
        () => api.multipart(_editing ? '/portfolio/${widget.itemId}' : '/portfolio',
            fields: fields, files: files));
    if (r == null || !mounted) return;
    final fb = r['facebook'] ?? (r['facebook_posting'] == true ? 'posting' : 'none');
    toast(
        context,
        switch (fb) {
          'posting' || 'reposting' => 'Saved. Posting to Facebook in the background…',
          'caption_updated' => 'Saved. Facebook caption updated.',
          _ => 'Saved.',
        });
    Navigator.pop(context, true);
  }

  Future<void> _delete() async {
    if (!await confirm(context, 'Delete this work?',
        'It will be removed from the website and its Facebook post deleted.',
        action: 'Delete', destructive: true)) {
      return;
    }
    if (!mounted) return;
    final r = await guard(context, () => api.delete('/portfolio/${widget.itemId}'), success: 'Deleted.');
    if (r != null && mounted) Navigator.pop(context, true);
  }

  Widget _slot(String key, String label) {
    final picked = _slots[key];
    final current = (_item?['slot_urls'] as Map?)?[key] as String?;
    return Column(children: [
      InkWell(
        onTap: () => _pickSlot(key),
        child: picked != null
            ? PickedThumb(picked, size: 96)
            : current != null
                ? NetThumb(current, size: 96)
                : Container(
                    width: 96,
                    height: 96,
                    decoration: BoxDecoration(
                        border: Border.all(color: Theme.of(context).colorScheme.outline),
                        borderRadius: BorderRadius.circular(8)),
                    child: const Icon(Icons.add_a_photo_outlined),
                  ),
      ),
      const SizedBox(height: 4),
      Text(label, style: Theme.of(context).textTheme.bodySmall),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final extras = List<Map<String, dynamic>>.from(_item?['extra_media'] ?? []);
    return Scaffold(
      appBar: AppBar(
        title: Text(_editing ? 'Edit work' : 'Add work'),
        actions: [if (_editing) IconButton(icon: const Icon(Icons.delete_outline), onPressed: _delete)],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? ErrorView(message: _error!, onRetry: _load)
              : ListView(padding: const EdgeInsets.all(16), children: [
                  TextField(controller: _title, decoration: const InputDecoration(labelText: 'Title', border: OutlineInputBorder())),
                  const SizedBox(height: 12),
                  TextField(
                      controller: _cat,
                      decoration: const InputDecoration(labelText: 'Category (e.g. Wedding)', border: OutlineInputBorder())),
                  const SizedBox(height: 12),
                  TextField(
                      controller: _desc,
                      maxLines: 4,
                      decoration: const InputDecoration(labelText: 'Description', border: OutlineInputBorder())),
                  const SizedBox(height: 12),
                  TextField(
                      controller: _link,
                      keyboardType: TextInputType.url,
                      decoration: const InputDecoration(labelText: 'Link (optional)', border: OutlineInputBorder())),
                  const SectionTitle('Photos'),
                  Wrap(spacing: 12, runSpacing: 12, children: [
                    _slot('image_file', 'Main (slot 1)'),
                    _slot('image_file_2', 'Slot 2'),
                    _slot('image_file_3', 'Slot 3'),
                  ]),
                  const SectionTitle('More photos / videos'),
                  Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final e in extras)
                      Stack(children: [
                        Opacity(
                            opacity: _deleteExtra.contains(e['filename']) ? .3 : 1,
                            child: NetThumb(e['url'], size: 72)),
                        Positioned(
                          right: 0,
                          top: 0,
                          child: IconButton.filledTonal(
                            iconSize: 16,
                            visualDensity: VisualDensity.compact,
                            icon: Icon(_deleteExtra.contains(e['filename']) ? Icons.undo : Icons.close),
                            onPressed: () => setState(() => _deleteExtra.contains(e['filename'])
                                ? _deleteExtra.remove(e['filename'])
                                : _deleteExtra.add(e['filename'])),
                          ),
                        ),
                      ]),
                    for (final f in _newExtra)
                      Stack(children: [
                        PickedThumb(f),
                        Positioned(
                          right: 0,
                          top: 0,
                          child: IconButton.filledTonal(
                            iconSize: 16,
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.close),
                            onPressed: () => setState(() => _newExtra.remove(f)),
                          ),
                        ),
                      ]),
                    InkWell(
                      onTap: _pickExtra,
                      child: Container(
                        width: 72,
                        height: 72,
                        decoration: BoxDecoration(
                            border: Border.all(color: Theme.of(context).colorScheme.outline),
                            borderRadius: BorderRadius.circular(8)),
                        child: const Icon(Icons.add),
                      ),
                    ),
                  ]),
                  if (_fbPages.isNotEmpty) ...[
                    const SectionTitle('Share to Facebook'),
                    for (final p in _fbPages)
                      CheckboxListTile(
                        value: _fbSelected.contains(p['index']),
                        onChanged: (v) => setState(() => v == true ? _fbSelected.add(p['index']) : _fbSelected.remove(p['index'])),
                        title: Text(p['name'] ?? 'Page ${p['index']}'),
                        subtitle: p['posted'] == true ? const Text('Already posted. Selecting reposts it.') : null,
                      ),
                    if (_editing)
                      const Padding(
                        padding: EdgeInsets.symmetric(horizontal: 16),
                        child: Text('If you only change the text, the existing Facebook caption is updated automatically.'),
                      ),
                  ],
                  const SizedBox(height: 24),
                  BusyButton(label: _editing ? 'Save changes' : 'Publish', onPressed: _save),
                ]),
    );
  }
}
