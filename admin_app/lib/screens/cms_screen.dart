import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../api/api_client.dart';
import '../widgets/common.dart';
import 'portfolio_screen.dart' show NetThumb;

class CmsScreen extends StatelessWidget {
  const CmsScreen({super.key});

  static const sections = [
    ('home', 'Home page', Icons.home_outlined),
    ('about', 'About page', Icons.info_outline),
    ('contact', 'Contact page', Icons.contact_mail_outlined),
    ('header', 'Header & logo', Icons.web_asset),
    ('footer', 'Footer', Icons.call_to_action_outlined),
  ];

  @override
  Widget build(BuildContext context) => ListView(children: [
        for (final s in sections)
          ListTile(
            leading: Icon(s.$3),
            title: Text(s.$2),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => Navigator.push(
                context, MaterialPageRoute(builder: (_) => CmsEditorScreen(section: s.$1, title: s.$2))),
          ),
        ListTile(
          leading: const Icon(Icons.link),
          title: const Text('Social & quick links'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const LinksScreen())),
        ),
      ]);
}

/// "home_exp1_desc" → "Exp1 desc"
String humanize(String key, String section) {
  var k = key.startsWith('${section}_') ? key.substring(section.length + 1) : key;
  k = k.replaceAll('_img', ' image').replaceAll('_', ' ');
  return k.isEmpty ? key : k[0].toUpperCase() + k.substring(1);
}

class CmsEditorScreen extends StatefulWidget {
  const CmsEditorScreen({super.key, required this.section, required this.title});
  final String section;
  final String title;

  @override
  State<CmsEditorScreen> createState() => _CmsEditorScreenState();
}

class _CmsEditorScreenState extends State<CmsEditorScreen> {
  final _ctrls = <String, TextEditingController>{};
  List<String> _textKeys = [];
  Map<String, dynamic> _images = {};
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await api.get('/cms/${widget.section}');
      final text = Map<String, dynamic>.from(r['text']);
      _textKeys = List<String>.from(r['text_keys']);
      for (final k in _textKeys) {
        _ctrls[k] = TextEditingController(text: '${text[k] ?? ''}');
      }
      _images = Map<String, dynamic>.from(r['images']);
    } on ApiException catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _save() async {
    await guard(context,
        () => api.put('/cms/${widget.section}', body: {for (final e in _ctrls.entries) e.key: e.value.text}),
        success: '${widget.title} saved. Changes are live on the website.');
  }

  Future<void> _upload(String key) async {
    final f = await ImagePicker().pickImage(source: ImageSource.gallery, imageQuality: 90);
    if (f == null || !mounted) return;
    final r = await guard(context, () => api.multipart('/cms/${widget.section}/image/$key', files: [UploadFile('file', f)]),
        success: 'Image updated.');
    if (r != null) setState(() => _images[key] = {'value': r['value'], 'url': r['url']});
  }

  bool _multiline(String k) => RegExp(r'(desc|_p\d|text|embed|story)').hasMatch(k);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      floatingActionButton: _loading || _error != null
          ? null
          : FloatingActionButton.extended(onPressed: _save, icon: const Icon(Icons.save), label: const Text('Save')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? ErrorView(message: _error!, onRetry: _load)
              : ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 96), children: [
                  if (_images.isNotEmpty) const SectionTitle('Images'),
                  for (final e in _images.entries)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: NetThumb((e.value as Map?)?['url'] as String?),
                      title: Text(humanize(e.key, widget.section)),
                      trailing: OutlinedButton(onPressed: () => _upload(e.key), child: const Text('Replace')),
                    ),
                  const SectionTitle('Text'),
                  for (final k in _textKeys) ...[
                    TextField(
                      controller: _ctrls[k],
                      minLines: 1,
                      maxLines: _multiline(k) ? 6 : 1,
                      decoration: InputDecoration(labelText: humanize(k, widget.section), border: const OutlineInputBorder()),
                    ),
                    const SizedBox(height: 12),
                  ],
                ]),
    );
  }
}

class LinksScreen extends StatelessWidget {
  const LinksScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final view = GlobalKey<AsyncViewState<Map<String, dynamic>>>();
    Future<void> add(bool social) async {
      final a = TextEditingController();
      final u = TextEditingController();
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(social ? 'Add social link' : 'Add quick link'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
                controller: a,
                decoration: InputDecoration(labelText: social ? 'Platform (Facebook, Instagram…)' : 'Name')),
            TextField(controller: u, keyboardType: TextInputType.url, decoration: const InputDecoration(labelText: 'URL')),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Add')),
          ],
        ),
      );
      if (ok != true || !context.mounted) return;
      final r = await guard(
          context,
          () => social
              ? api.post('/links/social', body: {'platform': a.text.trim(), 'url': u.text.trim()})
              : api.post('/links/quick', body: {'name': a.text.trim(), 'url': u.text.trim()}));
      if (r != null) view.currentState?.reload();
    }

    Future<void> remove(String path) async {
      final r = await guard(context, () => api.delete(path), success: 'Link removed.');
      if (r != null) view.currentState?.reload();
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Social & quick links')),
      body: AsyncView<Map<String, dynamic>>(
        key: view,
        loader: () => api.get('/links'),
        builder: (context, d, reload) => ListView(children: [
          ListTile(
            title: Text('Social links', style: Theme.of(context).textTheme.titleMedium),
            trailing: IconButton(icon: const Icon(Icons.add), onPressed: () => add(true)),
          ),
          for (final l in List<Map<String, dynamic>>.from(d['social']))
            ListTile(
              leading: const Icon(Icons.public),
              title: Text(l['platform'] ?? ''),
              subtitle: Text(l['url'] ?? ''),
              trailing: IconButton(
                  icon: const Icon(Icons.delete_outline), onPressed: () => remove('/links/social/${l['id']}')),
            ),
          const Divider(),
          ListTile(
            title: Text('Quick links', style: Theme.of(context).textTheme.titleMedium),
            trailing: IconButton(icon: const Icon(Icons.add), onPressed: () => add(false)),
          ),
          for (final l in List<Map<String, dynamic>>.from(d['quick']))
            ListTile(
              leading: const Icon(Icons.link),
              title: Text(l['name'] ?? ''),
              subtitle: Text(l['url'] ?? ''),
              trailing: IconButton(
                  icon: const Icon(Icons.delete_outline), onPressed: () => remove('/links/quick/${l['id']}')),
            ),
        ]),
      ),
    );
  }
}
