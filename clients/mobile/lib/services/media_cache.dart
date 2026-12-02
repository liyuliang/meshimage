import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

class MediaCacheStats {
  final int fileCount;
  final int totalBytes;

  const MediaCacheStats({required this.fileCount, required this.totalBytes});
}

/// Persistent disk + in-memory cache for thumbnails and full-size photos.
class MediaCacheService {
  static const MethodChannel _channel = MethodChannel('meshimage/updater');
  static final MediaCacheService instance = MediaCacheService();

  final Directory? _overrideDir;
  final http.Client _http;
  final ValueNotifier<int> revision = ValueNotifier<int>(0);

  Directory? _cacheDir;
  final LinkedHashMap<String, Uint8List> _memCache = LinkedHashMap<String, Uint8List>();
  static const int _maxMemItems = 80;
  static const int _maxMemBytes = 32 * 1024 * 1024;
  int _currentMemBytes = 0;

  MediaCacheService({Directory? cacheDir, http.Client? client})
      : _overrideDir = cacheDir,
        _http = client ?? http.Client();

  Future<Directory> resolveDir() async {
    if (_overrideDir != null) {
      if (!_overrideDir.existsSync()) {
        _overrideDir.createSync(recursive: true);
      }
      return _overrideDir;
    }
    if (_cacheDir != null && _cacheDir!.existsSync()) {
      return _cacheDir!;
    }
    try {
      final path = await _channel.invokeMethod<String>('getCacheDir');
      if (path != null && path.isNotEmpty) {
        final d = Directory(path);
        if (!d.existsSync()) d.createSync(recursive: true);
        _cacheDir = d;
        return d;
      }
    } catch (_) {
      // Fallback for desktop/test environments where platform channel is unavailable.
    }
    final fallback = Directory('${Directory.systemTemp.path}${Platform.pathSeparator}meshimage_media_cache');
    if (!fallback.existsSync()) {
      fallback.createSync(recursive: true);
    }
    _cacheDir = fallback;
    return fallback;
  }

  String _fileNameForKey(String cacheKey) {
    final digest = sha256.convert(utf8.encode(cacheKey)).toString();
    return '$digest.bin';
  }

  Future<Uint8List?> getCachedOnly(String cacheKey) async {
    final mem = _memCache[cacheKey];
    if (mem != null) return mem;
    final dir = await resolveDir();
    final file = File('${dir.path}${Platform.pathSeparator}${_fileNameForKey(cacheKey)}');
    if (await file.exists()) {
      final bytes = await file.readAsBytes();
      _putMem(cacheKey, bytes);
      return bytes;
    }
    return null;
  }

  Future<void> putCached(String cacheKey, Uint8List bytes) async {
    if (bytes.isEmpty) return;
    _putMem(cacheKey, bytes);
    final dir = await resolveDir();
    final file = File('${dir.path}${Platform.pathSeparator}${_fileNameForKey(cacheKey)}');
    await file.writeAsBytes(bytes, flush: true);
    revision.value++;
  }

  void _putMem(String cacheKey, Uint8List bytes) {
    if (bytes.lengthInBytes > 4 * 1024 * 1024) return;
    if (_memCache.containsKey(cacheKey)) {
      _currentMemBytes -= _memCache.remove(cacheKey)!.lengthInBytes;
    }
    _memCache[cacheKey] = bytes;
    _currentMemBytes += bytes.lengthInBytes;
    while (_memCache.length > _maxMemItems || _currentMemBytes > _maxMemBytes) {
      if (_memCache.isEmpty) break;
      final oldestKey = _memCache.keys.first;
      _currentMemBytes -= _memCache.remove(oldestKey)!.lengthInBytes;
    }
  }

  Future<Uint8List?> getOrFetch(
    String cacheKey,
    String url, {
    Map<String, String>? headers,
  }) async {
    final mem = _memCache[cacheKey];
    if (mem != null && mem.isNotEmpty) {
      return mem;
    }

    final dir = await resolveDir();
    final file = File('${dir.path}${Platform.pathSeparator}${_fileNameForKey(cacheKey)}');
    if (file.existsSync()) {
      try {
        final diskBytes = await file.readAsBytes();
        if (diskBytes.isNotEmpty) {
          _putMem(cacheKey, diskBytes);
          return diskBytes;
        }
      } catch (_) {}
    }

    final res = await _http
        .get(Uri.parse(url), headers: headers)
        .timeout(const Duration(seconds: 20));
    if (res.statusCode < 200 || res.statusCode >= 300 || res.bodyBytes.isEmpty) {
      throw Exception('HTTP ${res.statusCode}');
    }

    final contentType = (res.headers['content-type'] ?? '').toLowerCase();
    if (contentType.contains('application/json') || contentType.contains('text/html')) {
      throw Exception('Unexpected content-type: $contentType');
    }

    final bytes = res.bodyBytes;
    try {
      final tmp = File('${file.path}.tmp');
      await tmp.writeAsBytes(bytes, flush: true);
      await tmp.rename(file.path);
    } catch (_) {
      try {
        await file.writeAsBytes(bytes, flush: true);
      } catch (_) {}
    }
    _putMem(cacheKey, bytes);
    revision.value++;
    return bytes;
  }

  /// Remove a specific cache entry (memory + disk) so the next getOrFetch re-downloads it.
  Future<void> evict(String cacheKey) async {
    _memCache.remove(cacheKey);
    try {
      final dir = await resolveDir();
      final file = File('${dir.path}${Platform.pathSeparator}${_fileNameForKey(cacheKey)}');
      if (file.existsSync()) {
        await file.delete();
      }
    } catch (_) {}
  }

  Future<MediaCacheStats> stats() async {
    final dir = await resolveDir();
    if (!dir.existsSync()) {
      return const MediaCacheStats(fileCount: 0, totalBytes: 0);
    }
    int count = 0;
    int total = 0;
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is File && !entity.path.endsWith('.tmp')) {
        try {
          total += await entity.length();
          count++;
        } catch (_) {}
      }
    }
    return MediaCacheStats(fileCount: count, totalBytes: total);
  }

  Future<int> clearCache() async {
    _memCache.clear();
    _currentMemBytes = 0;
    try {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    } catch (_) {}

    final prev = await stats();
    final dir = await resolveDir();
    if (dir.existsSync()) {
      await for (final entity in dir.list(followLinks: false)) {
        try {
          await entity.delete(recursive: true);
        } catch (_) {}
      }
    }
    revision.value++;
    return prev.totalBytes;
  }

  static String formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB'];
    var val = bytes.toDouble();
    var idx = 0;
    while (val >= 1024 && idx < units.length - 1) {
      val /= 1024;
      idx++;
    }
    return '${val.toStringAsFixed(idx == 0 ? 0 : 2)} ${units[idx]}';
  }
}
