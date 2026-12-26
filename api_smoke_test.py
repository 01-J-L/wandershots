"""Smoke test for the Flutter admin JSON API (website/api.py).

Runs against a throwaway SQLite database:  venv\\Scripts\\python api_smoke_test.py
"""
import os
import tempfile

db_path = os.path.join(tempfile.mkdtemp(), 'api_test.db')
os.environ['DATABASE_URL'] = 'sqlite:///' + db_path.replace('\\', '/')
os.environ['DISABLE_SCHEDULER'] = '1'
os.environ['DISABLE_CALENDAR_BACKGROUND_THREADS'] = '1'
os.environ['SESSION_COOKIE_SECURE'] = '0'
os.environ['FLASK_SECRET_KEY'] = 'test-secret-do-not-use-in-production'
os.environ.setdefault('GROQ_API_KEY', 'sk-test-key-not-real')

from unittest import mock  # noqa: E402

from website import create_app  # noqa: E402

app = create_app()
c = app.test_client()
failures = []


def check(name, cond, detail=''):
    print(('PASS ' if cond else 'FAIL ') + name + (f'  -> {detail}' if not cond else ''))
    if not cond:
        failures.append(name)


# --- auth ---
r = c.get('/api/admin/me')
check('no token -> 401 json', r.status_code == 401 and r.is_json, r.data[:200])
r = c.post('/api/admin/login', json={'username': 'superadmin', 'password': 'wrong'})
check('bad password -> 401', r.status_code == 401 and r.get_json()['code'] == 'invalid_credentials')
r = c.post('/api/admin/login', json={'username': 'superadmin', 'password': 'admin123'})
check('login ok', r.status_code == 200 and r.get_json().get('token'), r.data[:200])
token = r.get_json()['token']
H = {'Authorization': f'Bearer {token}'}
check('me', c.get('/api/admin/me', headers=H).get_json()['user']['role'] == 'super_admin')
check('tampered token -> 401', c.get('/api/admin/me', headers={'Authorization': 'Bearer x' + token}).status_code == 401)
check('refresh', bool(c.post('/api/admin/refresh', headers=H).get_json().get('token')))

# --- bookings ---
r = c.post('/api/admin/bookings', headers=H, json={
    'customer_name': 'Juan Test', 'customer_email': 'juan@example.test', 'customer_phone': '09170000000',
    'service_type': 'Wedding', 'package_selected': 'Gold - P15,000', 'date': '2099-02-14', 'time': '10:00',
    'status': 'pending'})
check('create booking', r.status_code == 201, r.data[:300])
bid = r.get_json()['booking']['id']
r = c.get('/api/admin/bookings?status=pending', headers=H)
check('list pending', any(b['id'] == bid for b in r.get_json()['bookings']))
r = c.patch(f'/api/admin/bookings/{bid}', headers=H, json={'location': 'Manila'})
check('edit booking', r.get_json()['booking']['location'] == 'Manila')

with mock.patch('website.views.async_send_client_email') as confirm_mail:
    r = c.post(f'/api/admin/bookings/{bid}/status', headers=H, json={'status': 'scheduled'})
check('confirm booking notifies client', r.get_json()['client_notified'] and confirm_mail.called, r.data[:300])

# --- phone notifications feed ---
f = c.get('/api/admin/notifications/feed', headers=H).get_json()
check('feed first sync: latest id, nothing new', f['latest_id'] >= bid and f['new_bookings'] == [], f)
f = c.get(f'/api/admin/notifications/feed?after_id={bid - 1}', headers=H).get_json()
check('feed reports new booking', [b['id'] for b in f['new_bookings']] == [bid], f)
from datetime import date as _d, timedelta as _td  # noqa: E402
tomorrow = (_d.today() + _td(days=1)).isoformat()
r = c.post('/api/admin/bookings', headers=H, json={
    'customer_name': 'Ana Soon', 'service_type': 'Portrait', 'date': tomorrow, 'time': '2:30 PM',
    'status': 'scheduled'})
soon = r.get_json()['booking']['id']
f = c.get(f'/api/admin/notifications/feed?after_id={soon}', headers=H).get_json()
up = [u for u in f['upcoming'] if u['id'] == soon]
check('feed lists upcoming session for reminders', up and up[0]['start'] == f'{tomorrow}T14:30:00', f)
check('feed needs token', c.get('/api/admin/notifications/feed').status_code == 401)
c.post('/api/admin/bookings/archive', headers=H, json={'ids': [soon]})
c.delete(f'/api/admin/bookings/{soon}', headers=H)
r = c.post(f'/api/admin/bookings/{bid}/status', headers=H, json={'status': 'bogus'})
check('bad status -> 400', r.status_code == 400)
check('delete unarchived -> 409', c.delete(f'/api/admin/bookings/{bid}', headers=H).status_code == 409)
r = c.post('/api/admin/bookings/archive', headers=H, json={'ids': [bid]})
check('archive', r.get_json()['updated'] == 1)
check('delete archived', c.delete(f'/api/admin/bookings/{bid}', headers=H).status_code == 200)
check('404 is json', c.get(f'/api/admin/bookings/{bid}', headers=H).is_json)

# --- dashboard / sales ---
r = c.get('/api/admin/dashboard', headers=H)
check('dashboard', r.status_code == 200 and 'summary' in r.get_json(), r.data[:300])
r = c.get('/api/admin/sales', headers=H)
check('sales', r.status_code == 200 and 'total_revenue' in r.get_json(), r.data[:300])

# --- blocked dates ---
r = c.post('/api/admin/blocked-dates', headers=H, json={'start_date': '2099-03-01', 'end_date': '2099-03-03'})
check('block 3 days', r.get_json().get('added') == 3, r.data[:200])
blocks = c.get('/api/admin/blocked-dates', headers=H).get_json()['blocked_dates']
check('unblock', c.delete(f"/api/admin/blocked-dates/{blocks[0]['id']}", headers=H).status_code == 200)

# --- inventory ---
r = c.post('/api/admin/inventory', headers=H, json={'name': 'SD Card', 'quantity': 2, 'min_stock': 3})
check('add inventory', r.status_code == 201 and r.get_json()['item']['low_stock'], r.data[:200])
iid = r.get_json()['item']['id']
r = c.post(f'/api/admin/inventory/{iid}/adjust', headers=H, json={'delta': -10})
check('adjust never below 0', r.get_json()['item']['quantity'] == 0)
check('bad quantity -> 400', c.patch(f'/api/admin/inventory/{iid}', headers=H, json={'quantity': -1}).status_code == 400)
check('delete inventory', c.delete(f'/api/admin/inventory/{iid}', headers=H).status_code == 200)

# --- packages / portfolio / messages / admins ---
r = c.post('/api/admin/packages', headers=H, json={'name': 'Basic', 'price': '5000', 'package_type': 'Wedding'})
check('add package', r.status_code == 201, r.data[:200])
pid = r.get_json()['package']['id']
check('edit package', c.patch(f'/api/admin/packages/{pid}', headers=H, json={'price': '6000'}).get_json()['package']['price'] == '6000')
check('delete package', c.delete(f'/api/admin/packages/{pid}', headers=H).status_code == 200)
check('portfolio list', c.get('/api/admin/portfolio', headers=H).status_code == 200)
check('messages list', c.get('/api/admin/messages', headers=H).status_code == 200)
check('admins list (super)', c.get('/api/admin/admins', headers=H).status_code == 200)

# --- CMS ---
import io  # noqa: E402

r = c.get('/api/admin/cms/home', headers=H)
check('cms get', r.status_code == 200 and 'home_hero_title' in r.get_json()['text'], r.data[:200])
r = c.put('/api/admin/cms/home', headers=H, json={'home_hero_title': 'Hello from Flutter'})
check('cms save', c.get('/api/admin/cms/home', headers=H).get_json()['text']['home_hero_title'] == 'Hello from Flutter')
check('cms unknown section 404 json', c.get('/api/admin/cms/nope', headers=H).status_code == 404)
PNG = (b'\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89'
       b'\x00\x00\x00\rIDATx\x9cc\xf8\x0f\x00\x00\x01\x01\x00\x05\x18\xd8N\x00\x00\x00\x00IEND\xaeB`\x82')
made_files = []


def png(name='api_test_upload.png'):
    return (io.BytesIO(PNG), name)


r = c.post('/api/admin/cms/header/image/header_logo_image', headers=H,
           data={'file': png()}, content_type='multipart/form-data')
check('cms image upload', r.status_code == 200 and r.get_json()['url'].endswith('.png'), r.data[:200])
if r.status_code == 200:
    made_files.append(r.get_json()['value'])

# --- links ---
r = c.post('/api/admin/links/social', headers=H, json={'platform': 'Facebook', 'url': 'https://fb.example.test'})
check('add social link', r.status_code == 201, r.data[:200])
sid = r.get_json()['id']
r = c.post('/api/admin/links/quick', headers=H, json={'name': 'Book', 'url': '/book'})
qid = r.get_json()['id']
check('duplicate quick link 409', c.post('/api/admin/links/quick', headers=H, json={'name': 'Book', 'url': '/x'}).status_code == 409)
check('list links', len(c.get('/api/admin/links', headers=H).get_json()['social']) >= 1)
check('delete links', c.delete(f'/api/admin/links/social/{sid}', headers=H).status_code == 200
      and c.delete(f'/api/admin/links/quick/{qid}', headers=H).status_code == 200)

# --- portfolio add / edit ---
r = c.post('/api/admin/portfolio', headers=H, content_type='multipart/form-data',
           data={'title': 'Test Wedding', 'category': 'Wedding', 'image_file': png(),
                 'extra_media': [png(), png()]})
check('portfolio add', r.status_code == 201 and len(r.get_json()['item']['extra_media']) == 2, r.data[:300])
item = r.get_json()['item']
made_files += [item['slots']['image_file']] + [e['filename'] for e in item['extra_media']]
r = c.post(f"/api/admin/portfolio/{item['id']}", headers=H, content_type='multipart/form-data',
           data={'title': 'Edited', 'delete_extra_media': item['extra_media'][0]['filename']})
check('portfolio edit', r.get_json()['item']['title'] == 'Edited' and len(r.get_json()['item']['extra_media']) == 1,
      r.data[:300])
check('portfolio missing image 400', c.post('/api/admin/portfolio', headers=H, content_type='multipart/form-data',
                                            data={'title': 'x'}).status_code == 400)
check('portfolio delete', c.delete(f"/api/admin/portfolio/{item['id']}", headers=H).status_code == 200)

# --- package image + reorder ---
p1 = c.post('/api/admin/packages', headers=H, json={'name': 'A', 'price': '1'}).get_json()['package']['id']
p2 = c.post('/api/admin/packages', headers=H, json={'name': 'B', 'price': '2'}).get_json()['package']['id']
r = c.post(f'/api/admin/packages/{p1}/image', headers=H, data={'file': png()}, content_type='multipart/form-data')
check('package image', r.status_code == 200, r.data[:200])
if r.status_code == 200:
    made_files.append(r.get_json()['package']['image_filename'])
c.post('/api/admin/packages/reorder', headers=H, json={'order': [p2, p1]})
order = [p['id'] for p in sorted(c.get('/api/admin/packages', headers=H).get_json()['packages'], key=lambda p: p['order'])]
check('package reorder', order[:2] == [p2, p1], order)

# --- gallery ---
bid2 = c.post('/api/admin/bookings', headers=H, json={'customer_name': 'Gal', 'date': '2099-05-05'}).get_json()['booking']['id']
with mock.patch('website.views.process_gallery_upload') as gal:
    r = c.post(f'/api/admin/bookings/{bid2}/gallery', headers=H, content_type='multipart/form-data',
               data={'gallery_images': [png('a.png'), png('b.png')]})
    import time; time.sleep(0.3)  # noqa: E401,E702
check('gallery queued', r.status_code == 200 and r.get_json()['queued'] == 2 and gal.called, r.data[:200])
if gal.called:
    for path, _ in gal.call_args[0][2]:
        os.remove(path)

# --- calendar & settings ---
r = c.get('/api/admin/calendar?start=2099-01-01&end=2099-12-31', headers=H)
check('calendar', any(b['id'] == bid2 for b in r.get_json()['bookings']), r.data[:200])
r = c.put('/api/admin/settings/capacity', headers=H, json={'global_am_limit': '3',
          'services': [{'service': 'Photobooth', 'pm': '5'}]})
cap = r.get_json()
check('capacity save', cap['global_am_limit'] == '3' and
      next(s for s in cap['services'] if s['service'] == 'Photobooth')['pm'] == '5', r.data[:300])
with app.app_context():
    from website.models import SiteSetting
    check('capacity uses booking key', SiteSetting.query.filter_by(setting_key='limit_pm_photobooth').first().setting_value == '5')
check('sms template', c.put('/api/admin/settings/sms-template', headers=H, json={'template': 'Hi {customer}'})
      .get_json()['template'] == 'Hi {customer}')
check('notifications', c.put('/api/admin/settings/notifications', headers=H, json={'reminder_hours': '12'})
      .get_json()['reminder_hours'] == '12')
check('smsgate', c.put('/api/admin/settings/smsgate', headers=H, json={'smsgate_username': 'u'})
      .get_json()['smsgate_username'] == 'u')
check('facebook', c.put('/api/admin/settings/facebook', headers=H, json={'pages': [{'index': 2, 'name': 'Page Two'}]})
      .get_json()['pages'][1]['name'] == 'Page Two')
check('maintenance on', c.put('/api/admin/settings/maintenance', headers=H, json={'enabled': True}).get_json()['enabled'])
check('api works in maintenance', c.get('/api/admin/me', headers=H).status_code == 200)
check('maintenance off', not c.put('/api/admin/settings/maintenance', headers=H, json={'enabled': False}).get_json()['enabled'])
check('gcal status', c.get('/api/admin/google-calendar/status', headers=H).get_json()['status']['connected'] is False)
check('gcal sync not connected 409', c.post('/api/admin/google-calendar/sync', headers=H).status_code == 409)

# --- admin accounts ---
r = c.post('/api/admin/admins', headers=H, json={'username': 'staff1', 'password': 'secret12', 'role': 'admin'})
check('create admin', r.status_code == 201, r.data[:200])
aid = r.get_json()['admin']['id']
check('duplicate admin 409', c.post('/api/admin/admins', headers=H, json={'username': 'staff1', 'password': 'secret12'}).status_code == 409)
r = c.post('/api/admin/login', json={'username': 'staff1', 'password': 'secret12'})
check('staff can log in', r.status_code == 200, r.data[:200])
SH = {'Authorization': 'Bearer ' + r.get_json().get('token', '')}
check('staff blocked from super-only', c.get('/api/admin/settings/smsgate', headers=SH).status_code == 403)
c.patch(f'/api/admin/admins/{aid}', headers=H, json={'password': 'changed99'})
check('password change kills old token', c.get('/api/admin/me', headers=SH).status_code == 401)
me_id = c.get('/api/admin/me', headers=H).get_json()['user']['id']
check('cannot delete self', c.delete(f'/api/admin/admins/{me_id}', headers=H).status_code == 400)
check('delete admin', c.delete(f'/api/admin/admins/{aid}', headers=H).status_code == 200)

for f in set(filter(None, made_files)):
    p = os.path.join('website', 'static', 'images', f)
    if os.path.exists(p):
        os.remove(p)

# --- website still works ---
check('website home still 200', c.get('/').status_code == 200)

print('\n' + ('ALL PASSED' if not failures else f'{len(failures)} FAILED: {failures}'))
raise SystemExit(1 if failures else 0)
