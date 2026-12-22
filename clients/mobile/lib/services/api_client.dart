import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../theme/ios_theme.dart';
import 'media_metadata.dart';

class ApiException implements Exception {
  final int statusCode;
  final String message;
  final bool isUnauthorized;
  final bool isNetworkError;

  const ApiException({
    this.statusCode = 0,
    required this.message,
    this.isUnauthorized = false,
    this.isNetworkError = false,
  });

  @override
  String toString() => message;
}

bool isUnauthorizedError(Object error) => error is ApiException && error.isUnauthorized;

bool isNetworkError(Object error) =>
    (error is ApiException && error.isNetworkError) ||
    error is SocketException ||
    error is TimeoutException ||
    error is http.ClientException;

String friendlyApiErrorMessage(Object error) {
  if (isUnauthorizedError(error)) {
    return IOSTheme.tr('登录已过期', 'Session expired');
  }
  if (isNetworkError(error)) {
    return IOSTheme.tr('网络不可用', 'Network unavailable');
  }
  if (error is ApiException) {
    return error.message;
  }
  final raw = error.toString().replaceFirst(RegExp(r'^Exception:\s*'), '');
  final lower = raw.toLowerCase();
  if (lower.contains('socketexception') ||
      lower.contains('failed host lookup') ||
      lower.contains('connection refused') ||
      lower.contains('network is unreachable') ||
      lower.contains('timed out') ||
      lower.contains('clientexception')) {
    return IOSTheme.tr('网络不可用', 'Network unavailable');
  }
  if (lower.contains('401')) {
    return IOSTheme.tr('登录已过期', 'Session expired');
  }
  return raw;
}

class UserProfile {
  final int id;
  final String username;
  final String email;
  final String avatarUrl;
  final String role;
  final String tier;
  final String pinnedStorageId;
  final String lastLoginRegion;
  final String lastLoginIp;
  final int quotaBytes;
  final int usedBytes;

  const UserProfile({
    required this.id,
    required this.username,
    this.email = '',
    this.avatarUrl = '',
    this.role = 'user',
    this.tier = 'free',
    this.pinnedStorageId = '',
    this.lastLoginRegion = '',
    this.lastLoginIp = '',
    this.quotaBytes = 5 * 1024 * 1024 * 1024,
    this.usedBytes = 0,
  });

  int get freeBytes => (quotaBytes - usedBytes) > 0 ? (quotaBytes - usedBytes) : 0;
  double get usageRatio => quotaBytes > 0 ? (usedBytes / quotaBytes).clamp(0.0, 1.0) : 0.0;

  factory UserProfile.fromJson(Map<String, dynamic> json) {
    return UserProfile(
      id: (json['id'] ?? json['ID'] ?? 0) as int,
      username: (json['username'] ?? '') as String,
      email: (json['email'] ?? '') as String,
      avatarUrl: (json['avatar_url'] ?? '') as String,
      role: (json['role'] ?? 'user') as String,
      tier: (json['tier'] ?? 'free') as String,
      pinnedStorageId: (json['pinned_storage_id'] ?? '') as String,
      lastLoginRegion: (json['last_login_region'] ?? '') as String,
      lastLoginIp: (json['last_login_ip'] ?? '') as String,
      quotaBytes: (json['quota_bytes'] ?? (5 * 1024 * 1024 * 1024)) as int,
      usedBytes: (json['used_bytes'] ?? 0) as int,
    );
  }
}

class MediaAsset {
  final int id;
  final String originalFilename;
  final String mediaType;
  final String assetCategory;
  final String mimeType;
  final String storageTier;
  final String restoreStatus;
  final int sizeBytes;
  final int width;
  final int height;
  final int durationMs;
  final String format;
  final String location;
  final double? latitude;
  final double? longitude;
  final String exifJson;
  final String albumGroup;
  final bool isScreenshot;
  final bool isPrivate;
  final String pairedVideoHash;
  final String primaryObjectHash;
  final String thumbSmHash;
  final String thumbMdHash;
  final String deviceId;
  final String capturedAt;
  final String uploadedAt;
  final String createdAt;
  final String archiveAfterAt;

  MediaAsset({
    required this.id,
    required this.originalFilename,
    required this.mediaType,
    this.assetCategory = '',
    this.mimeType = '',
    required this.storageTier,
    required this.restoreStatus,
    required this.sizeBytes,
    this.width = 0,
    this.height = 0,
    this.durationMs = 0,
    this.format = '',
    this.location = '',
    this.latitude,
    this.longitude,
    this.exifJson = '',
    this.albumGroup = 'camera',
    required this.isScreenshot,
    this.isPrivate = false,
    required this.pairedVideoHash,
    this.primaryObjectHash = '',
    this.thumbSmHash = '',
    this.thumbMdHash = '',
    this.deviceId = '',
    this.capturedAt = '',
    this.uploadedAt = '',
    this.createdAt = '',
    this.archiveAfterAt = '',
  });

  DateTime get displayTime {
    for (final raw in [capturedAt, uploadedAt, createdAt]) {
      if (raw.isNotEmpty) {
        final dt = DateTime.tryParse(raw);
        if (dt != null && dt.year >= 1971) return dt.toLocal();
      }
    }
    return DateTime.fromMillisecondsSinceEpoch(0);
  }

  bool get hasCapturedTime {
    if (capturedAt.isEmpty) return false;
    final dt = DateTime.tryParse(capturedAt);
    return dt != null && dt.year >= 1971;
  }

  factory MediaAsset.fromJson(Map<String, dynamic> json) {
    final cap = (json['captured_at'] ?? json['CapturedAt'] ?? '') as String;
    final up = (json['uploaded_at'] ?? json['UploadedAt'] ?? '') as String;
    final cr = (json['created_at'] ?? json['CreatedAt'] ?? '') as String;
    final arch = (json['archive_after_at'] ?? json['ArchiveAfterAt'] ?? '') as String;
    final latRaw = json['latitude'] ?? json['Latitude'];
    final lngRaw = json['longitude'] ?? json['Longitude'];
    var lat = latRaw is num ? latRaw.toDouble() : null;
    var lng = lngRaw is num ? lngRaw.toDouble() : null;
    final exifStr = (json['exif_json'] ?? json['ExifJSON'] ?? '') as String;
    if ((lat == null || lng == null) && exifStr.isNotEmpty && exifStr != '{}') {
      try {
        final decoded = jsonDecode(exifStr);
        if (decoded is Map) {
          final eLat = decoded['latitude'];
          final eLng = decoded['longitude'];
          if (eLat is num && eLng is num) {
            lat ??= eLat.toDouble();
            lng ??= eLng.toDouble();
          }
        }
      } catch (_) {}
    }
    return MediaAsset(
      id: (json['id'] ?? json['ID'] ?? 0) as int,
      originalFilename: (json['original_filename'] ?? json['OriginalFilename'] ?? '') as String,
      mediaType: (json['media_type'] ?? json['MediaType'] ?? 'photo') as String,
      assetCategory: (json['asset_category'] ?? json['AssetCategory'] ?? '') as String,
      mimeType: (json['mime_type'] ?? json['MimeType'] ?? '') as String,
      storageTier: (json['storage_tier'] ?? json['StorageTier'] ?? 'STANDARD') as String,
      restoreStatus: (json['restore_status'] ?? json['RestoreStatus'] ?? 'NONE') as String,
      sizeBytes: (json['size_bytes'] ?? json['SizeBytes'] ?? 0) as int,
      width: (json['width'] ?? json['Width'] ?? 0) as int,
      height: (json['height'] ?? json['Height'] ?? 0) as int,
      durationMs: (json['duration_ms'] ?? json['DurationMs'] ?? 0) as int,
      format: (json['format'] ?? json['Format'] ?? '') as String,
      location: (json['location'] ?? json['Location'] ?? '') as String,
      latitude: lat,
      longitude: lng,
      exifJson: exifStr,
      albumGroup: (json['album_group'] ?? json['AlbumGroup'] ?? 'camera') as String,
      isScreenshot: (json['is_screenshot'] ?? json['IsScreenshot'] ?? false) as bool,
      isPrivate: (json['is_private'] ?? json['IsPrivate'] ?? false) as bool,
      pairedVideoHash: ((json['paired_video_hash'] ?? json['PairedVideoHash'] ?? '') as String).trim(),
      primaryObjectHash: ((json['primary_object_hash'] ?? json['PrimaryObjectHash'] ?? '') as String).trim(),
      thumbSmHash: ((json['thumb_sm_hash'] ?? json['ThumbSMHash'] ?? '') as String).trim(),
      thumbMdHash: ((json['thumb_md_hash'] ?? json['ThumbMDHash'] ?? '') as String).trim(),
      deviceId: (json['device_id'] ?? json['DeviceId'] ?? '') as String,
      capturedAt: cap,
      uploadedAt: up,
      createdAt: cr.isNotEmpty ? cr : (cap.isNotEmpty ? cap : up),
      archiveAfterAt: arch,
    );
  }

  bool get hasCoordinates =>
      latitude != null && longitude != null && (latitude!.abs() > 0.0001 || longitude!.abs() > 0.0001);

  bool get hasLocation => location.trim().isNotEmpty || hasCoordinates;

  String get displayCoordinates {
    if (!hasCoordinates) return '';
    return '${latitude!.toStringAsFixed(6)}, ${longitude!.toStringAsFixed(6)} (${formatCoordinates(latitude!, longitude!)})';
  }

  String get displayLocation {
    final loc = location.trim();
    if (hasCoordinates && (loc.isEmpty || (loc.contains('°') && !loc.contains('·')))) {
      final resolved = lookupOfflineCityLocation(latitude!, longitude!);
      if (resolved.isNotEmpty) return resolved;
    }
    if (loc.isNotEmpty) return loc;
    if (hasCoordinates) {
      return formatCoordinates(latitude!, longitude!);
    }
    return '';
  }

  /// Checks whether this asset belongs to one of MyPhoto's 8 album categories.
  bool matchesAlbumCategory(String categoryKey) {
    final key = categoryKey.toLowerCase();
    final grp = albumGroup.toLowerCase();
    final mt = mediaType.toLowerCase();
    switch (key) {
      case 'camera':
        return mt != 'video' && !isScreenshot && (grp.isEmpty || grp == 'camera');
      case 'video':
        return mt == 'video' || grp == 'video';
      case 'screenshot':
        return isScreenshot || assetCategory.toLowerCase() == 'screenshot' || grp == 'screenshot';
      case 'people':
        return grp == 'people' || grp == 'selfie' || hasPersonExif;
      case 'location':
        return hasLocation || grp == 'location';
      case 'document':
        return grp == 'document';
      case 'idcard':
        return grp == 'idcard';
      case 'selfie':
        return grp == 'selfie';
      default:
        return false;
    }
  }

  bool get isArchivePendingRestore => storageTier == 'ARCHIVE' && restoreStatus != 'RESTORED';
  bool get isLivePhoto => pairedVideoHash.trim().isNotEmpty;

  /// Returns the original device folder relative path recorded in EXIF on upload, if any.
  String get originalRelativePath {
    if (exifJson.isNotEmpty && exifJson != '{}') {
      try {
        final decoded = jsonDecode(exifJson);
        if (decoded is Map) {
          final rp = (decoded['relative_path'] ?? '').toString().trim();
          if (rp.isNotEmpty) return rp;
        }
      } catch (_) {}
    }
    return '';
  }

  bool get hasPersonExif {
    if (exifJson.isNotEmpty && exifJson != '{}') {
      try {
        final decoded = jsonDecode(exifJson);
        if (decoded is Map) {
          if (decoded['has_person'] == true) return true;
          final fc = decoded['face_count'];
          if (fc is num && fc > 0) return true;
        }
      } catch (_) {}
    }
    return false;
  }

  bool get hasCameraExif {
    if (exifJson.isNotEmpty && exifJson != '{}') {
      try {
        final decoded = jsonDecode(exifJson);
        if (decoded is Map) {
          final make = (decoded['make'] ?? '').toString().trim();
          final model = (decoded['model'] ?? '').toString().trim();
          if (make.isNotEmpty || model.isNotEmpty) return true;
        }
      } catch (_) {}
    }
    return false;
  }

  /// Returns true if this asset originated from the phone camera's default album.
  bool get belongsToCameraAlbum {
    if (isScreenshot || albumGroup.toLowerCase() == 'screenshot') return false;
    final rel = originalRelativePath
        .trim()
        .replaceAll('\\', '/')
        .replaceAll(RegExp(r'^/+|/+$'), '')
        .toLowerCase();
    if (rel.contains('screenshot')) return false;
    if (rel.isNotEmpty) {
      return rel == 'dcim' ||
          rel.startsWith('dcim/') ||
          rel == 'camera' ||
          rel == 'pictures/camera';
    }
    return hasCameraExif;
  }

  String thumbCacheKey(String baseUrl, {String variant = 'thumb_sm'}) {
    final hash = variant == 'thumb_md'
        ? (thumbMdHash.isNotEmpty ? thumbMdHash : thumbSmHash)
        : thumbSmHash;
    if (hash.isNotEmpty) {
      final tag = hash.length > 12 ? hash.substring(0, 12) : hash;
      return '${baseUrl}_asset_${id}_${variant}_$tag';
    }
    return '${baseUrl}_asset_${id}_$variant';
  }
}

class MeshImageApiClient {
  static final ValueNotifier<UserProfile?> sharedProfile = ValueNotifier<UserProfile?>(null);

  final String baseUrl;
  final http.Client _http;
  String token;
  String _privateToken = '';
  VoidCallback? onUnauthorized;
  ValueChanged<String>? onTokenRefreshed;

  MeshImageApiClient({
    required this.baseUrl,
    this.token = '',
    http.Client? client,
    this.onUnauthorized,
    this.onTokenRefreshed,
  }) : _http = client ?? http.Client();

  String get _cleanBase => baseUrl.replaceAll(RegExp(r'/$'), '');

  Map<String, String> _headers({bool json = true}) {
    final h = <String, String>{};
    if (json) h['Content-Type'] = 'application/json';
    if (token.isNotEmpty) h['Authorization'] = 'Bearer $token';
    return h;
  }

  Future<http.Response> _send(
    Future<http.Response> Function() request,
    String op, {
    bool notifyUnauthorized = true,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final http.Response res;
    try {
      res = await request().timeout(timeout);
    } on TimeoutException {
      throw ApiException(
        isNetworkError: true,
        message: IOSTheme.tr('连接超时', 'Timed out'),
      );
    } on SocketException {
      throw ApiException(
        isNetworkError: true,
        message: IOSTheme.tr('网络不可用', 'Network unavailable'),
      );
    } on http.ClientException {
      throw ApiException(
        isNetworkError: true,
        message: IOSTheme.tr('连接失败', 'Connection failed'),
      );
    }
    if (res.statusCode == 401) {
      if (notifyUnauthorized) {
        onUnauthorized?.call();
      }
      throw ApiException(
        statusCode: 401,
        isUnauthorized: true,
        message: IOSTheme.tr('登录已过期', 'Session expired'),
      );
    }
    if (res.statusCode >= 300) {
      throw ApiException(
        statusCode: res.statusCode,
        message: res.statusCode >= 500
            ? IOSTheme.tr('服务异常 (${res.statusCode})', 'Server error (${res.statusCode})')
            : '$op (${res.statusCode})',
      );
    }
    return res;
  }

  Future<({String token, int userId})> login({required String username, String password = '', String deviceId = 'flutter-ios'}) async {
    final res = await _send(
      () => _http.post(
        Uri.parse('$_cleanBase/app/v1/auth/login'),
        headers: _headers(),
        body: jsonEncode({'username': username, 'password': password, 'device_id': deviceId}),
      ),
      'Login failed',
      notifyUnauthorized: false,
    );
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    token = (data['token'] ?? '') as String;
    final uid = (data['user_id'] ?? 1) as int;
    return (token: token, userId: uid);
  }

  Future<Map<String, dynamic>> getOIDCConfig() async {
    final res = await _send(
      () => _http.get(Uri.parse('$_cleanBase/app/v1/auth/oidc/config')),
      'OIDC config failed',
      notifyUnauthorized: false,
    );
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> loginWithOIDC({String idToken = '', String code = '', String redirectUri = '', String codeVerifier = ''}) async {
    final res = await _send(
      () => _http.post(
        Uri.parse('$_cleanBase/app/v1/auth/oidc/callback'),
        headers: _headers(),
        body: jsonEncode({
          'id_token': idToken,
          'code': code,
          'redirect_uri': redirectUri,
          'code_verifier': codeVerifier,
        }),
      ),
      'OIDC login failed',
      notifyUnauthorized: false,
    );
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    token = (data['token'] ?? '') as String;
    return data;
  }

  Future<String?> refreshSession() async {
    if (token.isEmpty) return null;
    try {
      final res = await _send(
        () => _http.post(
          Uri.parse('$_cleanBase/app/v1/auth/refresh'),
          headers: _headers(json: false),
        ),
        'Refresh session failed',
        notifyUnauthorized: false,
      );
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final nextToken = (data['token'] ?? '').toString().trim();
      if (nextToken.isNotEmpty) {
        token = nextToken;
        onTokenRefreshed?.call(nextToken);
      }
      final rawUser = data['user'];
      if (rawUser is Map<String, dynamic>) {
        sharedProfile.value = UserProfile.fromJson(rawUser);
      }
      return token;
    } on ApiException catch (e) {
      if (e.statusCode == 404) {
        // Older server without /auth/refresh: validate current token via /auth/me.
        await getMe(notifyUnauthorized: false);
        return token;
      }
      rethrow;
    }
  }

  static final Map<int, List<MediaAsset>> _albumsMemCache = {};
  static final ValueNotifier<int> albumsChangeRevision = ValueNotifier<int>(0);

  Future<List<MediaAsset>> getCachedAlbums(int userId) async {
    final mem = _albumsMemCache[userId];
    if (mem != null && mem.isNotEmpty) {
      return mem.where((a) => !a.isPrivate).toList();
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('meshimage_albums_cache_v1_$userId');
      if (raw != null && raw.isNotEmpty) {
        final data = jsonDecode(raw) as Map<String, dynamic>;
        final list = (data['assets'] as List<dynamic>? ?? []);
        final parsed = list
            .map((e) => MediaAsset.fromJson(e as Map<String, dynamic>))
            .where((a) => !a.isPrivate)
            .toList();
        _albumsMemCache[userId] = parsed;
        return List<MediaAsset>.from(parsed);
      }
    } catch (_) {}
    return const [];
  }

  Future<List<MediaAsset>> syncAlbums({
    required int userId,
    int groupId = 0,
    int cursor = 0,
    bool excludeScreenshots = false,
  }) async {
    final uri = Uri.parse('$_cleanBase/app/v1/albums/sync').replace(queryParameters: {
      'user_id': '$userId',
      'group_id': '$groupId',
      'cursor': '$cursor',
      'exclude_screenshots': '$excludeScreenshots',
    });
    final res = await _send(() => _http.get(uri, headers: _headers(json: false)), 'Sync failed');
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final list = (data['assets'] as List<dynamic>? ?? []);
    final parsed = list
        .map((e) => MediaAsset.fromJson(e as Map<String, dynamic>))
        .where((a) => !a.isPrivate)
        .toList();
    if (groupId == 0 && cursor == 0 && !excludeScreenshots) {
      _albumsMemCache[userId] = parsed;
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('meshimage_albums_cache_v1_$userId', res.body);
      } catch (_) {}
    }
    return parsed;
  }

  Future<Set<String>> batchCheck(List<String> hashes) async {
    final res = await _send(
      () => _http.post(
        Uri.parse('$_cleanBase/app/v1/backup/batch-check'),
        headers: _headers(),
        body: jsonEncode({'hashes': hashes}),
      ),
      'batchCheck failed',
    );
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    return (data['existing'] as List<dynamic>? ?? []).map((e) => e.toString()).toSet();
  }

  Future<void> uploadBytesAndCommit({
    required int userId,
    required String filename,
    required Uint8List bytes,
    String mediaType = 'IMAGE',
    bool isScreenshot = false,
    DateTime? capturedAt,
    int width = 0,
    int height = 0,
    int durationMs = 0,
    String format = '',
    String mimeType = '',
    double? latitude,
    double? longitude,
    String location = '',
    Map<String, dynamic>? exif,
    String albumGroup = '',
  }) async {
    final hash = sha256.convert(bytes).toString();
    final extracted = extractFullMediaMetadata(
      bytes,
      filename: filename,
      mediaType: mediaType,
      isScreenshot: isScreenshot,
    );
    final effectiveCapturedAt = capturedAt ?? extracted.capturedAt;
    final effectiveWidth = width > 0 ? width : extracted.width;
    final effectiveHeight = height > 0 ? height : extracted.height;
    final effectiveDurationMs = durationMs > 0 ? durationMs : extracted.durationMs;
    final effectiveFormat = format.isNotEmpty ? format : extracted.format;
    final effectiveMime = mimeType.isNotEmpty
        ? mimeType
        : (extracted.mimeType.isNotEmpty
            ? extracted.mimeType
            : (mediaType.toUpperCase() == 'VIDEO' ? 'video/mp4' : 'image/jpeg'));
    final effectiveLat = latitude ?? extracted.latitude;
    final effectiveLng = longitude ?? extracted.longitude;
    final effectiveLocation = location.isNotEmpty
        ? location
        : ((effectiveLat != null && effectiveLng != null)
            ? lookupOfflineCityLocation(effectiveLat, effectiveLng)
            : extracted.location);
    final effectiveExif = (exif != null && exif.isNotEmpty) ? exif : extracted.exif;
    final effectiveGroup = albumGroup.isNotEmpty ? albumGroup : extracted.albumGroup;
    final ct = effectiveMime;
    String storageNodeId = '';
    final existing = await batchCheck([hash]);
    if (!existing.contains(hash)) {
      final initRes = await _http.post(
        Uri.parse('$_cleanBase/app/v1/backup/upload-init'),
        headers: _headers(),
        body: jsonEncode({
          'region': '',
          'replicas': 2,
          'object_hash': hash,
          'content_type': ct,
          'size_bytes': bytes.length,
        }),
      );
      if (initRes.statusCode >= 300) throw Exception('uploadInit failed');
      final initData = jsonDecode(initRes.body) as Map<String, dynamic>;
      if (initData['direct_upload'] == true && (initData['upload_url'] as String? ?? '').isNotEmpty) {
        final uploadUrl = initData['upload_url'] as String;
        storageNodeId = (initData['target_node_id'] ?? '') as String;
        final rawHdrs = (initData['upload_headers'] as Map?) ?? {};
        final directHdrs = <String, String>{};
        for (final entry in rawHdrs.entries) {
          directHdrs[entry.key.toString()] = entry.value.toString();
        }
        if (!directHdrs.containsKey('Content-Type')) {
          directHdrs['Content-Type'] = ct;
        }
        final putRes = await _http.put(Uri.parse(uploadUrl), headers: directHdrs, body: bytes);
        if (putRes.statusCode >= 300) throw Exception('Direct PUT failed: ${putRes.statusCode}');
      } else {
        final path = initData['upload_path'] as String;
        final putRes = await _http.put(
          Uri.parse('$_cleanBase$path'),
          headers: _headers(json: false)..['Content-Type'] = ct,
          body: bytes,
        );
        if (putRes.statusCode >= 300) throw Exception('PUT object failed: ${putRes.statusCode}');
      }
    }
    final commitRes = await _http.post(
      Uri.parse('$_cleanBase/app/v1/backup/commit'),
      headers: _headers(),
      body: jsonEncode({
        'owner_id': userId,
        'original_filename': filename,
        'media_type': mediaType.toUpperCase() == 'VIDEO' ? 'video' : 'photo',
        'mime_type': ct,
        'format': effectiveFormat,
        'primary_object_hash': hash,
        'size_bytes': bytes.length,
        'is_screenshot': isScreenshot || effectiveGroup == 'screenshot',
        if (effectiveWidth > 0) 'width': effectiveWidth,
        if (effectiveHeight > 0) 'height': effectiveHeight,
        if (effectiveDurationMs > 0) 'duration_ms': effectiveDurationMs,
        if (effectiveLocation.isNotEmpty) 'location': effectiveLocation,
        if (effectiveLat != null) 'latitude': effectiveLat,
        if (effectiveLng != null) 'longitude': effectiveLng,
        if (effectiveExif.isNotEmpty) 'exif_json': jsonEncode(effectiveExif),
        if (effectiveGroup.isNotEmpty) 'album_group': effectiveGroup,
        if (effectiveCapturedAt != null) 'captured_at': effectiveCapturedAt.toUtc().toIso8601String(),
        if (storageNodeId.isNotEmpty) 'storage_node_id': storageNodeId,
      }),
    );
    if (commitRes.statusCode >= 300) {
      throw Exception('commit failed: ${commitRes.statusCode} ${commitRes.body}');
    }
  }

  Future<MediaAsset> requestRestore({required int assetId, required int actorId}) async {
    final res = await _send(
      () => _http.post(
        Uri.parse('$_cleanBase/app/v1/assets/$assetId/restore'),
        headers: _headers(),
        body: jsonEncode({'actor_id': actorId}),
      ),
      'restore failed',
    );
    return MediaAsset.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<UserProfile> getMe({bool notifyUnauthorized = true}) async {
    final res = await _send(
      () => _http.get(Uri.parse('$_cleanBase/app/v1/auth/me'), headers: _headers(json: false)),
      'getMe failed',
      notifyUnauthorized: notifyUnauthorized,
    );
    final profile = UserProfile.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
    sharedProfile.value = profile;
    return profile;
  }

  Future<MediaAsset> updateAsset({
    required int assetId,
    required int actorId,
    String? originalFilename,
    bool? isScreenshot,
    String? thumbSmHash,
    String? thumbMdHash,
  }) async {
    final body = <String, dynamic>{'actor_id': actorId};
    if (originalFilename != null) body['original_filename'] = originalFilename;
    if (isScreenshot != null) body['is_screenshot'] = isScreenshot;
    if (thumbSmHash != null && thumbSmHash.isNotEmpty) body['thumb_sm_hash'] = thumbSmHash;
    if (thumbMdHash != null && thumbMdHash.isNotEmpty) body['thumb_md_hash'] = thumbMdHash;
    final res = await _send(
      () => _http.patch(
        Uri.parse('$_cleanBase/app/v1/assets/$assetId'),
        headers: _headers(),
        body: jsonEncode(body),
      ),
      'update failed',
    );
    return MediaAsset.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<void> deleteAssets({required int actorId, required List<int> assetIds}) async {
    if (assetIds.isEmpty) return;
    final headers = _headers();
    if (_privateToken.isNotEmpty) {
      headers['X-Private-Token'] = _privateToken;
    }
    await _send(
      () => _http.post(
        Uri.parse('$_cleanBase/app/v1/assets/batch-delete'),
        headers: headers,
        body: jsonEncode({'actor_id': actorId, 'asset_ids': assetIds}),
      ),
      'delete failed',
    );
  }

  Future<Map<String, dynamic>> createGroup({required int creatorId, required String name}) async {
    final res = await _send(
      () => _http.post(
        Uri.parse('$_cleanBase/app/v1/groups'),
        headers: _headers(),
        body: jsonEncode({'creator_id': creatorId, 'name': name}),
      ),
      'createGroup failed',
    );
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  Future<void> shareAssets({required int groupId, required int actorId, required List<int> assetIds}) async {
    await _send(
      () => _http.post(
        Uri.parse('$_cleanBase/app/v1/groups/$groupId/shares'),
        headers: _headers(),
        body: jsonEncode({'actor_id': actorId, 'asset_ids': assetIds}),
      ),
      'shareAssets failed',
    );
  }

  Map<String, String> authHeaders() {
    final h = _headers(json: false);
    if (_privateToken.isNotEmpty) {
      h['X-Private-Token'] = _privateToken;
    }
    return h;
  }
  Map<String, String> jsonHeaders() => _headers(json: true);
  http.Client get rawClient => _http;
  String get cleanBaseUrl => _cleanBase;

  Future<Map<String, dynamic>> uploadInit({
    required String hash,
    required String contentType,
    required int sizeBytes,
    String region = '',
    int replicas = 2,
    String variant = '',
  }) async {
    final initRes = await _http.post(
      Uri.parse('$_cleanBase/app/v1/backup/upload-init'),
      headers: _headers(),
      body: jsonEncode({
        'region': region,
        'replicas': replicas,
        'object_hash': hash,
        'content_type': contentType,
        'size_bytes': sizeBytes,
        if (variant.isNotEmpty) 'variant': variant,
      }),
    );
    if (initRes.statusCode >= 300) throw Exception('uploadInit failed: ${initRes.statusCode}');
    return jsonDecode(initRes.body) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> initChunkUpload({
    required int userId,
    required String objectHash,
    required String contentType,
    required int sizeBytes,
    int chunkSize = 512 * 1024,
    String variant = '',
  }) async {
    final res = await _http.post(
      Uri.parse('$_cleanBase/app/v1/backup/chunks/init'),
      headers: _headers(),
      body: jsonEncode({
        'owner_id': userId,
        'object_hash': objectHash,
        'content_type': contentType,
        'size_bytes': sizeBytes,
        'chunk_size': chunkSize,
        if (variant.isNotEmpty) 'variant': variant,
      }),
    );
    if (res.statusCode >= 300) throw Exception('initChunkUpload failed: ${res.statusCode}');
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> putChunk({
    required String uploadId,
    required int index,
    required Uint8List chunk,
  }) async {
    final res = await _http.put(
      Uri.parse('$_cleanBase/app/v1/backup/chunks/$uploadId/$index'),
      headers: _headers(json: false)..['Content-Type'] = 'application/octet-stream',
      body: chunk,
    );
    if (res.statusCode >= 300) throw Exception('putChunk failed: ${res.statusCode}');
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> completeChunkUpload({required String uploadId}) async {
    final res = await _http.post(
      Uri.parse('$_cleanBase/app/v1/backup/chunks/$uploadId/complete'),
      headers: _headers(),
    );
    if (res.statusCode >= 300) throw Exception('completeChunkUpload failed: ${res.statusCode}');
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  Future<void> commitBackupAsset(Map<String, dynamic> payload) async {
    final commitRes = await _http.post(
      Uri.parse('$_cleanBase/app/v1/backup/commit'),
      headers: _headers(),
      body: jsonEncode(payload),
    );
    if (commitRes.statusCode >= 300) {
      throw Exception('commit failed: ${commitRes.statusCode} ${commitRes.body}');
    }
  }

  String mediaUrl(int assetId, {String variant = 'thumb_sm'}) {
    final base = '$_cleanBase/media/v1/assets/$assetId/$variant';
    if (token.isEmpty) return base;
    return '$base?token=${Uri.encodeQueryComponent(token)}';
  }

  Future<MediaAsset> getAsset(int assetId) async {
    final res = await _send(
      () => _http.get(Uri.parse('$_cleanBase/app/v1/assets/$assetId'), headers: _headers(json: false)),
      'getAsset failed',
    );
    return MediaAsset.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  Future<List<SimilarGroup>> getSimilarGroups({required int userId}) async {
    final uri = Uri.parse('$_cleanBase/app/v1/albums/similar-groups').replace(queryParameters: {'user_id': '$userId'});
    final res = await _send(() => _http.get(uri, headers: _headers(json: false)), 'getSimilarGroups failed');
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final raw = (data['groups'] as List<dynamic>? ?? []);
    return raw.map((e) => SimilarGroup.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<FootprintsSummary> getCityFootprints({required int userId, String country = 'CN'}) async {
    final uri = Uri.parse('$_cleanBase/app/v1/albums/footprints').replace(queryParameters: {
      'user_id': '$userId',
      'country': country,
    });
    final res = await _send(() => _http.get(uri, headers: _headers(json: false)), 'getCityFootprints failed');
    return FootprintsSummary.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
  }

  bool get isPrivateAlbumUnlocked => _privateToken.isNotEmpty;

  void lockPrivateAlbum() {
    _privateToken = '';
  }

  Future<({bool hasPin, int count})> getPrivateAlbumStatus() async {
    final res = await _send(
      () => _http.get(Uri.parse('$_cleanBase/app/v1/albums/private/status'), headers: _headers(json: false)),
      'getPrivateAlbumStatus failed',
    );
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    return (hasPin: data['has_pin'] == true, count: (data['count'] ?? 0) as int);
  }

  Future<void> setPrivateAlbumPin({required String pin, String? oldPin}) async {
    final res = await _send(
      () => _http.post(
        Uri.parse('$_cleanBase/app/v1/albums/private/pin'),
        headers: _headers(),
        body: jsonEncode({
          'pin': pin,
          if (oldPin != null && oldPin.isNotEmpty) 'old_pin': oldPin,
        }),
      ),
      'setPrivateAlbumPin failed',
    );
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    _privateToken = (data['private_token'] ?? '').toString();
  }

  Future<void> unlockPrivateAlbum(String pin) async {
    final res = await _send(
      () => _http.post(
        Uri.parse('$_cleanBase/app/v1/albums/private/unlock'),
        headers: _headers(),
        body: jsonEncode({'pin': pin}),
      ),
      'unlockPrivateAlbum failed',
    );
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    _privateToken = (data['private_token'] ?? '').toString();
  }

  Future<List<MediaAsset>> listPrivateAssets() async {
    final headers = _headers(json: false)..['X-Private-Token'] = _privateToken;
    final res = await _send(
      () => _http.get(Uri.parse('$_cleanBase/app/v1/albums/private/assets'), headers: headers),
      'listPrivateAssets failed',
    );
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final list = (data['assets'] as List<dynamic>? ?? []);
    return list.map((e) => MediaAsset.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<int> setAssetsPrivate({required List<int> assetIds, required bool isPrivate}) async {
    final headers = _headers();
    if (!isPrivate && _privateToken.isNotEmpty) {
      headers['X-Private-Token'] = _privateToken;
    }
    final res = await _send(
      () => _http.post(
        Uri.parse('$_cleanBase/app/v1/albums/private/assets'),
        headers: headers,
        body: jsonEncode({
          'asset_ids': assetIds,
          'is_private': isPrivate,
        }),
      ),
      'setAssetsPrivate failed',
    );
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final idSet = assetIds.toSet();
    if (isPrivate) {
      for (final uid in _albumsMemCache.keys.toList()) {
        _albumsMemCache[uid]?.removeWhere((a) => idSet.contains(a.id));
      }
    } else {
      _albumsMemCache.clear();
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final k in prefs.getKeys().where((k) => k.startsWith('meshimage_albums_cache_v1_')).toList()) {
        await prefs.remove(k);
      }
    } catch (_) {}
    albumsChangeRevision.value++;
    return (data['updated'] ?? 0) as int;
  }

  Future<Map<String, dynamic>> uploadDiagnosticLogs({
    required String appVersion,
    required String platform,
    required String deviceModel,
    required String osVersion,
    required String reason,
    String summary = '',
    required List<String> logs,
  }) async {
    final res = await _send(
      () => _http.post(
        Uri.parse('$_cleanBase/app/v1/logs'),
        headers: _headers(),
        body: jsonEncode({
          'app_version': appVersion,
          'platform': platform,
          'device_model': deviceModel,
          'os_version': osVersion,
          'reason': reason,
          'summary': summary,
          'logs': logs,
        }),
      ),
      'uploadDiagnosticLogs failed',
    );
    return jsonDecode(res.body) as Map<String, dynamic>;
  }
}

class SimilarGroup {
  final int recommendedKeepId;
  final List<MediaAsset> assets;

  const SimilarGroup({required this.recommendedKeepId, required this.assets});

  factory SimilarGroup.fromJson(Map<String, dynamic> json) {
    final rawAssets = (json['assets'] as List<dynamic>? ?? []);
    return SimilarGroup(
      recommendedKeepId: (json['recommended_keep_id'] ?? 0) as int,
      assets: rawAssets.map((e) => MediaAsset.fromJson(e as Map<String, dynamic>)).toList(),
    );
  }
}

class CountryFootprintStat {
  final String code;
  final String name;
  final int totalCities;
  final int visitedCities;
  final double visitedPct;

  const CountryFootprintStat({
    required this.code,
    required this.name,
    required this.totalCities,
    required this.visitedCities,
    required this.visitedPct,
  });

  factory CountryFootprintStat.fromJson(Map<String, dynamic> json) {
    return CountryFootprintStat(
      code: (json['code'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      totalCities: (json['total_cities'] ?? 0) as int,
      visitedCities: (json['visited_cities'] ?? 0) as int,
      visitedPct: ((json['visited_pct'] ?? 0) as num).toDouble(),
    );
  }

  Map<String, dynamic> toJson() => {
        'code': code,
        'name': name,
        'total_cities': totalCities,
        'visited_cities': visitedCities,
        'visited_pct': visitedPct,
      };
}

class CityFootprint {
  final String city;
  final String country;
  final double lat;
  final double lng;
  final int count;
  final int level;
  final int coverAssetId;

  const CityFootprint({
    required this.city,
    required this.country,
    required this.lat,
    required this.lng,
    required this.count,
    required this.level,
    this.coverAssetId = 0,
  });

  factory CityFootprint.fromJson(Map<String, dynamic> json) {
    return CityFootprint(
      city: (json['city'] ?? '').toString(),
      country: (json['country'] ?? '').toString(),
      lat: ((json['lat'] ?? 0) as num).toDouble(),
      lng: ((json['lng'] ?? 0) as num).toDouble(),
      count: (json['count'] ?? 0) as int,
      level: (json['level'] ?? 0) as int,
      coverAssetId: (json['cover_asset_id'] ?? 0) as int,
    );
  }

  Map<String, dynamic> toJson() => {
        'city': city,
        'country': country,
        'lat': lat,
        'lng': lng,
        'count': count,
        'level': level,
        'cover_asset_id': coverAssetId,
      };
}

class FootprintsSummary {
  final String country;
  final String countryName;
  final int totalCities;
  final int visitedCities;
  final double visitedPct;
  final int totalPhotos;
  final List<CountryFootprintStat> countries;
  final List<CityFootprint> cities;
  final List<CityFootprint> baseline;

  const FootprintsSummary({
    required this.country,
    required this.countryName,
    required this.totalCities,
    required this.visitedCities,
    required this.visitedPct,
    required this.totalPhotos,
    required this.countries,
    required this.cities,
    required this.baseline,
  });

  factory FootprintsSummary.fromJson(Map<String, dynamic> json) {
    return FootprintsSummary(
      country: (json['country'] ?? 'CN').toString(),
      countryName: (json['country_name'] ?? '中国').toString(),
      totalCities: (json['total_cities'] ?? 0) as int,
      visitedCities: (json['visited_cities'] ?? 0) as int,
      visitedPct: ((json['visited_pct'] ?? 0) as num).toDouble(),
      totalPhotos: (json['total_photos'] ?? 0) as int,
      countries: ((json['countries'] as List<dynamic>?) ?? [])
          .map((e) => CountryFootprintStat.fromJson(e as Map<String, dynamic>))
          .toList(),
      cities: ((json['cities'] as List<dynamic>?) ?? [])
          .map((e) => CityFootprint.fromJson(e as Map<String, dynamic>))
          .toList(),
      baseline: ((json['baseline'] as List<dynamic>?) ?? [])
          .map((e) => CityFootprint.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }

  Map<String, dynamic> toJson() => {
        'country': country,
        'country_name': countryName,
        'total_cities': totalCities,
        'visited_cities': visitedCities,
        'visited_pct': visitedPct,
        'total_photos': totalPhotos,
        'countries': countries.map((e) => e.toJson()).toList(),
        'cities': cities.map((e) => e.toJson()).toList(),
        'baseline': baseline.map((e) => e.toJson()).toList(),
      };
}
