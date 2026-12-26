# Admin JSON API (for the Flutter app)

Base URL: `https://YOUR-DOMAIN/api/admin` (local: `http://127.0.0.1:4000/api/admin`)

Code: [website/api.py](website/api.py) · Test: `venv\Scripts\python api_smoke_test.py`

## Auth

1. `POST /login` with `{"username": "...", "password": "..."}`
2. Save the returned `token` (Flutter: `flutter_secure_storage`).
3. Send it on every request: `Authorization: Bearer <token>`

Tokens last **14 days**. Call `POST /refresh` to get a new one. Changing the admin's password invalidates all of their old tokens.

Login follows the same rules as the website's `/admin_login`:
| `code` in error | Meaning | What the app should do |
|---|---|---|
| `invalid_credentials` | wrong username/password | show the error message |
| `account_locked` | 5 failed tries; email sent | "Check your email to unlock" |
| `verification_required` | 15-day email check; email sent | "Verify via email, then log in again" |
| `token_expired` / `bad_token` | any request, 401 | go back to the login screen |
| `rate_limited` | 429 | wait and retry |

Every response has `"ok": true` or `"ok": false, "error": "...", "code": "..."`.

## Endpoints

| Method | Path | Body / query | Notes |
|---|---|---|---|
| POST | `/login` | `username`, `password` | → `token`, `user` |
| GET | `/me` | | current admin |
| POST | `/refresh` | | new token |
| GET | `/dashboard` | `?start_date&end_date` | counts, summary, upcoming bookings, recent messages |
| GET | `/sales` | `?start_date&end_date` | finished bookings with `amount`, monthly analytics |
| GET | `/bookings` | `?status=pending\|scheduled\|finished\|cancelled&archived=1&q=&page=&per_page=` | paginated |
| GET | `/bookings/<id>` | | |
| POST | `/bookings` | `customer_name`, `date` (+ other fields, `status`) | manual record, no emails |
| PATCH | `/bookings/<id>` | any of: `customer_name, customer_email, customer_phone, service_type, package_selected, location, map_url, date, time, notes` | syncs Google Calendar |
| POST | `/bookings/<id>/status` | `status`, optional `cancellation_reason` | **emails/SMS the client** on confirm/cancel |
| POST | `/bookings/archive` | `{"ids": [1,2], "archived": true}` | `false` to restore |
| DELETE | `/bookings/<id>` | | only archived bookings |
| GET | `/messages` | `?archived=1` | contact inquiries |
| POST | `/messages/<id>/archive` | `{"archived": true}` | |
| DELETE | `/messages/<id>` | | |
| GET | `/blocked-dates` | | |
| POST | `/blocked-dates` | `start_date`, optional `end_date`, `reason` (YYYY-MM-DD) | |
| DELETE | `/blocked-dates/<id>` | | |
| GET | `/inventory` | | includes `low_stock` flag |
| POST | `/inventory` | `name`, `category`, `quantity`, `min_stock`, `unit` | |
| PATCH | `/inventory/<id>` | same fields | |
| POST | `/inventory/<id>/adjust` | `{"delta": -1}` | never below 0 |
| DELETE | `/inventory/<id>` | | |
| GET | `/packages` | | |
| POST / PATCH | `/packages`, `/packages/<id>` | `name, description, price, package_type, order` | no image upload yet |
| DELETE | `/packages/<id>` | | |
| GET | `/portfolio` | | includes full `image_urls` |
| DELETE | `/portfolio/<id>` | | also deletes the Facebook post |
| GET | `/portfolio/<id>` | | slots, extra media, Facebook pages |
| GET | `/portfolio/fb-pages` | | configured Facebook pages |
| POST | `/portfolio` | multipart: `title`, `description`, `category`, `link`, `image_file` (required), `image_file_2`, `image_file_3`, `extra_media`×n, `post_to_fb`×n | posts to Facebook in background |
| POST | `/portfolio/<id>` | multipart: same (all optional) + `delete_extra_media`×n | updates/reposts on Facebook |
| POST | `/packages/<id>/image` | multipart `file` | |
| POST | `/packages/reorder` | `{"order": [ids…]}` | |
| POST | `/bookings/<id>/gallery` | multipart `gallery_images`×n (JPG/PNG) | Google Drive upload + client email, in background |
| GET | `/calendar` | `?start=&end=` | bookings + blocked dates in range |
| GET | `/notifications/feed` | `?after_id=N` (omit on a phone's first check) | phone alerts: `latest_id`, `new_bookings` (id > N), `upcoming` scheduled sessions (next 8 days, `start` = local wall time) |
| GET / PUT | `/cms/<home\|about\|contact\|header\|footer>` | `{"key": "text"}` | same setting keys as the website CMS |
| POST | `/cms/<section>/image/<key>` | multipart `file` | |
| GET | `/links` | | social + quick links |
| POST / DELETE | `/links/social`, `/links/social/<id>` | `platform`, `url` | |
| POST / DELETE | `/links/quick`, `/links/quick/<id>` | `name`, `url` | |
| GET / PUT | `/settings/capacity` | `global_am_limit`, `global_pm_limit`, `services: [{service, am, pm}]` | |
| GET / PUT | `/settings/sms-template` | `template` | |
| GET / PUT | `/settings/notifications` | `notification_email`, `reminder_hours`, `admin_phone` | super admin |
| GET / PUT | `/settings/smsgate` | `smsgate_name`, `smsgate_url`, `smsgate_username`, `smsgate_password` | super admin |
| POST | `/settings/smsgate/test` | `phone` | super admin |
| GET / PUT | `/settings/facebook` | `pages: [{index, name, page_id, access_token}]` | super admin |
| GET / PUT | `/settings/maintenance` | `enabled` | PUT: super admin |
| POST | `/system/cleanup-galleries` | | deletes expired Drive galleries |
| GET | `/google-calendar/status` | | includes `connect_url` (opens the website) |
| POST | `/google-calendar/sync`, `/google-calendar/disconnect`, `/google-calendar/retry-booking/<id>` | | |
| POST / PATCH / DELETE | `/admins`, `/admins/<id>` | `username`, `email`, `first_name`, `role`, `password` | super admin |

**Still website-only:**
- **Database backup/restore**: it downloads or uploads a whole `.sql` file. Restoring from a phone is risky, and Hostinger's hPanel already keeps backups.
- **Admin APK upload**: a desktop task.
- **Connecting a Google account**: Google's sign-in has to run in a browser. The app's "Connect in browser" button opens the website for this. Status, sync and disconnect all work from the app.
- **CSV exports**: the app shows the same data on screen.

## Flutter example

```dart
const baseUrl = 'https://YOUR-DOMAIN/api/admin';

Future<String> login(String u, String p) async {
  final r = await http.post(Uri.parse('$baseUrl/login'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'username': u, 'password': p}));
  final data = jsonDecode(r.body);
  if (data['ok'] != true) throw Exception(data['error']);
  return data['token'];
}

Future<List> pendingBookings(String token) async {
  final r = await http.get(Uri.parse('$baseUrl/bookings?status=pending'),
      headers: {'Authorization': 'Bearer $token'});
  return jsonDecode(r.body)['bookings'];
}
```

## Hostinger checklist

- The API must be served over **HTTPS**, because the token is sent with every request. On a Hostinger VPS: gunicorn → Nginx → Let's Encrypt (`certbot --nginx`).
- `FLASK_SECRET_KEY` must be set to a long random value on the server. Tokens are signed with it, so changing it logs everyone out of the app.
- Testing from a phone against your PC: run Flask on `0.0.0.0:4000` and use your PC's LAN IP. On the Android emulator, use `10.0.2.2:4000`. Plain `http://` needs `android:usesCleartextTraffic="true"`, which you should use in debug builds only.
- Only for Flutter **web**: add CORS (`flask-cors`) limited to `/api/admin/*`. Mobile apps don't need it.

## Going live on Hostinger

1. Upload the changed files to the site on Hostinger: `website/api.py` (new) and `website/__init__.py` (registers it). Then restart the Python app (VPS: `sudo systemctl restart <your-gunicorn-service>`).
2. Check it: open `https://YOUR-DOMAIN/api/admin/me` in a browser. You should see `{"ok": false, "code": "no_token", ...}` (JSON, not a 404 page).
3. Build the app for your domain and install it on the phone (Android):
   `flutter build apk --release --dart-define=API_BASE_URL=https://YOUR-DOMAIN`
   The APK is `admin_app\build\app\outputs\flutter-apk\app-release.apk`. You can also change the server on the app's login screen.
4. Log in with an admin account from the live site. Allow notifications when asked. Use **Settings → Phone alerts → Send test alert** to check the popup and the 2-second vibration.

Phone alerts need no Firebase: the app polls `/notifications/feed` every minute while open, and Android runs a background check about every 15 minutes while it is closed. Session reminders (1 day and 1 hour before each *scheduled* booking) are set on the phone, so they arrive on time.
