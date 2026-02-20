import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../logging/client_logger.dart';
import '../models/album.dart';
import '../models/dashboard_stats.dart';
import '../models/memory.dart';
import '../models/person.dart';
import '../models/photo.dart';
import '../models/timeline_group.dart';

/// HTTP client for the PhotoVault webapp.
///
/// Tries the LAN URL (`http://<host>:8877`) first. If the LAN is unreachable,
/// transparently falls back to the remote [serverWebappUrl] provided by the
/// server during device configuration.
class WebApiClient {
  WebApiClient({
    required String serverHost,
    String? serverWebappUrl,
    http.Client? client,
  })  : _lanBaseUrl = 'http://$serverHost:8877',
        _remoteBaseUrl = _buildRemoteUrl(serverWebappUrl),
        _client = client ?? http.Client() {
    _activeBaseUrl = _lanBaseUrl;
  }

  final String _lanBaseUrl;
  String? _remoteBaseUrl;
  final http.Client _client;

  /// The currently active base URL (LAN or remote).
  late String _activeBaseUrl;

  /// Timeout for the LAN reachability probe.
  static const Duration _probeTimeout = Duration(seconds: 3);

  String? _userid;
  String? _cookieHeader;

  static String? _buildRemoteUrl(String? serverWebappUrl) {
    if (serverWebappUrl == null || serverWebappUrl.trim().isEmpty) return null;
    final cleaned = serverWebappUrl.trim();
    return cleaned.startsWith('http')
        ? cleaned
        : 'https://$cleaned';
  }

  /// Update the remote fallback URL after construction.
  ///
  /// This is needed because during discovery the [serverWebappUrl] is not yet
  /// known — it only becomes available after device registration.
  void updateRemoteUrl(String? serverWebappUrl) {
    _remoteBaseUrl = _buildRemoteUrl(serverWebappUrl);
  }

  /// Whether the client has an active authenticated session.
  bool get isAuthenticated => _userid != null && _cookieHeader != null;

  /// The authenticated user ID.
  String? get userid => _userid;

  /// Full base URL for constructing image/thumbnail URLs.
  String get baseUrl => _activeBaseUrl;

  /// Check whether the LAN server is reachable and switch [_activeBaseUrl]
  /// accordingly. Returns `true` if the LAN is reachable.
  Future<bool> _probeLan() async {
    try {
      final uri = Uri.parse('$_lanBaseUrl/api/auth/check');
      await _client.get(uri).timeout(_probeTimeout);
      return true;
    } on TimeoutException {
      return false;
    } on SocketException {
      return false;
    } on http.ClientException {
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Determine the best reachable base URL and switch to it.
  ///
  /// Tries LAN first; falls back to [_remoteBaseUrl] when the LAN is
  /// unreachable and a remote URL is available.
  Future<void> resolveActiveUrl() async {
    final lanOk = await _probeLan();
    if (lanOk) {
      _activeBaseUrl = _lanBaseUrl;
      await ClientLogger.instance.log(
        tag: 'WEB',
        message: 'Using LAN URL: $_lanBaseUrl',
      );
    } else if (_remoteBaseUrl != null) {
      _activeBaseUrl = _remoteBaseUrl!;
      await ClientLogger.instance.log(
        tag: 'WEB',
        message: 'LAN unreachable, switching to remote URL: $_remoteBaseUrl',
      );
    } else {
      // No fallback available – keep the LAN URL and let the caller handle
      // the eventual connection error.
      await ClientLogger.instance.log(
        tag: 'WEB',
        message: 'LAN unreachable, no remote fallback configured',
      );
    }
  }

  Uri _uri(String path, [Map<String, String>? queryParams]) {
    final uri = Uri.parse('$_activeBaseUrl$path');
    if (queryParams != null && queryParams.isNotEmpty) {
      return uri.replace(queryParameters: queryParams);
    }
    return uri;
  }

  Map<String, String> get _headers => {
        'Content-Type': 'application/json',
        if (_cookieHeader != null) 'Cookie': _cookieHeader!,
      };

  /// Resolve a relative thumbnail/image URL to an absolute URL.
  String resolveUrl(String relativeUrl) {
    if (relativeUrl.startsWith('http')) return relativeUrl;
    return '$_activeBaseUrl$relativeUrl';
  }

  // ---------------------------------------------------------------------------
  // Resilient HTTP helpers
  // ---------------------------------------------------------------------------

  /// Execute an HTTP call with automatic fallback.
  ///
  /// If the initial request fails with a connectivity error and a remote
  /// fallback URL exists, re-resolves the active URL and retries once.
  Future<http.Response> _resilientGet(
    String path, {
    Map<String, String>? queryParams,
    Map<String, String>? headers,
  }) async {
    try {
      return await _client
          .get(_uri(path, queryParams), headers: headers ?? _headers)
          .timeout(const Duration(seconds: 15));
    } on TimeoutException {
      // fall through to retry
    } on SocketException {
      // fall through to retry
    } on http.ClientException {
      // fall through to retry
    }

    // Retry with resolved URL
    await resolveActiveUrl();
    return _client
        .get(_uri(path, queryParams), headers: headers ?? _headers)
        .timeout(const Duration(seconds: 15));
  }

  Future<http.Response> _resilientPost(
    String path, {
    Map<String, String>? headers,
    String? body,
  }) async {
    try {
      return await _client
          .post(_uri(path), headers: headers ?? _headers, body: body)
          .timeout(const Duration(seconds: 15));
    } on TimeoutException {
      // fall through to retry
    } on SocketException {
      // fall through to retry
    } on http.ClientException {
      // fall through to retry
    }

    await resolveActiveUrl();
    return _client
        .post(_uri(path), headers: headers ?? _headers, body: body)
        .timeout(const Duration(seconds: 15));
  }

  Future<http.Response> _resilientDelete(
    String path, {
    Map<String, String>? headers,
  }) async {
    try {
      return await _client
          .delete(_uri(path), headers: headers ?? _headers)
          .timeout(const Duration(seconds: 15));
    } on TimeoutException {
      // fall through to retry
    } on SocketException {
      // fall through to retry
    } on http.ClientException {
      // fall through to retry
    }

    await resolveActiveUrl();
    return _client
        .delete(_uri(path), headers: headers ?? _headers)
        .timeout(const Duration(seconds: 15));
  }

  // ---------------------------------------------------------------------------
  // Auth
  // ---------------------------------------------------------------------------

  /// Login to the webapp. Returns the userid on success.
  Future<String> login({
    required String userid,
    required String password,
  }) async {
    // Resolve the best URL before the login attempt to give the user the
    // fastest path.
    await resolveActiveUrl();

    await ClientLogger.instance.log(
      tag: 'WEB',
      message: 'Webapp login target=${_uri('/api/login')}',
    );

    final response = await _resilientPost(
      '/api/login',
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'userid': userid, 'password': password}),
    );

    if (response.statusCode != 200) {
      final body = _tryDecodeJson(response.body);
      throw StateError(body?['error'] as String? ??
          'Webapp login failed (${response.statusCode})');
    }

    // Extract Set-Cookie headers for subsequent requests
    _extractCookies(response);

    final json = jsonDecode(response.body) as Map<String, dynamic>;
    _userid = json['userid'] as String?;
    if (_userid == null || _userid!.isEmpty) {
      throw StateError('Webapp login response missing userid');
    }

    await ClientLogger.instance.log(
      tag: 'WEB',
      message: 'Webapp login success userid=$_userid',
    );
    return _userid!;
  }

  /// Check if an existing session is still valid.
  Future<bool> checkAuth() async {
    try {
      final response = await _resilientGet('/api/auth/check');
      if (response.statusCode == 200) {
        final json = jsonDecode(response.body) as Map<String, dynamic>;
        if (json['authenticated'] == true) {
          _userid = json['userid'] as String?;
          return true;
        }
      }
    } catch (e) {
      await ClientLogger.instance.log(
        tag: 'WEB',
        message: 'Auth check failed: $e',
      );
    }
    return false;
  }

  /// Logout from the webapp.
  Future<void> logout() async {
    try {
      await _resilientPost('/api/logout');
    } catch (_) {}
    _userid = null;
    _cookieHeader = null;
  }

  /// Change the user's password.
  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    final response = await _resilientPost(
      '/api/auth/change-password',
      body: jsonEncode({
        'current_password': currentPassword,
        'new_password': newPassword,
      }),
    );
    if (response.statusCode != 200) {
      final body = _tryDecodeJson(response.body);
      throw StateError(body?['error'] as String? ?? 'Password change failed');
    }
  }

  // ---------------------------------------------------------------------------
  // Dashboard
  // ---------------------------------------------------------------------------

  Future<DashboardStats> fetchDashboardStats() async {
    final response = await _resilientGet(
      '/api/dashboard/stats',
      queryParams: {'userid': _userid ?? ''},
    );
    _assertOk(response, 'dashboard stats');
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return DashboardStats.fromJson(json);
  }

  // ---------------------------------------------------------------------------
  // Timeline
  // ---------------------------------------------------------------------------

  Future<List<TimelineGroup>> fetchTimeline({String? type, String? search}) async {
    final params = <String, String>{'userid': _userid ?? ''};
    if (type != null) params['type'] = type;
    if (search != null && search.isNotEmpty) params['search'] = search;

    final response = await _resilientGet('/api/timeline', queryParams: params);
    _assertOk(response, 'timeline');
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    final groups = json['groups'] as List<dynamic>? ?? [];
    return groups
        .map((g) => TimelineGroup.fromJson(g as Map<String, dynamic>))
        .toList();
  }

  /// Trigger a server-side scan for new files.
  Future<void> scanFiles() async {
    await _resilientPost(
      '/api/scan',
      body: jsonEncode({'userid': _userid ?? ''}),
    );
  }

  // ---------------------------------------------------------------------------
  // Albums
  // ---------------------------------------------------------------------------

  Future<List<Album>> fetchAlbums() async {
    final response = await _resilientGet(
      '/api/albums',
      queryParams: {'userid': _userid ?? ''},
    );
    _assertOk(response, 'albums');
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    final albums = json['albums'] as List<dynamic>? ?? [];
    return albums
        .map((a) => Album.fromJson(a as Map<String, dynamic>))
        .toList();
  }

  Future<int?> createAlbum({
    required String name,
    String description = '',
  }) async {
    final response = await _resilientPost(
      '/api/albums/create',
      body: jsonEncode({
        'name': name,
        'description': description,
        'album_type': 'manual',
      }),
    );
    _assertOk(response, 'create album');
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return json['album_id'] as int?;
  }

  Future<void> deleteAlbum(int albumId) async {
    final response = await _resilientDelete('/api/albums/$albumId');
    _assertOk(response, 'delete album');
  }

  Future<List<Photo>> fetchAlbumPhotos(int albumId) async {
    final response = await _resilientGet(
      '/api/albums/$albumId/photos',
      queryParams: {'userid': _userid ?? ''},
    );
    _assertOk(response, 'album photos');
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    final photos = json['photos'] as List<dynamic>? ?? [];
    return photos
        .map((p) => Photo.fromJson(p as Map<String, dynamic>))
        .toList();
  }

  Future<void> addPhotosToAlbum(int albumId, List<int> photoIds) async {
    final response = await _resilientPost(
      '/api/albums/$albumId/add-photos',
      body: jsonEncode({'photo_ids': photoIds}),
    );
    _assertOk(response, 'add photos to album');
  }

  Future<void> removePhotosFromAlbum(int albumId, List<int> photoIds) async {
    final response = await _resilientPost(
      '/api/albums/$albumId/remove-photos',
      body: jsonEncode({'photo_ids': photoIds}),
    );
    _assertOk(response, 'remove photos from album');
  }

  // ---------------------------------------------------------------------------
  // People
  // ---------------------------------------------------------------------------

  Future<List<Person>> fetchPeople() async {
    final response = await _resilientGet(
      '/api/people',
      queryParams: {'userid': _userid ?? ''},
    );
    _assertOk(response, 'people');
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    final people = json['people'] as List<dynamic>? ?? [];
    return people
        .map((p) => Person.fromJson(p as Map<String, dynamic>))
        .toList();
  }

  Future<({Person person, List<Photo> photos})> fetchPersonPhotos(
      int personId) async {
    final response = await _resilientGet(
      '/api/people/$personId/photos',
      queryParams: {'userid': _userid ?? ''},
    );
    _assertOk(response, 'person photos');
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    final person = Person.fromJson(json['person'] as Map<String, dynamic>? ?? {'id': personId, 'name': 'Unknown'});
    final photos = (json['photos'] as List<dynamic>? ?? [])
        .map((p) => Photo.fromJson(p as Map<String, dynamic>))
        .toList();
    return (person: person, photos: photos);
  }

  Future<void> updatePersonName(int id, String name) async {
    final response = await _resilientPost(
      '/api/people/update',
      body: jsonEncode({'id': id, 'name': name}),
    );
    _assertOk(response, 'update person');
  }

  Future<void> deletePerson(int id) async {
    final response = await _resilientPost(
      '/api/people/delete',
      body: jsonEncode({'id': id}),
    );
    _assertOk(response, 'delete person');
  }

  // ---------------------------------------------------------------------------
  // Search
  // ---------------------------------------------------------------------------

  Future<List<Photo>> search({
    String? description,
    List<int>? personIds,
  }) async {
    final response = await _resilientPost(
      '/api/search',
      body: jsonEncode({
        if (description != null) 'description': description,
        if (personIds != null) 'person_ids': personIds,
      }),
    );
    _assertOk(response, 'search');
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    final results = json['results'] as List<dynamic>? ?? [];
    return results
        .map((p) => Photo.fromJson(p as Map<String, dynamic>))
        .toList();
  }

  // ---------------------------------------------------------------------------
  // Discover / Memories
  // ---------------------------------------------------------------------------

  Future<List<Memory>> fetchMemories() async {
    final response = await _resilientGet(
      '/api/discover/memories',
      queryParams: {'userid': _userid ?? ''},
    );
    _assertOk(response, 'memories');
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    final memories = json['memories'] as List<dynamic>? ?? [];
    return memories
        .map((m) => Memory.fromJson(m as Map<String, dynamic>))
        .toList();
  }

  // ---------------------------------------------------------------------------
  // Sharing
  // ---------------------------------------------------------------------------

  Future<void> sharePhoto(int photoId, List<String> recipients) async {
    final response = await _resilientPost(
      '/api/share',
      body: jsonEncode({'photo_id': photoId, 'recipients': recipients}),
    );
    _assertOk(response, 'share photo');
  }

  Future<void> unshareReceivedPhoto(int photoId) async {
    final response = await _resilientPost(
      '/api/unshare/received',
      body: jsonEncode({'photo_id': photoId}),
    );
    _assertOk(response, 'unshare received photo');
  }

  Future<List<Map<String, dynamic>>> fetchUsersList() async {
    final response = await _resilientGet('/api/users/list');
    _assertOk(response, 'users list');
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return (json['users'] as List<dynamic>? ?? [])
        .map((u) => u as Map<String, dynamic>)
        .toList();
  }

  // ---------------------------------------------------------------------------
  // Guests
  // ---------------------------------------------------------------------------

  Future<List<Map<String, dynamic>>> fetchGuests() async {
    final response = await _resilientGet(
      '/api/guests/list',
      queryParams: {'userid': _userid ?? ''},
    );
    _assertOk(response, 'guests');
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return (json['guests'] as List<dynamic>? ?? [])
        .map((g) => g as Map<String, dynamic>)
        .toList();
  }

  Future<void> inviteGuest({
    required String email,
    required String password,
    int durationDays = 30,
  }) async {
    final response = await _resilientPost(
      '/api/guests/invite',
      body: jsonEncode({
        'userid': _userid,
        'email': email,
        'password': password,
        'duration_days': durationDays,
      }),
    );
    _assertOk(response, 'invite guest');
  }

  Future<void> revokeGuest(String email) async {
    final response = await _resilientPost(
      '/api/guests/revoke',
      body: jsonEncode({'userid': _userid, 'email': email}),
    );
    _assertOk(response, 'revoke guest');
  }

  Future<void> deleteGuest(String email) async {
    final response = await _resilientPost(
      '/api/guests/delete',
      body: jsonEncode({'userid': _userid, 'email': email}),
    );
    _assertOk(response, 'delete guest');
  }

  Future<void> reactivateGuest(String email, {int durationDays = 30}) async {
    final response = await _resilientPost(
      '/api/guests/reactivate',
      body: jsonEncode({
        'userid': _userid,
        'email': email,
        'duration_days': durationDays,
      }),
    );
    _assertOk(response, 'reactivate guest');
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  void _extractCookies(http.Response response) {
    final setCookieHeader = response.headers['set-cookie'];
    if (setCookieHeader != null) {
      // Parse Set-Cookie and store for subsequent requests
      final cookies = <String>[];
      for (final part in setCookieHeader.split(',')) {
        final cookiePart = part.split(';').first.trim();
        if (cookiePart.contains('=')) {
          cookies.add(cookiePart);
        }
      }
      if (cookies.isNotEmpty) {
        _cookieHeader = cookies.join('; ');
      }
    }
  }

  void _assertOk(http.Response response, String operation) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      final body = _tryDecodeJson(response.body);
      throw StateError(body?['error'] as String? ??
          '$operation failed (${response.statusCode})');
    }
  }

  Map<String, dynamic>? _tryDecodeJson(String body) {
    try {
      return jsonDecode(body) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }
}
