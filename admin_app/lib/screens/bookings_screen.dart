import 'dart:async';

import 'package:flutter/material.dart';

import '../api/api_client.dart';
import '../widgets/common.dart';
import 'booking_detail_screen.dart';
import 'booking_form_screen.dart';

class BookingsScreen extends StatelessWidget {
  const BookingsScreen({super.key});

  static const tabs = [
    ('Pending', 'pending', false),
    ('Scheduled', 'scheduled', false),
    ('Finished', 'finished', false),
    ('Cancelled', 'cancelled', false),
    ('Archived', '', true),
  ];

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: tabs.length,
      child: Scaffold(
        appBar: TabBar(isScrollable: true, tabAlignment: TabAlignment.start, tabs: [
          for (final t in tabs) Tab(text: t.$1),
        ]),
        body: TabBarView(children: [
          for (final t in tabs) BookingList(status: t.$2, archived: t.$3),
        ]),
        floatingActionButton: FloatingActionButton.extended(
          icon: const Icon(Icons.add),
          label: const Text('Add record'),
          onPressed: () async {
            final created = await Navigator.push<bool>(
                context, MaterialPageRoute(builder: (_) => const BookingFormScreen()));
            if (created == true && context.mounted) toast(context, 'Booking added. Pull down to refresh.');
          },
        ),
      ),
    );
  }
}

class BookingList extends StatefulWidget {
  const BookingList({super.key, required this.status, required this.archived});
  final String status;
  final bool archived;

  @override
  State<BookingList> createState() => _BookingListState();
}

class _BookingListState extends State<BookingList> with AutomaticKeepAliveClientMixin {
  final _items = <Map<String, dynamic>>[];
  final _selected = <int>{};
  final _scroll = ScrollController();
  String _q = '';
  Timer? _debounce;
  int _page = 1;
  int _total = 0;
  bool _loading = false;
  String? _error;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load(reset: true);
    _scroll.addListener(() {
      if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 300 &&
          !_loading &&
          _items.length < _total) {
        _load();
      }
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    _debounce?.cancel();
    super.dispose();
  }

  Future<void> _load({bool reset = false}) async {
    if (reset) {
      _page = 1;
      _selected.clear();
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await api.get('/bookings', query: {
        'status': widget.status,
        'archived': widget.archived ? 1 : 0,
        'q': _q,
        'page': _page,
        'per_page': 30,
      });
      setState(() {
        if (reset) _items.clear();
        _items.addAll(List<Map<String, dynamic>>.from(r['bookings']));
        _total = r['total'];
        _page++;
      });
    } on ApiException catch (e) {
      setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _archiveSelected(bool archived) async {
    final ok = await guard(context,
        () => api.post('/bookings/archive', body: {'ids': _selected.toList(), 'archived': archived}),
        success: archived ? 'Moved to archive.' : 'Restored.');
    if (ok != null) _load(reset: true);
  }

  Future<void> _deleteSelected() async {
    if (!await confirm(context, 'Delete ${_selected.length} booking(s)?',
        'This permanently deletes them. It cannot be undone.',
        action: 'Delete', destructive: true)) {
      return;
    }
    if (!mounted) return;
    for (final id in _selected.toList()) {
      await guard(context, () => api.delete('/bookings/$id'));
    }
    _load(reset: true);
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
        child: SearchBar(
          hintText: 'Search name, email, phone, location',
          leading: const Icon(Icons.search),
          elevation: const WidgetStatePropertyAll(0),
          onChanged: (v) {
            _debounce?.cancel();
            _debounce = Timer(const Duration(milliseconds: 400), () {
              _q = v.trim();
              _load(reset: true);
            });
          },
        ),
      ),
      if (_selected.isNotEmpty)
        Material(
          color: Theme.of(context).colorScheme.secondaryContainer,
          child: Row(children: [
            IconButton(icon: const Icon(Icons.close), onPressed: () => setState(_selected.clear)),
            Text('${_selected.length} selected'),
            const Spacer(),
            if (!widget.archived)
              TextButton.icon(
                  icon: const Icon(Icons.archive_outlined),
                  label: const Text('Archive'),
                  onPressed: () => _archiveSelected(true)),
            if (widget.archived) ...[
              TextButton.icon(
                  icon: const Icon(Icons.unarchive_outlined),
                  label: const Text('Restore'),
                  onPressed: () => _archiveSelected(false)),
              TextButton.icon(
                  icon: const Icon(Icons.delete_forever),
                  label: const Text('Delete'),
                  onPressed: _deleteSelected),
            ],
          ]),
        ),
      Expanded(
        child: RefreshIndicator(
          onRefresh: () => _load(reset: true),
          child: _error != null && _items.isEmpty
              ? ErrorView(message: _error!, onRetry: () => _load(reset: true))
              : _items.isEmpty && !_loading
                  ? const EmptyView('No bookings here.')
                  : ListView.builder(
                      controller: _scroll,
                      padding: const EdgeInsets.only(bottom: 88),
                      itemCount: _items.length + (_loading ? 1 : 0),
                      itemBuilder: (context, i) {
                        if (i >= _items.length) {
                          return const Padding(
                              padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator()));
                        }
                        final b = _items[i];
                        final id = b['id'] as int;
                        final sel = _selected.contains(id);
                        return ListTile(
                          selected: sel,
                          leading: sel
                              ? const CircleAvatar(child: Icon(Icons.check))
                              : CircleAvatar(
                                  backgroundColor: StatusChip.colorFor(b['status']).withValues(alpha: .15),
                                  child: Text(((b['customer_name'] ?? '?') as String).isEmpty
                                      ? '?'
                                      : (b['customer_name'] as String)[0].toUpperCase())),
                          title: Text(b['customer_name'] ?? '-'),
                          subtitle: Text(
                              '${prettyDate(b['date'])} · ${b['time'] ?? ''}\n${b['service_type'] ?? ''} · ${b['package_selected'] ?? ''}',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis),
                          isThreeLine: true,
                          trailing: StatusChip(b['status']),
                          onLongPress: () => setState(() => sel ? _selected.remove(id) : _selected.add(id)),
                          onTap: () async {
                            if (_selected.isNotEmpty) {
                              setState(() => sel ? _selected.remove(id) : _selected.add(id));
                              return;
                            }
                            await Navigator.push(context,
                                MaterialPageRoute(builder: (_) => BookingDetailScreen(bookingId: id)));
                            _load(reset: true);
                          },
                        );
                      },
                    ),
        ),
      ),
    ]);
  }
}
