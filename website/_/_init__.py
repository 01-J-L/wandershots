import os
from flask import Flask, render_template
from flask_sqlalchemy import SQLAlchemy
from os import path
from flask_login import LoginManager
from werkzeug.security import generate_password_hash
from flask_apscheduler import APScheduler
from authlib.integrations.flask_client import OAuth
from werkzeug.middleware.proxy_fix import ProxyFix
from flask_limiter import Limiter
from flask_limiter.util import get_remote_address


# NEW: Import load_dotenv
from dotenv import load_dotenv

# NEW: Import datetime
from datetime import datetime, timedelta 
limiter = Limiter(
    key_func=get_remote_address,
    default_limits=["5000 per day", "500 per hour"],
    storage_uri="memory://", # Use Redis for production if using multiple servers
)

client_kwargs={'scope': 'email public_profile'}

db = SQLAlchemy()
oauth = OAuth() # INITIALIZE OAUTH

# NEW: Load environment variables from .env file (for local development)
# On PythonAnywhere, these will be read from the web app's environment variables.
load_dotenv()


def create_app():
    app = Flask(__name__)
    
    # Get SECRET_KEY from environment variable, with a fallback for development if not set
    app.config['SECRET_KEY'] = os.environ.get('FLASK_SECRET_KEY')
    app.config['PERMANENT_SESSION_LIFETIME'] = timedelta(minutes=15)
    app.config['SESSION_REFRESH_EACH_REQUEST'] = True
    app.config['SEND_FILE_MAX_AGE_DEFAULT'] = timedelta(days=7)
    app.config['DISABLE_CALENDAR_BACKGROUND_THREADS'] = (
        os.environ.get('DISABLE_CALENDAR_BACKGROUND_THREADS', '0') == '1'
    )
    app.config['DISABLE_SCHEDULER'] = os.environ.get('DISABLE_SCHEDULER', '0') == '1'

    limiter.init_app(app)
    
    # --- DATABASE CONFIGURATION ---
    # DATABASE_URL is useful for local development and automated tests.
    # Production continues to use the existing MySQL environment variables.
    database_url = os.environ.get('DATABASE_URL')
    if database_url:
        app.config['SQLALCHEMY_DATABASE_URI'] = database_url
    else:
        USER = os.environ.get("MYSQL_USER")
        PASSWORD = os.environ.get("MYSQL_PASSWORD")
        HOST = os.environ.get("MYSQL_HOST")
        DB_NAME = os.environ.get("MYSQL_DB_NAME")
        PORT = os.environ.get("MYSQL_PORT", "3306")

        if not all([USER, PASSWORD, HOST, DB_NAME]):
            raise ValueError("Missing one or more MySQL environment variables (MYSQL_USER, MYSQL_PASSWORD, MYSQL_HOST, MYSQL_DB_NAME).")

        app.config['SQLALCHEMY_DATABASE_URI'] = f'mysql+pymysql://{USER}:{PASSWORD}@{HOST}:{PORT}/{DB_NAME}?charset=utf8mb4'
        app.config['SQLALCHEMY_ENGINE_OPTIONS'] = {'pool_pre_ping': True, 'pool_recycle': 280}

    # Optional - Path to MySQL client binaries (mysqldump, mysql).
    # Get from environment variable. Leave blank on PythonAnywhere if not used/supported.
    app.config['MYSQL_BIN_PATH'] = os.environ.get('MYSQL_BIN_PATH')
    # ----------------------------------------
    
    app.config['MAX_CONTENT_LENGTH'] = 5120 * 1024 * 1024 # 5 GB limit

    # Security enhancements for session cookies
    app.config['SESSION_COOKIE_SECURE'] = os.environ.get('SESSION_COOKIE_SECURE', '1') == '1'
    app.config['SESSION_COOKIE_HTTPONLY'] = True # Prevent JavaScript access to session cookies
    app.config['SESSION_COOKIE_SAMESITE'] = 'Lax' # Protect against CSRF
    
    # ProxyFix is essential for deployment behind a proxy (like PythonAnywhere's Nginx)
    # It corrects URL generation and remote IP addresses.
    app.wsgi_app = ProxyFix(app.wsgi_app, x_proto=1, x_host=1)
    
    # --- OAUTH CREDENTIALS ---
    # Get OAuth credentials from environment variables
    app.config['GOOGLE_CLIENT_ID'] = os.environ.get('GOOGLE_CLIENT_ID')
    app.config['GOOGLE_CLIENT_SECRET'] = os.environ.get('GOOGLE_CLIENT_SECRET')  
    
    # FIX: Handle FACEBOOK_CLIENT_ID type conversion explicitly
    facebook_client_id_str = os.environ.get('FACEBOOK_CLIENT_ID')
    if facebook_client_id_str:
        try:
            app.config['FACEBOOK_CLIENT_ID'] = int(facebook_client_id_str)
        except ValueError:
            print("Warning: FACEBOOK_CLIENT_ID environment variable is not a valid integer. Setting to None.")
            app.config['FACEBOOK_CLIENT_ID'] = None # Or raise an error, or set a default.
    else:
        app.config['FACEBOOK_CLIENT_ID'] = None # Default if env var is missing entirely
        
    app.config['FACEBOOK_CLIENT_SECRET'] = os.environ.get('FACEBOOK_CLIENT_SECRET')
    # ---------------------------------------------------------
    
    # --- OAUTH CLIENT REGISTRATION (THE FIX) ---
    # This must come AFTER app config is loaded.
    oauth.init_app(app)
    
    # Register Google OAuth client if credentials are provided
    if app.config.get('GOOGLE_CLIENT_ID') and app.config.get('GOOGLE_CLIENT_SECRET'):
        oauth.register(
            name='google',
            client_id=app.config['GOOGLE_CLIENT_ID'],
            client_secret=app.config['GOOGLE_CLIENT_SECRET'],
            server_metadata_url='https://accounts.google.com/.well-known/openid-configuration',
            client_kwargs={
                'scope': 'openid email profile'
            }
        )

    # Register Facebook OAuth client if credentials are provided
    if app.config.get('FACEBOOK_CLIENT_ID') and app.config.get('FACEBOOK_CLIENT_SECRET'):
        oauth.register(
            name='facebook',
            client_id=app.config['FACEBOOK_CLIENT_ID'],
            client_secret=app.config['FACEBOOK_CLIENT_SECRET'],
            api_base_url='https://graph.facebook.com/v19.0/',
            access_token_url='https://graph.facebook.com/oauth/access_token',
            authorize_url='https://www.facebook.com/dialog/oauth',
            client_kwargs={'scope': 'email public_profile'},
        )
    # ---------------------------------------------------------

    # Initialize APScheduler for background tasks (e.g., event reminders)
    scheduler = APScheduler()

    @scheduler.task('interval', id='event_reminders', hours=1)
    def scheduled_tasks():
        """
        This task runs inside the web application's context.
        Consider using PythonAnywhere's dedicated Scheduled Tasks for more reliability,
        especially for critical background jobs.
        """
        with app.app_context():
            # Import all background workers lazily to avoid circular imports.
            from .views import check_upcoming_events, auto_finish_past_bookings, auto_delete_expired_galleries
            from .google_calendar import process_due_sync_jobs
            
            print(f"Running scheduled tasks at {datetime.now()}...")
            
            # 1. Process upcoming event email & SMS reminders
            check_upcoming_events(app)
            
            # 2. Automatically complete past event statuses
            auto_finish_past_bookings(app)
            
            # 3. Permanently delete Google Drive folders and references for expired galleries (> 14 days)
            auto_delete_expired_galleries(app)

            # 4. Recover and retry durable Google Calendar synchronization jobs
            process_due_sync_jobs()
            
            print("Scheduled tasks execution complete.")

    @scheduler.task('interval', id='google_calendar_sync', minutes=2)
    def google_calendar_sync_task():
        """Poll the durable queue so retries survive process restarts."""
        with app.app_context():
            from .google_calendar import process_due_sync_jobs
            process_due_sync_jobs()
    # Initialize SQLAlchemy with the Flask app
    db.init_app(app)

    # Register blueprints for different parts of the application
    from .views import views
    from .auth import auth

    app.register_blueprint(views, url_prefix='/')
    app.register_blueprint(auth, url_prefix='/')

    # Import models to ensure they are registered with SQLAlchemy
    from .models import (User, ContactMessage, Booking, BlockedDate, PortfolioItem, ServicePackage,
                         SiteSetting, SocialLink, QuickLink, InventoryItem, GoogleCalendarConnection,
                         BookingCalendarSync)

    # Create database tables if they don't already exist
    # For MySQL, ensure the database itself is created manually on the server (e.g., PythonAnywhere's DB tab).
    create_database(app)

    # Create a default super admin user if one doesn't already exist
    with app.app_context():
        create_admin_user()

    # Configure Flask-Login for user session management
    login_manager = LoginManager()
    login_manager.login_view = 'auth.login' # The route name for the login page
    login_manager.init_app(app)

    @login_manager.user_loader
    def load_user(id):
        """Callback to reload the user object from the user ID stored in the session."""
        return User.query.get(int(id))

    # Initialize and start the APScheduler. In multi-worker deployments every
    # worker may run it; the durable queue uses atomic claims so jobs do not run
    # twice. DISABLE_SCHEDULER is available for tests and dedicated schedulers.
    scheduler.api_enabled = True # Enable the scheduler's API for dashboard views (if applicable)
    scheduler.init_app(app)
    if not app.config.get('DISABLE_SCHEDULER'):
        scheduler.start()

    @app.after_request
    def inject_security_headers(response):
        # Prevent Clickjacking
        response.headers['X-Frame-Options'] = 'SAMEORIGIN'
        
        # Prevent browsers from guessing/sniffing MIME types
        response.headers['X-Content-Type-Options'] = 'nosniff'
        
        # Protect referrer information sent to other domains
        response.headers['Referrer-Policy'] = 'strict-origin-when-cross-origin'
        
        # Enable XSS filtering protection in older browsers
        response.headers['X-XSS-Protection'] = '1; mode=block'
        
        # FIX: Force UTF-8 charset to prevent Facebook encoding corruption (âœ” at start)
        response.headers['Content-Type'] = 'text/html; charset=utf-8'
        
        return response
    
    ERROR_DETAILS = {
        400: {"title": "Bad Request", "desc": "Mali o corrupted ang request ng user."},
        401: {"title": "Unauthorized", "desc": "Kailangan mag-login upang ma-access ang page na ito."},
        403: {"title": "Forbidden", "desc": "Walang sapat na permission ang iyong account upang tingnan ito."},
        404: {"title": "Not Found", "desc": "Hindi mahanap ang page o file na iyong hinahanap."},
        405: {"title": "Method Not Allowed", "desc": "Maling paraan ng pagpapadala ng impormasyon (GET/POST)."},
        408: {"title": "Request Timeout", "desc": "Naubos ang oras sa paghihintay sa iyong request. Subukang muli."},
        429: {"title": "Too Many Requests", "desc": "Masyadong mabilis ang iyong pag-request. Mangyaring mag-antay ng kaunti upang iwas spam."},
        500: {"title": "Internal Server Error", "desc": "May naganap na pagkakamali sa aming server o system."},
        502: {"title": "Bad Gateway", "desc": "May error sa komunikasyon sa pagitan ng mga server."},
        503: {"title": "Service Unavailable", "desc": "Kasalukuyang sarado ang system para sa maintenance mode."},
        504: {"title": "Gateway Timeout", "desc": "Nag-timeout ang koneksyon sa aming backend server."}
    }

    def make_error_handler(code):
        def handler(e):
            details = ERROR_DETAILS.get(code, {"title": "Error", "desc": "May hindi inaasahang pagkakamali."})
            # Falls back to standard layout context or renders standalone if db isn't reachable
            try:
                return render_template('error.html', code=code, title=details['title'], desc=details['desc']), code
            except Exception:
                # Standalone fallback block if templates or DB rendering fails completely
                return f"""
                <div style="text-align:center; padding-top:100px; font-family:sans-serif; color:#1f2937;">
                    <h1 style="color:#ef4444; font-size:48px; margin-bottom:10px;">{code}</h1>
                    <h2 style="margin-bottom:20px;">{details['title']}</h2>
                    <p style="color:#6b7280; max-width:400px; margin:0 auto 30px auto;">{details['desc']}</p>
                    <a href="/" style="text-decoration:none; background:#4f46e5; color:white; padding:10px 20px; border-radius:8px; font-weight:bold;">Return Home</a>
                </div>
                """, code
        return handler

    # Register each status code dynamically
    for code in ERROR_DETAILS.keys():
        app.register_error_handler(code, make_error_handler(code))

    @app.errorhandler(429)
    def ratelimit_handler(e):
        return """
        <div style="text-align:center; padding-top:100px; font-family:sans-serif;">
            <h1 style="color:#4f46e5;">Too Many Requests</h1>
            <p>You are submitting forms too quickly. Please wait 60 seconds and try again.</p>
            <a href="/">Go Back Home</a>
        </div>
        """, 429

    return app
def create_database(app):
    """
    Ensures all database tables defined in models.py are created within the configured database.
    Additive indexes/columns that create_all cannot apply are handled by migrations.upgrade_schema().
    """
    with app.app_context():
        db.create_all()
        from .migrations import upgrade_schema
        upgrade_schema()
    print('Connected to database and ensured tables are created!')'

def create_admin_user():
    """
    Creates a default 'superadmin' user if no user with that username exists.
    This is useful for initial setup.
    """
    from .models import User
    # Check for both 'superadmin' and 'admin' roles to prevent creating multiple default superadmins
    admin = User.query.filter_by(username="superadmin").first()
    if not admin:
        print("Creating Default Super Admin Account...")
        new_admin = User(
            username="superadmin",
            first_name="Super Admin",
            role="super_admin",
            password=generate_password_hash("admin123", method='scrypt')
        )
        db.session.add(new_admin)
        db.session.commit()
        print("Super Admin Created: superadmin / admin123 (Please change this password immediately!)")