import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:url_launcher/url_launcher.dart';

import '../api/api_client.dart';
import '../widgets/common.dart';
import 'booking_form_screen.dart';

class BookingDetailScreen extends StatefulWidget {
  const BookingDetailScreen({super.key, required this.bookingId});
  final int bookingId;

  @override
  State<BookingDetailScreen> createState() => _BookingDetailScreenState();
}

class _BookingDetailScreenState extends State<BookingDetailScreen> {
  final _view = GlobalKey<AsyncViewState<Map<String, dynamic>>>();

  Future<Map<String, dynamic>> _load() async =>
      Map<String, dynamic>.from((await api.get('/bookings/${widget.bookingId}'))['booking']);

  Future<void> _setStatus(Map<String, dynamic> b, String status) async {
    String? reason;
    if (status == 'cancelled') {
      reason = await promptText(context, 'Cancel booking',
          label: 'Reason (sent to the client)', maxLines: 3);
      if (reason == null) return;
    } else if (status == 'scheduled') {
      if (!await confirm(context, 'Confirm booking?',
          '${b['customer_name']} will get a confirmation email/SMS.',
          action: 'Confirm')) {
        return;
      }
    }
    if (!mounted) return;
    final r = await guard(
        context,
        () => api.post('/bookings/${b['id']}/status',
            body: {'status': status, 'cancellation_reason': ?reason}));
    if (r != null && mounted) {
      toast(context, r['client_notified'] == true ? 'Updated. Client notified.' : 'Status updated.');
      _view.currentState?.reload();
    }
  }

  Future<void> _deliverGallery(Map<String, dynamic> b) async {
    final files = await ImagePicker().pickMultiImage(imageQuality: 95);
    if (files.isEmpty || !mounted) return;
    if (!await confirm(context, 'Deliver ${files.length} photo(s)?',
        'They will be uploaded to Google Drive and ${b['customer_name']} will get an email with the link.',
        action: 'Upload')) {
      return;
    }
    if (!mounted) return;
    toast(context, 'Uploading ${files.length} photo(s)…');
    await guard(
        context,
        () => api.multipart('/bookings/${b['id']}/gallery',
            files: [for (final f in files) UploadFile('gallery_images', f)]),
        success: 'Upload started. The client will be emailed when it is ready.');
  }

  Future<void> _archive(Map<String, dynamic> b) async {
    final archived = b['is_archived'] == true;
    final r = await guard(
        context, () => api.post('/bookings/archive', body: {'ids': [b['id']], 'archived': !archived}),
        success: archived ? 'Restored from archive.' : 'Archived.');
    if (r != null) _view.currentState?.reload();
  }

  Future<void> _delete(Map<String, dynamic> b) async {
    if (!await confirm(context, 'Delete booking?', 'This permanently deletes it. It cannot be undone.',
        action: 'Delete', destructive: true)) {
      return;
    }
    if (!mounted) return;
    final r = await guard(context, () => api.delete('/bookings/${b['id']}'));
    if (r != null && mounted) Navigator.pop(context, true);
  }

  Future<void> _open(String url) async {
    final uri = Uri.tryParse(url);
    if (uri != null) await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Booking')),
      body: AsyncView<Map<String, dynamic>>(
        key: _view,
        loader: _load,
        builder: (context, b, reload) {
          final status = b['status'] as String?;
          Widget row(IconData icon, String label, String? value, {VoidCallback? onTap}) => ListTile(
                dense: true,
                leading: Icon(icon),
                title: Text(label),
                subtitle: Text((value == null || value.isEmpty) ? '-' : value),
                onTap: (value == null || value.isEmpty) ? null : onTap,
              );
          return ListView(padding: const EdgeInsets.only(bottom: 32), children: [
            ListTile(
              title: Text(b['customer_name'] ?? '-', style: Theme.of(context).textTheme.titleLarge),
              subtitle: Text('Booking #${b['id']} · created ${prettyDateTime(b['created_at'])}'),
              trailing: StatusChip(status),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Wrap(spacing: 8, runSpacing: 8, children: [
                if (status != 'scheduled')
                  FilledButton.icon(
                      icon: const Icon(Icons.check),
                      label: const Text('Confirm'),
                      onPressed: () => _setStatus(b, 'scheduled')),
                if (status != 'finished')
                  FilledButton.tonalIcon(
                      icon: const Icon(Icons.task_alt),
                      label: const Text('Mark finished'),
                      onPressed: () => _setStatus(b, 'finished')),
                if (status != 'pending')
                  OutlinedButton.icon(
                      icon: const Icon(Icons.hourglass_top),
                      label: const Text('Back to pending'),
                      onPressed: () => _setStatus(b, 'pending')),
                if (status != 'cancelled')
                  OutlinedButton.icon(
                      icon: const Icon(Icons.cancel_outlined),
                      label: const Text('Cancel'),
                      onPressed: () => _setStatus(b, 'cancelled')),
              ]),
            ),
            const SectionTitle('Client'),
            row(Icons.email_outlined, 'Email', b['customer_email'],
                onTap: () => _open('mailto:${b['customer_email']}')),
            row(Icons.phone_outlined, 'Phone', b['customer_phone'],
                onTap: () => _open('tel:${b['customer_phone']}')),
            const SectionTitle('Session'),
            row(Icons.event, 'Date & time', '${prettyDate(b['date'])} · ${b['time'] ?? ''}'),
            row(Icons.camera_alt_outlined, 'Service', b['service_type']),
            row(Icons.sell_outlined, 'Package', b['package_selected']),
            row(Icons.place_outlined, 'Location', b['location'],
                onTap: () => _open((b['map_url'] as String?)?.isNotEmpty == true
                    ? b['map_url']
                    : 'https://maps.google.com/?q=${Uri.encodeComponent(b['location'] ?? '')}')),
            row(Icons.notes, 'Notes', b['notes']),
            if (status == 'cancelled') row(Icons.info_outline, 'Cancellation reason', b['cancellation_reason']),
            const SectionTitle('Gallery'),
            row(Icons.photo_library_outlined, 'Gallery link', b['gallery_link'],
                onTap: () => _open(b['gallery_link'])),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: FilledButton.tonalIcon(
                icon: const Icon(Icons.cloud_upload_outlined),
                label: const Text('Deliver gallery photos'),
                onPressed: () => _deliverGallery(b),
              ),
            ),
            const SectionTitle('Actions'),
            ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: const Text('Edit details'),
              onTap: () async {
                final saved = await Navigator.push<bool>(
                    context, MaterialPageRoute(builder: (_) => BookingFormScreen(booking: b)));
                if (saved == true) reload();
              },
            ),
            ListTile(
              leading: const Icon(Icons.sync),
              title: const Text('Re-sync to Google Calendar'),
              onTap: () => guard(context, () => api.post('/google-calendar/retry-booking/${b['id']}'),
                  success: 'Queued for Google Calendar sync.'),
            ),
            ListTile(
              leading: Icon(b['is_archived'] == true ? Icons.unarchive_outlined : Icons.archive_outlined),
              title: Text(b['is_archived'] == true ? 'Restore from archive' : 'Archive'),
              onTap: () => _archive(b),
            ),
            if (b['is_archived'] == true)
              ListTile(
                leading: Icon(Icons.delete_forever, color: Theme.of(context).colorScheme.error),
                title: Text('Delete permanently', style: TextStyle(color: Theme.of(context).colorScheme.error)),
                onTap: () => _delete(b),
              ),
          ]);
        },
      ),
    );
  }
}
