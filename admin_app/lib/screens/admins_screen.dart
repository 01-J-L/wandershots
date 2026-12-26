import 'package:flutter/material.dart';

import '../api/api_client.dart';
import '../widgets/common.dart';

class AdminsScreen extends StatelessWidget {
  const AdminsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final view = GlobalKey<AsyncViewState<List<Map<String, dynamic>>>>();
    Future<void> edit([Map<String, dynamic>? u]) async {
      final saved = await showDialog<bool>(context: context, builder: (_) => _AdminDialog(user: u));
      if (saved == true) view.currentState?.reload();
    }

    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
          onPressed: () => edit(), icon: const Icon(Icons.person_add), label: const Text('Add admin')),
      body: AsyncView<List<Map<String, dynamic>>>(
        key: view,
        loader: () async => List<Map<String, dynamic>>.from((await api.get('/admins'))['admins']),
        builder: (context, users, reload) => ListView(children: [
          for (final u in users)
            ListTile(
              leading: CircleAvatar(
                  child: Icon(u['role'] == 'super_admin' ? Icons.admin_panel_settings : Icons.person)),
              title: Text('${u['first_name'] ?? u['username']}${u['id'] == api.user?['id'] ? ' (you)' : ''}'),
              subtitle: Text('@${u['username']} · ${u['email'] ?? 'no email'}\n'
                  '${u['role'] == 'super_admin' ? 'Super admin' : 'Admin'}'),
              isThreeLine: true,
              onTap: () => edit(u),
            ),
        ]),
      ),
    );
  }
}

class _AdminDialog extends StatefulWidget {
  const _AdminDialog({this.user});
  final Map<String, dynamic>? user;

  @override
  State<_AdminDialog> createState() => _AdminDialogState();
}

class _AdminDialogState extends State<_AdminDialog> {
  late final _username = TextEditingController(text: widget.user?['username'] ?? '');
  late final _email = TextEditingController(text: widget.user?['email'] ?? '');
  late final _name = TextEditingController(text: widget.user?['first_name'] ?? '');
  final _password = TextEditingController();
  late String _role = widget.user?['role'] ?? 'admin';

  bool get _editing => widget.user != null;
  bool get _isSelf => widget.user?['id'] == api.user?['id'];

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(_editing ? 'Edit admin' : 'Add admin'),
      content: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: _username, decoration: const InputDecoration(labelText: 'Username')),
          TextField(controller: _name, decoration: const InputDecoration(labelText: 'First name')),
          TextField(
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(
                  labelText: 'Email', helperText: 'Used for account unlock and 15-day verification')),
          TextField(
              controller: _password,
              obscureText: true,
              decoration: InputDecoration(
                  labelText: _editing ? 'New password (leave blank to keep)' : 'Password (min 6 characters)')),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: _role,
            decoration: const InputDecoration(labelText: 'Role'),
            items: const [
              DropdownMenuItem(value: 'admin', child: Text('Admin')),
              DropdownMenuItem(value: 'super_admin', child: Text('Super admin')),
            ],
            onChanged: _isSelf ? null : (v) => setState(() => _role = v ?? 'admin'),
          ),
        ]),
      ),
      actions: [
        if (_editing && !_isSelf)
          TextButton(
            onPressed: () async {
              if (!await confirm(context, 'Delete admin?', 'Delete @${widget.user!['username']}? This cannot be undone.',
                  action: 'Delete', destructive: true)) {
                return;
              }
              if (!context.mounted) return;
              final r = await guard(context, () => api.delete('/admins/${widget.user!['id']}'), success: 'Admin deleted.');
              if (r != null && context.mounted) Navigator.pop(context, true);
            },
            child: Text('Delete', style: TextStyle(color: Theme.of(context).colorScheme.error)),
          ),
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () async {
            final body = {
              'username': _username.text.trim(),
              'first_name': _name.text.trim(),
              'email': _email.text.trim(),
              'role': _role,
              if (_password.text.isNotEmpty) 'password': _password.text,
            };
            final r = await guard(
                context,
                () => _editing
                    ? api.patch('/admins/${widget.user!['id']}', body: body)
                    : api.post('/admins', body: body),
                success: 'Saved.');
            if (r != null && context.mounted) {
              // Changing your own password invalidates your token; you'll be sent to login.
              Navigator.pop(context, true);
            }
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}
