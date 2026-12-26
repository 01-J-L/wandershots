import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Thrown for any non-OK response from the Flask admin API.
class ApiException implements Exception {
  ApiException(this.message, {this.status, this.code});
  final String message;
  final int? status;
  final String? code;

  bool get isAuthError => status == 401;

  @override
  String toString() => message;
}

/// A file to upload in a multipart request.
class UploadFile {
  UploadFile(this.field, this.file);
  final String field;
  final XFile file;
}

/// Talks to https://YOUR-DOMAIN/api/admin with a bearer token.
class ApiClient extends ChangeNotifier {
  ApiClient._();
  static final ApiClient instance = ApiClient._();

  /// Default server; override at build time with
  /// `flutter run --dart-define=API_BASE_URL=https://yourdomain.com`
  static const String defaultBaseUrl =
      String.fromEnvironment('API_BASE_URL', defaultValue: 'https://yourdomain.com');

  /// Storage keys (also read by the background alerts check).
  static const tokenKey = 'admin_token';
  static const baseUrlKey = 'server_url';
  static const _tokenKey = tokenKey;
  static const _baseUrlKey = baseUrlKey;
  final _storage = const FlutterSecureStorage();

  String baseUrl = defaultBaseUrl;
  String? _token;
  Map<String, dynamic>? user;

  bool get isLoggedIn => _token != null && user != null;
  bool get isSuperAdmin => user?['role'] == 'super_admin';

  String get _api => '${baseUrl.replaceAll(RegExp(r'/+$'), '')}/api/admin';

  /// Restores the saved server URL and token, and checks the token is still valid.
  Future<void> restore() async {
    final prefs = await SharedPreferences.getInstance();
    baseUrl = prefs.getString(_baseUrlKey) ?? defaultBaseUrl;
    _token = await _storage.read(key: _tokenKey);
    if (_token == null) return;
    try {
      final res = await get('/me');
      user = Map<String, dynamic>.from(res['user']);
      // Refresh so an active admin is never logged out mid-week.
      final r = await post('/refresh');
      await _saveToken(r['token']);
    } on ApiException catch (e) {
      if (e.isAuthError) await logout(notify: false);
    } catch (_) {
      // Offline: keep the token, the next request will retry.
    }
    notifyListeners();
  }

  Future<void> setBaseUrl(String url) async {
    var u = url.trim();
    if (u.isEmpty) return;
    if (!u.startsWith('http://') && !u.startsWith('https://')) u = 'https://$u';
    baseUrl = u.replaceAll(RegExp(r'/+$'), '');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_baseUrlKey, baseUrl);
  }

  Future<void> login(String username, String password) async {
    final res = await post('/login', body: {'username': username, 'password': password}, auth: false);
    await _saveToken(res['token']);
    user = Map<String, dynamic>.from(res['user']);
    notifyListeners();
  }

  Future<void> logout({bool notify = true}) async {
    _token = null;
    user = null;
    await _storage.delete(key: _tokenKey);
    if (notify) notifyListeners();
  }

  Future<void> _saveToken(String token) async {
    _token = token;
    await _storage.write(key: _tokenKey, value: token);
  }

  Map<String, String> _headers({bool json = true, bool auth = true}) => {
        'Accept': 'application/json',
        if (json) 'Content-Type': 'application/json',
        if (auth && _token != null) 'Authorization': 'Bearer $_token',
      };

  Uri _uri(String path, [Map<String, dynamic>? query]) {
    final q = query?.map((k, v) => MapEntry(k, '$v'))
      ?..removeWhere((k, v) => v.isEmpty || v == 'null');
    return Uri.parse('$_api$path').replace(queryParameters: (q == null || q.isEmpty) ? null : q);
  }

  Future<Map<String, dynamic>> get(String path, {Map<String, dynamic>? query}) =>
      _send(() => http.get(_uri(path, query), headers: _headers()));

  Future<Map<String, dynamic>> post(String path, {Object? body, bool auth = true}) => _send(
      () => http.post(_uri(path), headers: _headers(auth: auth), body: jsonEncode(body ?? {})),
      auth: auth);

  Future<Map<String, dynamic>> put(String path, {Object? body}) =>
      _send(() => http.put(_uri(path), headers: _headers(), body: jsonEncode(body ?? {})));

  Future<Map<String, dynamic>> patch(String path, {Object? body}) =>
      _send(() => http.patch(_uri(path), headers: _headers(), body: jsonEncode(body ?? {})));

  Future<Map<String, dynamic>> delete(String path) =>
      _send(() => http.delete(_uri(path), headers: _headers()));

  /// multipart/form-data. [fields] values may be a String or a `List<String>`
  /// (sent as repeated fields, e.g. post_to_fb).
  Future<Map<String, dynamic>> multipart(String path,
      {Map<String, Object?> fields = const {}, List<UploadFile> files = const []}) async {
    return _send(() async {
      final req = http.MultipartRequest('POST', _uri(path))..headers.addAll(_headers(json: false));
      final repeated = <String, List<String>>{};
      fields.forEach((k, v) {
        if (v == null) return;
        if (v is List) {
          repeated[k] = v.map((e) => '$e').toList();
        } else {
          req.fields[k] = '$v';
        }
      });
      for (final f in files) {
        req.files.add(http.MultipartFile.fromBytes(f.field, await f.file.readAsBytes(),
            filename: f.file.name));
      }
      // http's MultipartRequest.fields is a Map, so repeated text fields are
      // sent as extra text parts.
      repeated.forEach((k, values) {
        for (final v in values) {
          req.files.add(http.MultipartFile.fromString(k, v));
        }
      });
      return http.Response.fromStream(await req.send());
    }, timeout: const Duration(minutes: 10));
  }

  Future<Map<String, dynamic>> _send(Future<http.Response> Function() call,
      {bool auth = true, Duration timeout = const Duration(seconds: 30)}) async {
    http.Response res;
    try {
      res = await call().timeout(timeout);
    } catch (e) {
      throw ApiException('Cannot reach the server ($baseUrl). Check your connection.');
    }
    Map<String, dynamic> data;
    try {
      data = Map<String, dynamic>.from(jsonDecode(utf8.decode(res.bodyBytes)));
    } catch (_) {
      throw ApiException('Unexpected server response (HTTP ${res.statusCode}). Is the server URL right?',
          status: res.statusCode);
    }
    if (res.statusCode >= 400 || data['ok'] == false) {
      final err = ApiException('${data['error'] ?? 'Request failed'}',
          status: res.statusCode, code: data['code'] as String?);
      if (auth && err.isAuthError) await logout();
      throw err;
    }
    return data;
  }
}

final api = ApiClient.instance;
