# Wandershots Admin (Flutter)

A mobile app for the whole admin side of the Wandershots website. It talks only to the Flask site's JSON API at `/api/admin` (see [../ADMIN_API.md](../ADMIN_API.md)). It never connects to MySQL directly.

## What's in it

| Section | Can do |
|---|---|
| Dashboard | revenue, booking counts, customers, low stock, upcoming sessions, latest inquiries |
| Bookings | pending / scheduled / finished / cancelled / archived tabs, search, confirm / finish / cancel (client gets email + SMS), edit, add manual record, deliver gallery photos, archive / restore / delete, re-sync to Google Calendar |
| Calendar | month view with bookings and blocked dates, block a date range, unblock |
| Inquiries | inbox + archive, reply by email, archive, delete |
| Sales | revenue for any date range, 12-month chart, finished bookings with amounts |
| Inventory | add / edit / delete, +/- buttons, long-press to add or remove several, low-stock warnings |
| Portfolio | grid, add / edit with 3 photo slots + extra photos/videos, post or repost to Facebook pages, delete |
| Packages & Pricing | add / edit / delete, image, drag to reorder |
| Website Content | Home, About, Contact, Header, Footer text and images; social & quick links |
| Settings | booking capacity, SMS reminder template, Google Calendar, maintenance mode, gallery cleanup; super admin: notifications, SMSGate (with test SMS), Facebook pages |
| Admin Accounts | super admin: add, edit, change password, delete |
| Phone alerts | popup + 2-second vibration for new bookings, and reminders 1 day and 1 hour before each confirmed session; tap an alert to open the booking. Settings → Phone alerts has on/off switches and a test button. Comes from your own website (`/api/admin/notifications/feed`), no Firebase: checked every minute while the app is open, about every 15 minutes while it is closed. |

Super-admin-only screens are hidden for regular admins, and the server enforces the same rules.

## Run it

```powershell
cd admin_app
flutter pub get
flutter run --dart-define=API_BASE_URL=https://yourdomain.com
```

You can also change the server on the login screen under **Server**. It's remembered on the device.

Testing against Flask on your PC:
- Start Flask: `python main.py` (port 4000).
- Android emulator: use `http://10.0.2.2:4000`.
- Real phone on the same Wi-Fi: use `http://<your PC's LAN IP>:4000`.
- Plain `http://` is blocked by Android in release builds. Use HTTPS for the real server.

## Build for release

```powershell
flutter build apk --release --dart-define=API_BASE_URL=https://yourdomain.com
```

The APK ends up in `build/app/outputs/flutter-apk/app-release.apk`. Before publishing on Google Play, set up a signing key (see [flutter.dev/deployment/android](https://docs.flutter.dev/deployment/android)) and change `applicationId` in `android/app/build.gradle.kts` if you want a different package name.

### If the Android build fails with "Unable to establish loopback connection"

Java can't create its socket file under a temp path that contains a space (like `C:\Users\John Lester\...`). Run this first in the same terminal, then build again:

```powershell
$env:JAVA_TOOL_OPTIONS = "-Djdk.net.unixdomain.tmpdir=C:\Windows\Temp"
```

## How login works

The app sends the username and password to `POST /api/admin/login` and gets back a token that lasts 14 days. The token is stored in the phone's secure storage (Keychain / Android Keystore). When the app opens, it refreshes the token automatically. If the server says the token is expired or the password changed, the app goes back to the login screen. Lockout after 5 wrong passwords and the 15-day email verification work exactly like on the website.
