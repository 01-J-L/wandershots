"""JSON API for the Flutter admin app.

Every route lives under /api/admin and returns JSON. Authentication uses a
signed bearer token (``Authorization: Bearer <token>``) obtained from
``POST /api/admin/login``. Tokens are signed with FLASK_SECRET_KEY and embed a
fingerprint of the user's password hash, so changing the password invalidates
every token that was issued before.
"""

from __future__ import annotations

import hashlib
import threading
from datetime import datetime, timedelta
from functools import wraps

from flask import Blueprint, current_app, g, jsonify, request
from itsdangerous import BadSignature, SignatureExpired, URLSafeTimedSerializer
from sqlalchemy import distinct, func
from werkzeug.exceptions import HTTPException
from werkzeug.security import check_password_hash

from . import db, limiter
from .models import (BlockedDate, Booking, ContactMessage, InventoryItem, PortfolioItem,
                     ServicePackage, User)
from .security import ADMIN_ROLES

api = Blueprint('api', __name__)

TOKEN_SALT = 'admin-api-token'
TOKEN_MAX_AGE = int(timedelta(days=14).total_seconds())
BOOKING_STATUSES = ('pending', 'scheduled', 'finished', 'cancelled')


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------

def error(message, status=400, code=None):
    payload = {'ok': False, 'error': message}
    if code:
        payload['code'] = code
    return jsonify(payload), status


def iso(value):
    return value.isoformat() if value else None


def _serializer():
    return URLSafeTimedSerializer(current_app.config['SECRET_KEY'], salt=TOKEN_SALT)


def _password_fingerprint(user):
    return hashlib.sha256((user.password or '').encode()).hexdigest()[:16]


def issue_token(user):
    return _serializer().dumps({'uid': user.id, 'pw': _password_fingerprint(user)})


def body():
    """Accept JSON or form-encoded bodies."""
    return request.get_json(silent=True) or request.form.to_dict() or {}


def token_required(view):
    @wraps(view)
    def wrapped(*args, **kwargs):
        header = request.headers.get('Authorization', '')
        if not header.startswith('Bearer '):
            return error('Missing bearer token.', 401, 'no_token')
        try:
            data = _serializer().loads(header[7:].strip(), max_age=TOKEN_MAX_AGE)
        except SignatureExpired:
            return error('Session expired. Please log in again.', 401, 'token_expired')
        except BadSignature:
            return error('Invalid token.', 401, 'bad_token')

        user = db.session.get(User, data.get('uid'))
        if not user or user.role not in ADMIN_ROLES or data.get('pw') != _password_fingerprint(user):
            return error('Invalid token.', 401, 'bad_token')
        g.api_user = user
        return view(*args, **kwargs)
    return wrapped


def super_admin_required(view):
    @wraps(view)
    def wrapped(*args, **kwargs):
        if g.api_user.role != 'super_admin':
            return error('Super admin only.', 403, 'forbidden')
        return view(*args, **kwargs)
    return wrapped


def _int(value, default=None):
    try:
        return int(value)
    except (TypeError, ValueError):
        return default


def handle_http_error(e):
    if e.code == 429:
        return error('Too many requests. Please wait and try again.', 429, 'rate_limited')
    return error(e.description or e.name, e.code or 500)


# The app registers HTML error pages per status code, and Flask prefers code-specific
# handlers over class-based ones, so the API registers its JSON handler per code too.
api.register_error_handler(HTTPException, handle_http_error)
for _code in (400, 401, 403, 404, 405, 408, 413, 429, 500, 502, 503, 504):
    api.register_error_handler(_code, handle_http_error)


@api.errorhandler(Exception)
def handle_unexpected(e):
    if isinstance(e, HTTPException):
        return handle_http_error(e)
    db.session.rollback()
    current_app.logger.exception('Admin API error')
    return error('Server error.', 500, 'server_error')


# ---------------------------------------------------------------------------
# Serializers
# ---------------------------------------------------------------------------

def user_json(u):
    return {'id': u.id, 'username': u.username, 'email': u.email,
            'first_name': u.first_name, 'phone': u.phone, 'role': u.role}


def booking_json(b):
    return {
        'id': b.id, 'user_id': b.user_id,
        'customer_name': b.customer_name, 'customer_email': b.customer_email,
        'customer_phone': b.customer_phone, 'location': b.location, 'map_url': b.map_url,
        'service_type': b.service_type, 'package_selected': b.package_selected,
        'date': b.date, 'time': b.time, 'notes': b.notes, 'status': b.status,
        'cancellation_reason': b.cancellation_reason, 'is_archived': bool(b.is_archived),
        'gallery_link': b.gallery_link, 'created_at': iso(b.created_at),
    }


def message_json(m):
    return {'id': m.id, 'name': m.name, 'email': m.email, 'message': m.message,
            'date': iso(m.date), 'is_archived': bool(m.is_archived)}


def inventory_json(i):
    return {'id': i.id, 'name': i.name, 'category': i.category, 'quantity': i.quantity,
            'min_stock': i.min_stock, 'unit': i.unit, 'low_stock': (i.quantity or 0) <= (i.min_stock or 0),
            'last_updated': iso(i.last_updated)}


def package_json(p):
    return {'id': p.id, 'name': p.name, 'description': p.description, 'price': p.price,
            'package_type': p.package_type, 'image_filename': p.image_filename,
            'order': p.order, 'created_at': iso(p.created_at)}


def portfolio_json(p):
    return {'id': p.id, 'title': p.title, 'description': p.description, 'category': p.category,
            'link': p.link,
            'images': [f for f in (p.image_filename, p.image_filename_2, p.image_filename_3,
                                   p.image_filename_4) if f],
            'has_facebook_post': bool(p.fb_post_id), 'created_at': iso(p.created_at)}


# ---------------------------------------------------------------------------
# Auth
# ---------------------------------------------------------------------------

@api.route('/login', methods=['POST'])
@limiter.limit('10 per minute')
def login():
    """Same rules as the website's /admin_login: lockout after 5 failures and
    email re-verification every 15 days (except super_admin)."""
    from .auth import generate_verification_token, send_verification_email

    data = body()
    username = (data.get('username') or '').strip()
    password = data.get('password') or ''
    if not username or not password:
        return error('Username and password are required.', 400, 'missing_fields')

    user = User.query.filter_by(username=username).first()
    if not user or user.role not in ADMIN_ROLES:
        return error('Login failed. Check your credentials.', 401, 'invalid_credentials')

    if user.role != 'super_admin' and (user.login_attempts or 0) >= 5:
        if user.email:
            send_verification_email(user.email, generate_verification_token(user.email))
        return error('Account locked due to too many failed attempts. A reset link was sent to your email.',
                     403, 'account_locked')

    if not check_password_hash(user.password, password):
        user.login_attempts = (user.login_attempts or 0) + 1
        db.session.commit()
        if user.role != 'super_admin':
            return error(f'Invalid password. {max(0, 5 - user.login_attempts)} attempts left.',
                         401, 'invalid_credentials')
        return error('Invalid password.', 401, 'invalid_credentials')

    user.login_attempts = 0
    db.session.commit()

    if user.role != 'super_admin' and user.last_verified and \
            (datetime.now() - user.last_verified.replace(tzinfo=None)).days >= 15:
        if user.email:
            send_verification_email(user.email, generate_verification_token(user.email))
        return error('For your security, verify your email first. A link was sent to your inbox, '
                     'then log in again.', 403, 'verification_required')

    return jsonify({'ok': True, 'token': issue_token(user), 'expires_in': TOKEN_MAX_AGE,
                    'user': user_json(user)})


@api.route('/me')
@token_required
def me():
    return jsonify({'ok': True, 'user': user_json(g.api_user)})


@api.route('/refresh', methods=['POST'])
@token_required
def refresh():
    return jsonify({'ok': True, 'token': issue_token(g.api_user), 'expires_in': TOKEN_MAX_AGE})


# ---------------------------------------------------------------------------
# Dashboard & sales
# ---------------------------------------------------------------------------

@api.route('/dashboard')
@token_required
def dashboard():
    from .views import auto_finish_past_bookings, extract_price, get_sidebar_counts

    auto_finish_past_bookings(current_app._get_current_object())

    start_date = request.args.get('start_date')
    end_date = request.args.get('end_date')
    query = Booking.query
    if start_date:
        query = query.filter(Booking.date >= start_date)
    if end_date:
        query = query.filter(Booking.date <= end_date)

    finished = query.filter(Booking.status == 'finished').all()
    upcoming = (Booking.query.filter_by(status='scheduled', is_archived=False)
                .filter(Booking.date >= datetime.now().strftime('%Y-%m-%d'))
                .order_by(Booking.date.asc(), Booking.time.asc()).limit(5).all())
    messages = (ContactMessage.query.filter_by(is_archived=False)
                .order_by(ContactMessage.date.desc()).limit(5).all())
    low_stock = InventoryItem.query.filter(InventoryItem.quantity <= InventoryItem.min_stock).count()

    return jsonify({
        'ok': True,
        'counts': get_sidebar_counts(),
        'summary': {
            'total_bookings': query.count(),
            'finished_bookings': len(finished),
            'pending_bookings': query.filter(Booking.status == 'pending').count(),
            'total_revenue': sum(extract_price(b.package_selected) for b in finished),
            'total_customers': db.session.query(func.count(distinct(Booking.user_id))).scalar() or 0,
            'unread_messages': ContactMessage.query.filter_by(is_archived=False).count(),
            'low_stock_items': low_stock,
        },
        'upcoming_bookings': [booking_json(b) for b in upcoming],
        'recent_messages': [message_json(m) for m in messages],
    })


@api.route('/sales')
@token_required
def sales():
    from .views import extract_price, get_revenue_analytics

    start_date = request.args.get('start_date')
    end_date = request.args.get('end_date')
    query = Booking.query.filter(Booking.status == 'finished')
    if start_date:
        query = query.filter(Booking.date >= start_date)
    if end_date:
        query = query.filter(Booking.date <= end_date)
    rows = query.order_by(Booking.date.desc()).all()

    return jsonify({
        'ok': True,
        'total_revenue': sum(extract_price(b.package_selected) for b in rows),
        'count': len(rows),
        'analytics': get_revenue_analytics(),
        'bookings': [dict(booking_json(b), amount=extract_price(b.package_selected)) for b in rows],
    })


# ---------------------------------------------------------------------------
# Bookings
# ---------------------------------------------------------------------------

@api.route('/bookings')
@token_required
def list_bookings():
    """Filters: ?status=pending|scheduled|finished|cancelled, ?archived=1, ?q=search,
    ?page=1&per_page=50"""
    query = Booking.query
    status = request.args.get('status')
    if status:
        if status not in BOOKING_STATUSES:
            return error('Unknown status.', 400)
        query = query.filter(Booking.status == status)
    query = query.filter(Booking.is_archived.is_(request.args.get('archived') == '1'))

    q = (request.args.get('q') or '').strip()
    if q:
        like = f'%{q}%'
        query = query.filter(db.or_(Booking.customer_name.ilike(like), Booking.customer_email.ilike(like),
                                    Booking.customer_phone.ilike(like), Booking.location.ilike(like)))

    page = max(1, _int(request.args.get('page'), 1))
    per_page = min(200, max(1, _int(request.args.get('per_page'), 50)))
    total = query.count()
    rows = (query.order_by(Booking.created_at.desc())
            .offset((page - 1) * per_page).limit(per_page).all())
    return jsonify({'ok': True, 'total': total, 'page': page, 'per_page': per_page,
                    'bookings': [booking_json(b) for b in rows]})


@api.route('/bookings/<int:booking_id>')
@token_required
def get_booking(booking_id):
    return jsonify({'ok': True, 'booking': booking_json(Booking.query.get_or_404(booking_id))})


@api.route('/bookings', methods=['POST'])
@token_required
def create_booking():
    """Manual record (like /admin/add_record). No customer emails are sent."""
    from .google_calendar import enqueue_booking_sync

    data = body()
    if not data.get('customer_name') or not data.get('date'):
        return error('customer_name and date are required.', 400, 'missing_fields')
    status = data.get('status') or 'scheduled'
    if status not in BOOKING_STATUSES:
        return error('Unknown status.', 400)
    booking = Booking(status=status)
    _apply_booking_fields(booking, data)
    db.session.add(booking)
    db.session.commit()
    enqueue_booking_sync(booking)
    return jsonify({'ok': True, 'booking': booking_json(booking)}), 201


EDITABLE_BOOKING_FIELDS = ('customer_name', 'customer_email', 'customer_phone', 'service_type',
                           'package_selected', 'location', 'map_url', 'date', 'time', 'notes')


def _apply_booking_fields(booking, data):
    for field in EDITABLE_BOOKING_FIELDS:
        if field in data:
            setattr(booking, field, data[field])


@api.route('/bookings/<int:booking_id>', methods=['PATCH', 'PUT'])
@token_required
def edit_booking(booking_id):
    """Edit details. To change status (and notify the client) use /status."""
    from .google_calendar import enqueue_booking_sync

    booking = Booking.query.get_or_404(booking_id)
    _apply_booking_fields(booking, body())
    db.session.commit()
    enqueue_booking_sync(booking)
    return jsonify({'ok': True, 'booking': booking_json(booking)})


@api.route('/bookings/<int:booking_id>/status', methods=['POST'])
@token_required
def update_booking_status(booking_id):
    """Body: {"status": "scheduled"|"cancelled"|"pending"|"finished",
    "cancellation_reason": "..."}. Confirming or cancelling emails/SMSes the
    client exactly like the website does."""
    from .google_calendar import enqueue_booking_sync
    from .views import async_send_cancellation_email, async_send_client_email

    booking = Booking.query.get_or_404(booking_id)
    data = body()
    status = data.get('status')
    if status not in BOOKING_STATUSES:
        return error('Unknown status.', 400)

    old_status = booking.status
    booking.status = status
    notified = False
    if status == 'scheduled' and old_status != 'scheduled':
        async_send_client_email(booking.customer_email, booking.customer_phone, booking.customer_name,
                                booking.service_type, booking.date, booking.time, booking.location)
        notified = True
    elif status == 'cancelled' and old_status != 'cancelled':
        reason = data.get('cancellation_reason') or 'No reason provided by Admin.'
        booking.cancellation_reason = reason
        async_send_cancellation_email(booking.customer_email, booking.customer_phone, booking.customer_name,
                                      booking.service_type, booking.date, booking.time, reason)
        notified = True

    db.session.commit()
    enqueue_booking_sync(booking)
    return jsonify({'ok': True, 'client_notified': notified, 'booking': booking_json(booking)})


@api.route('/bookings/archive', methods=['POST'])
@token_required
def archive_bookings():
    """Body: {"ids": [1, 2], "archived": true}"""
    data = request.get_json(silent=True) or {}
    ids = [i for i in (_int(x) for x in data.get('ids') or []) if i]
    if not ids:
        return error('ids is required.', 400, 'missing_fields')
    archived = bool(data.get('archived', True))
    count = Booking.query.filter(Booking.id.in_(ids)).update({'is_archived': archived},
                                                             synchronize_session=False)
    db.session.commit()
    return jsonify({'ok': True, 'updated': count})


@api.route('/bookings/<int:booking_id>', methods=['DELETE'])
@token_required
def delete_booking(booking_id):
    """Permanent delete; only archived bookings can be deleted (same as the website)."""
    from .models import BookingCalendarSync

    booking = Booking.query.get_or_404(booking_id)
    if not booking.is_archived:
        return error('Archive the booking before deleting it.', 409, 'not_archived')
    BookingCalendarSync.query.filter_by(booking_id=booking.id).delete()
    db.session.delete(booking)
    db.session.commit()
    return jsonify({'ok': True})


# ---------------------------------------------------------------------------
# Inquiries (contact messages)
# ---------------------------------------------------------------------------

@api.route('/messages')
@token_required
def list_messages():
    archived = request.args.get('archived') == '1'
    rows = (ContactMessage.query.filter(ContactMessage.is_archived.is_(archived))
            .order_by(ContactMessage.date.desc()).all())
    return jsonify({'ok': True, 'messages': [message_json(m) for m in rows]})


@api.route('/messages/<int:message_id>/archive', methods=['POST'])
@token_required
def archive_message(message_id):
    msg = ContactMessage.query.get_or_404(message_id)
    msg.is_archived = bool((request.get_json(silent=True) or {}).get('archived', True))
    db.session.commit()
    return jsonify({'ok': True, 'message': message_json(msg)})


@api.route('/messages/<int:message_id>', methods=['DELETE'])
@token_required
def delete_message(message_id):
    db.session.delete(ContactMessage.query.get_or_404(message_id))
    db.session.commit()
    return jsonify({'ok': True})


# ---------------------------------------------------------------------------
# Calendar: blocked dates
# ---------------------------------------------------------------------------

@api.route('/blocked-dates')
@token_required
def list_blocked_dates():
    rows = BlockedDate.query.order_by(BlockedDate.date.asc()).all()
    return jsonify({'ok': True, 'blocked_dates': [
        {'id': b.id, 'date': b.date, 'reason': b.reason} for b in rows]})


@api.route('/blocked-dates', methods=['POST'])
@token_required
def block_dates():
    """Body: {"start_date": "2027-01-05", "end_date": "2027-01-07", "reason": "..."}"""
    data = body()
    try:
        start = datetime.strptime(data.get('start_date') or '', '%Y-%m-%d')
        end = datetime.strptime(data['end_date'], '%Y-%m-%d') if data.get('end_date') else start
    except ValueError:
        return error('Dates must be YYYY-MM-DD.', 400)
    if start > end:
        start, end = end, start
    if (end - start).days > 366:
        return error('Range too large (max 1 year).', 400)

    reason = data.get('reason') or 'Admin Blocked'
    added = 0
    for i in range((end - start).days + 1):
        day = (start + timedelta(days=i)).strftime('%Y-%m-%d')
        existing = BlockedDate.query.filter_by(date=day).first()
        if existing:
            existing.reason = reason
        else:
            db.session.add(BlockedDate(date=day, reason=reason))
            added += 1
    db.session.commit()
    return jsonify({'ok': True, 'added': added})


@api.route('/blocked-dates/<int:block_id>', methods=['DELETE'])
@token_required
def unblock_date(block_id):
    db.session.delete(BlockedDate.query.get_or_404(block_id))
    db.session.commit()
    return jsonify({'ok': True})


# ---------------------------------------------------------------------------
# Inventory
# ---------------------------------------------------------------------------

@api.route('/inventory')
@token_required
def list_inventory():
    rows = InventoryItem.query.order_by(InventoryItem.category, InventoryItem.name).all()
    return jsonify({'ok': True, 'items': [inventory_json(i) for i in rows]})


def _apply_inventory(item, data):
    if 'name' in data:
        item.name = data['name']
    if 'category' in data:
        item.category = data['category']
    if 'unit' in data:
        item.unit = data['unit']
    for field in ('quantity', 'min_stock'):
        if field in data:
            value = _int(data[field])
            if value is None or value < 0:
                raise ValueError(f'{field} must be a non-negative integer.')
            setattr(item, field, value)


@api.route('/inventory', methods=['POST'])
@token_required
def add_inventory():
    data = body()
    if not data.get('name'):
        return error('name is required.', 400, 'missing_fields')
    item = InventoryItem(quantity=0, min_stock=5, unit='pcs')
    try:
        _apply_inventory(item, data)
    except ValueError as e:
        return error(str(e), 400)
    db.session.add(item)
    db.session.commit()
    return jsonify({'ok': True, 'item': inventory_json(item)}), 201


@api.route('/inventory/<int:item_id>', methods=['PATCH', 'PUT'])
@token_required
def edit_inventory(item_id):
    item = InventoryItem.query.get_or_404(item_id)
    try:
        _apply_inventory(item, body())
    except ValueError as e:
        return error(str(e), 400)
    db.session.commit()
    return jsonify({'ok': True, 'item': inventory_json(item)})


@api.route('/inventory/<int:item_id>/adjust', methods=['POST'])
@token_required
def adjust_inventory(item_id):
    """Body: {"delta": 3} or {"delta": -1}. Quantity never goes below 0."""
    item = InventoryItem.query.get_or_404(item_id)
    delta = _int(body().get('delta'))
    if delta is None:
        return error('delta must be an integer.', 400)
    item.quantity = max(0, (item.quantity or 0) + delta)
    db.session.commit()
    return jsonify({'ok': True, 'item': inventory_json(item)})


@api.route('/inventory/<int:item_id>', methods=['DELETE'])
@token_required
def delete_inventory(item_id):
    db.session.delete(InventoryItem.query.get_or_404(item_id))
    db.session.commit()
    return jsonify({'ok': True})


# ---------------------------------------------------------------------------
# Packages & pricing (text fields; image upload stays on the website for now)
# ---------------------------------------------------------------------------

@api.route('/packages')
@token_required
def list_packages():
    rows = ServicePackage.query.order_by(ServicePackage.package_type, ServicePackage.order).all()
    return jsonify({'ok': True, 'packages': [package_json(p) for p in rows]})


def _apply_package(pkg, data):
    for field in ('name', 'description', 'price', 'package_type'):
        if field in data:
            setattr(pkg, field, data[field])
    if 'order' in data and _int(data['order']) is not None:
        pkg.order = _int(data['order'])


@api.route('/packages', methods=['POST'])
@token_required
def add_package():
    data = body()
    if not data.get('name'):
        return error('name is required.', 400, 'missing_fields')
    pkg = ServicePackage()
    _apply_package(pkg, data)
    if pkg.order is None:
        pkg.order = (db.session.query(func.max(ServicePackage.order)).scalar() or 0) + 1
    db.session.add(pkg)
    db.session.commit()
    return jsonify({'ok': True, 'package': package_json(pkg)}), 201


@api.route('/packages/<int:package_id>', methods=['PATCH', 'PUT'])
@token_required
def edit_package(package_id):
    pkg = ServicePackage.query.get_or_404(package_id)
    _apply_package(pkg, body())
    db.session.commit()
    return jsonify({'ok': True, 'package': package_json(pkg)})


@api.route('/packages/<int:package_id>', methods=['DELETE'])
@token_required
def delete_package(package_id):
    db.session.delete(ServicePackage.query.get_or_404(package_id))
    db.session.commit()
    return jsonify({'ok': True})


# ---------------------------------------------------------------------------
# Portfolio (list + delete; adding with photos stays on the website for now)
# ---------------------------------------------------------------------------

@api.route('/portfolio')
@token_required
def list_portfolio():
    rows = PortfolioItem.query.order_by(PortfolioItem.created_at.desc()).all()
    base = request.host_url.rstrip('/') + '/static/images/'
    items = []
    for p in rows:
        data = portfolio_json(p)
        data['image_urls'] = [base + f for f in data['images']]
        items.append(data)
    return jsonify({'ok': True, 'items': items})


@api.route('/portfolio/<int:item_id>', methods=['DELETE'])
@token_required
def delete_portfolio(item_id):
    from .views import delete_facebook_post

    item = PortfolioItem.query.get_or_404(item_id)
    fb_post_id = item.fb_post_id
    db.session.delete(item)
    db.session.commit()
    if fb_post_id:
        app = current_app._get_current_object()
        threading.Thread(target=delete_facebook_post, args=(app, fb_post_id), daemon=True).start()
    return jsonify({'ok': True})


# ---------------------------------------------------------------------------
# Admin accounts (super admin only, read-only for now)
# ---------------------------------------------------------------------------

@api.route('/admins')
@token_required
@super_admin_required
def list_admins():
    rows = User.query.filter(User.role.in_(ADMIN_ROLES)).order_by(User.id).all()
    return jsonify({'ok': True, 'admins': [user_json(u) for u in rows]})


# ===========================================================================
# Everything below covers the rest of the website's admin panel.
# ===========================================================================

import json  # noqa: E402

from .models import QuickLink, SocialLink  # noqa: E402

SERVICES = ["On-site Studio Booth", "Photobooth", "Photoman", "Events Photography", "Studio Photoshoot"]


def _views():
    """Late import: views.py is large and imports this module's siblings."""
    from . import views
    return views


def _image_url(value):
    if not value:
        return None
    if value.startswith(('http://', 'https://')):
        return value
    return request.host_url.rstrip('/') + '/static/images/' + value


def _settings_dict(keys, defaults=None):
    v = _views()
    defaults = defaults or {}
    return {k: v.get_setting(k, defaults.get(k, '')) for k in keys}


def _save_settings(keys, data):
    v = _views()
    changed = []
    for k in keys:
        if k in data:
            v.set_setting(k, '' if data[k] is None else str(data[k]))
            changed.append(k)
    db.session.commit()
    return changed


# ---------------------------------------------------------------------------
# CMS pages (same setting keys as /admin/cms/*)
# ---------------------------------------------------------------------------

CMS_SECTIONS = {
    'home': {
        'text': ['home_hero_pre', 'home_hero_title', 'home_hero_desc',
                 'home_expertise_title', 'home_exp1_title', 'home_exp1_desc', 'home_exp2_title',
                 'home_exp2_desc', 'home_exp3_title', 'home_exp3_desc',
                 'home_about_pre', 'home_about_title', 'home_about_p1', 'home_about_p2',
                 'home_portfolio_title', 'home_port1_title', 'home_port1_sub', 'home_port1_link',
                 'home_port2_title', 'home_port2_sub', 'home_port2_link',
                 'home_port3_title', 'home_port3_sub', 'home_port3_link',
                 'home_cta_title', 'home_cta_desc'],
        'images': ['home_hero_bg_img', 'home_hero_portrait_img', 'home_about_img',
                   'home_port1_img', 'home_port2_img', 'home_port3_img'],
    },
    'about': {
        'text': ['about_header_pre', 'about_header_title', 'about_header_desc',
                 'about_story_title', 'about_story_text',
                 'about_stat1_num', 'about_stat1_label', 'about_stat2_num', 'about_stat2_label',
                 'about_stat3_num', 'about_stat3_label'],
        'images': ['about_main_img'],
    },
    'contact': {
        'text': ['contact_header_title', 'contact_header_desc', 'contact_address', 'contact_phone',
                 'contact_email', 'contact_map_embed_url'],
        'images': [],
    },
    'header': {
        'text': ['header_logo_type', 'header_logo_text', 'header_cta_text', 'header_cta_link'],
        'images': ['header_logo_image'],
    },
    'footer': {
        'text': ['footer_desc', 'footer_avail_1', 'footer_avail_2', 'footer_avail_3', 'footer_avail_4',
                 'footer_contact_phone', 'footer_contact_email', 'footer_contact_address',
                 'footer_copyright'],
        'images': [],
    },
}


def _cms_section(section):
    spec = CMS_SECTIONS.get(section)
    if not spec:
        from flask import abort
        abort(404, description='Unknown CMS section.')
    return spec


@api.route('/cms/<section>')
@token_required
def get_cms(section):
    spec = _cms_section(section)
    images = _settings_dict(spec['images'])
    return jsonify({'ok': True, 'section': section, 'text_keys': spec['text'], 'image_keys': spec['images'],
                    'text': _settings_dict(spec['text']),
                    'images': {k: {'value': v, 'url': _image_url(v)} for k, v in images.items()}})


@api.route('/cms/<section>', methods=['PUT', 'PATCH'])
@token_required
def save_cms(section):
    """Body: {"home_hero_title": "...", ...}. Image keys accept an external URL here."""
    spec = _cms_section(section)
    changed = _save_settings(spec['text'] + spec['images'], request.get_json(silent=True) or {})
    return jsonify({'ok': True, 'updated': changed})


def _save_upload(file):
    """Save an image upload to static/images, never overwriting an existing file."""
    import os
    from werkzeug.utils import secure_filename
    v = _views()
    if not file or not file.filename or not v.allowed_file(file.filename):
        return None
    name = secure_filename(file.filename)
    os.makedirs(v.UPLOAD_FOLDER, exist_ok=True)
    base, ext = os.path.splitext(name)
    candidate, n = name, 1
    while os.path.exists(os.path.join(v.UPLOAD_FOLDER, candidate)):
        candidate = f'{base}_{n}{ext}'
        n += 1
    file.save(os.path.join(v.UPLOAD_FOLDER, candidate))
    return candidate


@api.route('/cms/<section>/image/<key>', methods=['POST'])
@token_required
def upload_cms_image(section, key):
    """multipart/form-data with field "file"."""
    spec = _cms_section(section)
    if key not in spec['images']:
        return error('Unknown image key for this section.', 400)
    filename = _save_upload(request.files.get('file'))
    if not filename:
        return error('Upload a PNG/JPG/GIF/WEBP image in field "file".', 400, 'bad_file')
    _views().set_setting(key, filename)
    db.session.commit()
    return jsonify({'ok': True, 'key': key, 'value': filename, 'url': _image_url(filename)})


# ---------------------------------------------------------------------------
# Footer links
# ---------------------------------------------------------------------------

@api.route('/links')
@token_required
def list_links():
    return jsonify({
        'ok': True,
        'social': [{'id': l.id, 'platform': l.platform, 'url': l.url, 'icon_class': l.icon_class,
                    'order': l.order} for l in SocialLink.query.order_by(SocialLink.order).all()],
        'quick': [{'id': l.id, 'name': l.name, 'url': l.url, 'order': l.order}
                  for l in QuickLink.query.order_by(QuickLink.order).all()],
    })


@api.route('/links/social', methods=['POST'])
@token_required
def add_social_link():
    data = body()
    if not data.get('platform') or not data.get('url'):
        return error('platform and url are required.', 400, 'missing_fields')
    link = SocialLink(platform=data['platform'], url=data['url'],
                      icon_class=_views().get_social_icon_class(data['platform']),
                      order=SocialLink.query.count())
    db.session.add(link)
    db.session.commit()
    return jsonify({'ok': True, 'id': link.id}), 201


@api.route('/links/social/<int:link_id>', methods=['DELETE'])
@token_required
def delete_social_link(link_id):
    db.session.delete(SocialLink.query.get_or_404(link_id))
    db.session.commit()
    return jsonify({'ok': True})


@api.route('/links/quick', methods=['POST'])
@token_required
def add_quick_link():
    data = body()
    if not data.get('name') or not data.get('url'):
        return error('name and url are required.', 400, 'missing_fields')
    if QuickLink.query.filter_by(name=data['name']).first():
        return error(f'A quick link named "{data["name"]}" already exists.', 409, 'duplicate')
    link = QuickLink(name=data['name'], url=data['url'], order=QuickLink.query.count())
    db.session.add(link)
    db.session.commit()
    return jsonify({'ok': True, 'id': link.id}), 201


@api.route('/links/quick/<int:link_id>', methods=['DELETE'])
@token_required
def delete_quick_link(link_id):
    db.session.delete(QuickLink.query.get_or_404(link_id))
    db.session.commit()
    return jsonify({'ok': True})


# ---------------------------------------------------------------------------
# Portfolio add / edit (multipart, with optional Facebook posting)
# ---------------------------------------------------------------------------

def _fb_pages(item=None):
    v = _views()
    existing = [p.strip() for p in ((item.fb_post_id if item else '') or '').split(',') if p.strip()]
    pages = []
    for i in range(1, 4):
        name = v.get_setting('fb_page_name' if i == 1 else f'fb_page_name_{i}')
        page_id = v.get_setting('fb_page_id' if i == 1 else f'fb_page_id_{i}')
        if name and page_id:
            pages.append({'index': str(i), 'name': name,
                          'posted': any(pid.startswith(f'{page_id}_') for pid in existing)})
    return pages


def portfolio_detail_json(p):
    data = portfolio_json(p)
    extra = json.loads(p.extra_media) if p.extra_media else []
    data.update({
        'image_urls': [_image_url(f) for f in data['images']],
        'slots': {'image_file': p.image_filename, 'image_file_2': p.image_filename_2,
                  'image_file_3': p.image_filename_3},
        'slot_urls': {'image_file': _image_url(p.image_filename), 'image_file_2': _image_url(p.image_filename_2),
                      'image_file_3': _image_url(p.image_filename_3)},
        'extra_media': [{'filename': f, 'url': _image_url(f)} for f in extra],
        'fb_pages': _fb_pages(p),
    })
    return data


@api.route('/portfolio/fb-pages')
@token_required
def portfolio_fb_pages():
    return jsonify({'ok': True, 'pages': _fb_pages()})


@api.route('/portfolio/<int:item_id>')
@token_required
def get_portfolio(item_id):
    return jsonify({'ok': True, 'item': portfolio_detail_json(PortfolioItem.query.get_or_404(item_id))})


@api.route('/portfolio', methods=['POST'])
@token_required
def add_portfolio():
    """multipart/form-data: title, description, category, link, image_file (required),
    image_file_2, image_file_3, extra_media (repeatable), post_to_fb (repeatable page index 1-3)."""
    v = _views()
    form = request.form
    title = (form.get('title') or '').strip()
    img1 = _save_upload(request.files.get('image_file'))
    if not title or not img1:
        return error('Title and the main image (image_file) are required.', 400, 'missing_fields')
    img2 = _save_upload(request.files.get('image_file_2'))
    img3 = _save_upload(request.files.get('image_file_3'))
    extras = [f for f in (_save_upload(x) for x in request.files.getlist('extra_media')) if f]

    item = PortfolioItem(
        title=title, description=form.get('description'), category=form.get('category'), link=form.get('link'),
        image_filename=img1, image_filename_2=img2, image_filename_3=img3,
        image_filename_4=extras[0] if extras else None,
        extra_count=str(len(extras) - 1) if len(extras) > 1 else '',
        extra_media=json.dumps(extras) if extras else None,
    )
    db.session.add(item)
    db.session.commit()

    pages = form.getlist('post_to_fb')
    if pages:
        app = current_app._get_current_object()
        threading.Thread(target=v.post_portfolio_to_facebook, args=(app, item.id, pages), daemon=True).start()
    return jsonify({'ok': True, 'facebook_posting': bool(pages), 'item': portfolio_detail_json(item)}), 201


@api.route('/portfolio/<int:item_id>', methods=['POST', 'PATCH'])
@token_required
def edit_portfolio(item_id):
    """multipart/form-data, same fields as add (all optional) plus
    delete_extra_media (repeatable filename). Mirrors the website's edit logic,
    including updating or replacing the Facebook post."""
    v = _views()
    item = PortfolioItem.query.get_or_404(item_id)
    form = request.form
    old = (item.title or '', item.description or '', item.category or '')
    for field in ('title', 'description', 'category', 'link'):
        if field in form:
            setattr(item, field, form.get(field))
    if not (item.title or '').strip():
        return error('Title cannot be empty.', 400)
    text_changed = old != (item.title or '', item.description or '', item.category or '')

    media_changed = False
    for slot, attr in (('image_file', 'image_filename'), ('image_file_2', 'image_filename_2'),
                       ('image_file_3', 'image_filename_3')):
        saved = _save_upload(request.files.get(slot))
        if saved:
            setattr(item, attr, saved)
            media_changed = True

    extra = json.loads(item.extra_media) if item.extra_media else []
    to_delete = form.getlist('delete_extra_media')
    if to_delete:
        extra = [f for f in extra if f not in to_delete]
        media_changed = True
    new_extra = [f for f in (_save_upload(x) for x in request.files.getlist('extra_media')) if f]
    if new_extra:
        extra.extend(new_extra)
        media_changed = True
    if media_changed:
        item.extra_media = json.dumps(extra) if extra else None
        item.image_filename_4 = extra[0] if extra else None
        item.extra_count = str(len(extra) - 1) if len(extra) > 1 else ''
    db.session.commit()

    app = current_app._get_current_object()
    pages = form.getlist('post_to_fb')
    facebook = 'none'
    if pages and (media_changed or not item.fb_post_id):
        old_fb = item.fb_post_id
        item.fb_post_id = None
        db.session.commit()
        threading.Thread(target=v.replace_facebook_post, args=(app, item.id, old_fb, pages), daemon=True).start()
        facebook = 'reposting'
    elif text_changed and item.fb_post_id:
        caption = f"✨ {item.title}\n📂 Category: {item.category}\n\n{item.description or ''}".strip()
        threading.Thread(target=v.update_facebook_post_text, args=(app, item.fb_post_id, caption),
                         daemon=True).start()
        facebook = 'caption_updated'
    return jsonify({'ok': True, 'facebook': facebook, 'item': portfolio_detail_json(item)})


# ---------------------------------------------------------------------------
# Packages: image + reorder
# ---------------------------------------------------------------------------

@api.route('/packages/<int:package_id>/image', methods=['POST'])
@token_required
def upload_package_image(package_id):
    pkg = ServicePackage.query.get_or_404(package_id)
    filename = _save_upload(request.files.get('file'))
    if not filename:
        return error('Upload an image in field "file".', 400, 'bad_file')
    pkg.image_filename = filename
    db.session.commit()
    return jsonify({'ok': True, 'package': dict(package_json(pkg), image_url=_image_url(filename))})


@api.route('/packages/reorder', methods=['POST'])
@token_required
def reorder_packages():
    """Body: {"order": [5, 2, 8, 1]} (package ids in their new order)."""
    ids = [i for i in (_int(x) for x in (request.get_json(silent=True) or {}).get('order') or []) if i]
    if not ids:
        return error('order is required.', 400, 'missing_fields')
    for index, pkg_id in enumerate(ids):
        pkg = db.session.get(ServicePackage, pkg_id)
        if pkg:
            pkg.order = index
    db.session.commit()
    return jsonify({'ok': True})


# ---------------------------------------------------------------------------
# Gallery delivery (uploads to Google Drive in the background, emails client)
# ---------------------------------------------------------------------------

@api.route('/bookings/<int:booking_id>/gallery', methods=['POST'])
@token_required
def deliver_gallery(booking_id):
    """multipart/form-data with repeatable field "gallery_images" (JPG/PNG)."""
    import os
    import uuid
    from werkzeug.utils import secure_filename
    v = _views()
    booking = Booking.query.get_or_404(booking_id)
    temp = os.path.join(current_app.root_path, 'static/temp_uploads')
    os.makedirs(temp, exist_ok=True)
    saved = []
    for f in request.files.getlist('gallery_images'):
        if f and f.filename and v.allowed_gallery_file(f.filename):
            name = secure_filename(f.filename)
            path = os.path.join(temp, f'{uuid.uuid4().hex}_{name}')
            f.save(path)
            saved.append((path, name))
    if not saved:
        return error('Select at least one JPG or PNG image.', 400, 'bad_file')
    app = current_app._get_current_object()
    threading.Thread(target=v.process_gallery_upload, args=(app, booking.id, saved), daemon=True).start()
    return jsonify({'ok': True, 'queued': len(saved),
                    'message': f'Upload started. {booking.customer_name} will be emailed when it is ready.'})


# ---------------------------------------------------------------------------
# Calendar view data
# ---------------------------------------------------------------------------

@api.route('/calendar')
@token_required
def calendar_data():
    """?start=YYYY-MM-DD&end=YYYY-MM-DD → non-archived bookings + blocked dates in range."""
    start = request.args.get('start') or datetime.now().strftime('%Y-%m-01')
    end = request.args.get('end') or (datetime.now() + timedelta(days=62)).strftime('%Y-%m-%d')
    bookings = (Booking.query.filter(Booking.is_archived.is_(False), Booking.date >= start, Booking.date <= end)
                .order_by(Booking.date, Booking.time).all())
    blocked = BlockedDate.query.filter(BlockedDate.date >= start, BlockedDate.date <= end).all()
    return jsonify({'ok': True, 'start': start, 'end': end,
                    'bookings': [booking_json(b) for b in bookings],
                    'blocked_dates': [{'id': b.id, 'date': b.date, 'reason': b.reason} for b in blocked]})


# ---------------------------------------------------------------------------
# Phone notifications feed (polled by the app; no third-party push service)
# ---------------------------------------------------------------------------

@api.route('/notifications/feed')
@token_required
def notifications_feed():
    """?after_id=N → bookings created after booking #N, plus upcoming scheduled sessions.

    The app remembers `latest_id` and sends it back next time, so each new booking is
    reported once. `upcoming` lets the phone schedule its own session reminders.
    Times are the booking's wall-clock time as entered (no timezone conversion).
    """
    from .google_calendar import parse_booking_start

    # No after_id = first sync on this phone: report nothing as new, just the starting point.
    after_id = _int(request.args.get('after_id'))
    latest = db.session.query(func.max(Booking.id)).scalar() or 0
    new = []
    if after_id is not None:
        new = (Booking.query.filter(Booking.id > after_id, Booking.is_archived.is_(False))
               .order_by(Booking.id).limit(20).all())

    today = datetime.now().date()
    start, end = (today - timedelta(days=1)).isoformat(), (today + timedelta(days=8)).isoformat()
    upcoming = []
    for b in (Booking.query.filter(Booking.status == 'scheduled', Booking.is_archived.is_(False),
                                   Booking.date >= start, Booking.date <= end).all()):
        try:
            when = parse_booking_start(b)
        except Exception:
            continue
        upcoming.append({'id': b.id, 'customer_name': b.customer_name, 'service_type': b.service_type,
                         'location': b.location, 'start': when.strftime('%Y-%m-%dT%H:%M:00')})

    return jsonify({'ok': True, 'latest_id': latest,
                    'new_bookings': [booking_json(b) for b in new], 'upcoming': upcoming})


# ---------------------------------------------------------------------------
# Settings
# ---------------------------------------------------------------------------

def _service_key(service):
    return service.lower().replace(' ', '_').replace('-', '_')


@api.route('/settings/capacity')
@token_required
def get_capacity():
    v = _views()
    return jsonify({'ok': True,
                    'global_am_limit': v.get_setting('global_am_limit', '1'),
                    'global_pm_limit': v.get_setting('global_pm_limit', '1'),
                    'services': [{'service': s,
                                  'am': v.get_setting(f'limit_am_{_service_key(s)}', ''),
                                  'pm': v.get_setting(f'limit_pm_{_service_key(s)}', '')} for s in SERVICES]})


@api.route('/settings/capacity', methods=['PUT'])
@token_required
def save_capacity():
    """Body: {"global_am_limit": "2", "global_pm_limit": "1",
    "services": [{"service": "Photobooth", "am": "", "pm": "3"}]} (blank = use global)."""
    v = _views()
    data = request.get_json(silent=True) or {}
    for key in ('global_am_limit', 'global_pm_limit'):
        if key in data:
            v.set_setting(key, str(data[key]).strip())
    for row in data.get('services') or []:
        if row.get('service') in SERVICES:
            k = _service_key(row['service'])
            if 'am' in row:
                v.set_setting(f'limit_am_{k}', str(row['am'] or '').strip())
            if 'pm' in row:
                v.set_setting(f'limit_pm_{k}', str(row['pm'] or '').strip())
    db.session.commit()
    return get_capacity()


DEFAULT_SMS_TEMPLATE = (
    "Hi {customer}, just a reminder that your session for {service} is scheduled for {date} at {time}!"
    "This is the confirmed details upon booking, kindly verify:"
    "Date: {date}"
    "Time: {time}"
    "Venue: {location}"
    "Service: {service}"
    "Package: {package}"
    "Thank you and see you soon!"
)


@api.route('/settings/sms-template')
@token_required
def get_sms_template():
    return jsonify({'ok': True, 'template': _views().get_setting('sms_reminder_template', DEFAULT_SMS_TEMPLATE),
                    'placeholders': ['{customer}', '{service}', '{date}', '{time}', '{location}', '{package}']})


@api.route('/settings/sms-template', methods=['PUT'])
@token_required
def save_sms_template():
    _save_settings(['sms_reminder_template'],
                   {'sms_reminder_template': ((request.get_json(silent=True) or {}).get('template') or '').strip()})
    return get_sms_template()


NOTIFICATION_KEYS = {'notification_email': 'notification_recipient_email',
                     'reminder_hours': 'reminder_hours_before',
                     'admin_phone': 'admin_phone_number'}


@api.route('/settings/notifications')
@token_required
@super_admin_required
def get_notifications():
    import os
    v = _views()
    return jsonify({'ok': True,
                    'notification_email': v.get_setting('notification_recipient_email', os.environ.get('SMTP_USER') or ''),
                    'reminder_hours': v.get_setting('reminder_hours_before', '24'),
                    'admin_phone': v.get_setting('admin_phone_number', '')})


@api.route('/settings/notifications', methods=['PUT'])
@token_required
@super_admin_required
def save_notifications():
    data = request.get_json(silent=True) or {}
    v = _views()
    for field, key in NOTIFICATION_KEYS.items():
        if data.get(field):
            v.set_setting(key, str(data[field]).strip())
    db.session.commit()
    return get_notifications()


SMSGATE_DEFAULTS = {'smsgate_name': 'Backup Phone Bridge', 'smsgate_url': 'https://api.sms-gate.app/3/sms/out',
                    'smsgate_username': '', 'smsgate_password': ''}


@api.route('/settings/smsgate')
@token_required
@super_admin_required
def get_smsgate():
    return jsonify({'ok': True, **_settings_dict(list(SMSGATE_DEFAULTS), SMSGATE_DEFAULTS)})


@api.route('/settings/smsgate', methods=['PUT'])
@token_required
@super_admin_required
def save_smsgate():
    data = {k: (str(v).strip() or SMSGATE_DEFAULTS[k] if k in ('smsgate_name', 'smsgate_url') else str(v).strip())
            for k, v in (request.get_json(silent=True) or {}).items() if k in SMSGATE_DEFAULTS}
    _save_settings(list(SMSGATE_DEFAULTS), data)
    return get_smsgate()


@api.route('/settings/smsgate/test', methods=['POST'])
@token_required
@super_admin_required
@limiter.limit('5 per minute')
def test_smsgate():
    phone = (body().get('phone') or '').strip()
    if not phone:
        return error('phone is required.', 400, 'missing_fields')
    ok, response = _views().send_sms(phone, 'This is an automated connection test from your Wandershots SMSGate System!')
    if ok:
        return jsonify({'ok': True, 'message': 'Test SMS sent. Check your Android gateway phone.'})
    return error(str(response), 400, 'sms_failed')


FB_KEYS = ['fb_page_name', 'fb_page_id', 'fb_access_token',
           'fb_page_name_2', 'fb_page_id_2', 'fb_access_token_2',
           'fb_page_name_3', 'fb_page_id_3', 'fb_access_token_3']


@api.route('/settings/facebook')
@token_required
@super_admin_required
def get_facebook():
    s = _settings_dict(FB_KEYS)
    pages = []
    for i in range(1, 4):
        sfx = '' if i == 1 else f'_{i}'
        pages.append({'index': i, 'name': s[f'fb_page_name{sfx}'], 'page_id': s[f'fb_page_id{sfx}'],
                      'access_token': s[f'fb_access_token{sfx}']})
    return jsonify({'ok': True, 'pages': pages})


@api.route('/settings/facebook', methods=['PUT'])
@token_required
@super_admin_required
def save_facebook():
    """Body: {"pages": [{"index": 1, "name": "...", "page_id": "...", "access_token": "..."}]}"""
    v = _views()
    for page in (request.get_json(silent=True) or {}).get('pages') or []:
        i = _int(page.get('index'))
        if i not in (1, 2, 3):
            continue
        sfx = '' if i == 1 else f'_{i}'
        for field, key in (('name', 'fb_page_name'), ('page_id', 'fb_page_id'), ('access_token', 'fb_access_token')):
            if field in page:
                v.set_setting(key + sfx, (page[field] or '').strip())
    db.session.commit()
    return get_facebook()


@api.route('/settings/maintenance')
@token_required
def get_maintenance():
    return jsonify({'ok': True, 'enabled': _views().get_setting('site_maintenance_mode', 'false') == 'true'})


@api.route('/settings/maintenance', methods=['PUT'])
@token_required
@super_admin_required
def set_maintenance():
    enabled = bool((request.get_json(silent=True) or {}).get('enabled'))
    _views().set_setting('site_maintenance_mode', 'true' if enabled else 'false')
    db.session.commit()
    return get_maintenance()


@api.route('/system/cleanup-galleries', methods=['POST'])
@token_required
def cleanup_galleries():
    _views().auto_delete_expired_galleries(current_app._get_current_object())
    return jsonify({'ok': True, 'message': 'Expired gallery cleanup finished.'})


# ---------------------------------------------------------------------------
# Google Calendar (connecting an account still happens in a browser)
# ---------------------------------------------------------------------------

@api.route('/google-calendar/status')
@token_required
def gcal_status():
    from .google_calendar import get_connection_status
    status = get_connection_status()
    status['connect_url'] = request.host_url.rstrip('/') + '/admin/google-calendar/connect'
    return jsonify({'ok': True, 'status': status})


@api.route('/google-calendar/sync', methods=['POST'])
@token_required
def gcal_sync_all():
    from .google_calendar import enqueue_all_confirmed_bookings, get_active_connection, trigger_background_worker
    if not get_active_connection():
        return error('Connect Google Calendar on the website first.', 409, 'not_connected')
    queued = enqueue_all_confirmed_bookings(trigger=False)
    trigger_background_worker()
    return jsonify({'ok': True, 'queued': queued})


@api.route('/google-calendar/retry-booking/<int:booking_id>', methods=['POST'])
@token_required
def gcal_retry_booking(booking_id):
    from .google_calendar import retry_booking_sync
    if retry_booking_sync(booking_id):
        return jsonify({'ok': True})
    return error('Google Calendar is not connected.', 409, 'not_connected')


@api.route('/google-calendar/disconnect', methods=['POST'])
@token_required
def gcal_disconnect():
    from .google_calendar import disconnect_connection, get_active_connection
    connection = get_active_connection()
    if not connection:
        return error('Google Calendar is not connected.', 409, 'not_connected')
    disconnect_connection(connection)
    return jsonify({'ok': True})


# ---------------------------------------------------------------------------
# Admin accounts (super admin)
# ---------------------------------------------------------------------------

@api.route('/admins', methods=['POST'])
@token_required
@super_admin_required
def create_admin():
    from werkzeug.security import generate_password_hash
    data = body()
    username = (data.get('username') or '').strip()
    email = (data.get('email') or '').strip() or None
    role = data.get('role') or 'admin'
    password = data.get('password') or ''
    if not username:
        return error('username is required.', 400, 'missing_fields')
    if role not in ADMIN_ROLES:
        return error('role must be admin or super_admin.', 400)
    if len(password) < 6:
        return error('Password must be at least 6 characters.', 400, 'weak_password')
    if User.query.filter_by(username=username).first():
        return error('That username already exists.', 409, 'duplicate')
    if email and User.query.filter_by(email=email).first():
        return error('That email is already in use.', 409, 'duplicate')
    user = User(username=username, email=email, first_name=data.get('first_name'), role=role,
                password=generate_password_hash(password, method='scrypt'), last_verified=datetime.now())
    db.session.add(user)
    db.session.commit()
    return jsonify({'ok': True, 'admin': user_json(user)}), 201


@api.route('/admins/<int:user_id>', methods=['PATCH', 'PUT'])
@token_required
@super_admin_required
def edit_admin(user_id):
    from werkzeug.security import generate_password_hash
    user = User.query.get_or_404(user_id)
    data = body()
    if 'username' in data:
        new = (data['username'] or '').strip()
        if not new:
            return error('username cannot be empty.', 400)
        if User.query.filter(User.username == new, User.id != user_id).first():
            return error('That username is already taken.', 409, 'duplicate')
        user.username = new
    if 'email' in data:
        new = (data['email'] or '').strip() or None
        if new and User.query.filter(User.email == new, User.id != user_id).first():
            return error('That email is already in use.', 409, 'duplicate')
        user.email = new
    if 'first_name' in data:
        user.first_name = data['first_name']
    if 'role' in data:
        if data['role'] not in ADMIN_ROLES + ('customer',):
            return error('Unknown role.', 400)
        if user.id == g.api_user.id and data['role'] != 'super_admin':
            return error('You cannot remove your own super admin role.', 400)
        user.role = data['role']
    if data.get('password'):
        if len(data['password']) < 6:
            return error('Password must be at least 6 characters.', 400, 'weak_password')
        user.password = generate_password_hash(data['password'], method='scrypt')
    db.session.commit()
    return jsonify({'ok': True, 'admin': user_json(user)})


@api.route('/admins/<int:user_id>', methods=['DELETE'])
@token_required
@super_admin_required
def delete_admin(user_id):
    if user_id == g.api_user.id:
        return error('You cannot delete your own account.', 400)
    user = User.query.get_or_404(user_id)
    db.session.delete(user)
    db.session.commit()
    return jsonify({'ok': True})
