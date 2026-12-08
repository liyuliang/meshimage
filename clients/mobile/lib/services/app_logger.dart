import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'api_client.dart';
import 'hot_update.dart';

/// Persistent local diagnostic logger with throttled background & manual server reporting.
class AppLogger {
  AppLogger._();
  static final AppLogger instance = AppLogger._();

  static const String _prefsKey = 'meshimage_diag_logs_v1';
  static const int _maxLines = 450;
  static const MethodChannel _galleryChannel = MethodChannel('meshimage/gallery');

  final List<String> _lines = <String>[];
  bool _loaded = false;
  bool _uploading = false;
  bool _deviceProbedOnce = false;
  Timer? _autoFlushTimer;
  Timer? _persistTimer;
  DateTime? _lastAutoUploadAt;
  String _cachedDeviceModel = '';
  String _cachedOsVersion = '';

  final ValueNotifier<String> statusNotifier = ValueNotifier<String>('');

  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(_prefsKey);
      if (saved != null && saved.isNotEmpty) {
        final merged = <String>[...saved, ..._lines];
        _lines
          ..clear()
          ..addAll(merged.length > _maxLines ? merged.sublist(merged.length - _maxLines) : merged);
      }
    } catch (_) {
      // Ignore in headless unit test environments without platform bindings.
    }
  }

  void _schedulePersist() {
    _persistTimer?.cancel();
    _persistTimer = Timer(const Duration(milliseconds: 500), () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setStringList(_prefsKey, List<String>.from(_lines));
      } catch (_) {}
    });
  }

  void log(String tag, String message, {String level = 'INFO'}) {
    final ts = DateTime.now().toIso8601String();
    final safeMsg = message.replaceAll('\r', ' ').replaceAll('\n', ' | ');
    final line = '[$ts][$level][$tag] $safeMsg';
    _lines.add(line);
    if (_lines.length > _maxLines) {
      _lines.removeRange(0, _lines.length - _maxLines);
    }
    if (kDebugMode) {
      debugPrint(line);
    }
    _schedulePersist();
  }

  void info(String tag, String message) => log(tag, message, level: 'INFO');
  void warn(String tag, String message) => log(tag, message, level: 'WARN');
  void error(String tag, String message) => log(tag, message, level: 'ERROR');

  Future<List<String>> snapshotLines() async {
    await _ensureLoaded();
    return List<String>.from(_lines);
  }

  Future<void> clear() async {
    await _ensureLoaded();
    _lines.clear();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_prefsKey);
    } catch (_) {}
  }

  Future<List<String>> _probeDeviceMediaLines() async {
    final probe = <String>[];
    if (Platform.isAndroid) {
      try {
        final raw = await _galleryChannel.invokeMethod<Map<dynamic, dynamic>>('inspectDeviceMediaLayout');
        if (raw != null) {
          final dev = raw['device'];
          if (dev is Map) {
            final mfg = (dev['manufacturer'] ?? '').toString();
            final brand = (dev['brand'] ?? '').toString();
            final model = (dev['model'] ?? '').toString();
            final sdk = (dev['sdkInt'] ?? '').toString();
            final rel = (dev['release'] ?? '').toString();
            _cachedDeviceModel = '$mfg $brand $model'.trim();
            _cachedOsVersion = 'Android $rel (API $sdk)';
          }
          probe.add('PROBE_DEVICE: ${jsonEncode(raw['device'])}');
          probe.add('PROBE_DETECTED_CAMERA: ${raw['detectedCameraRelativePath']}');
          final trace = raw['detectTrace'];
          if (trace is List) {
            probe.add('PROBE_DETECT_TRACE: ${trace.join(' ; ')}');
          }
          final imgBuckets = raw['imageBuckets'];
          if (imgBuckets is List) {
            probe.add('PROBE_IMAGE_BUCKETS: ${jsonEncode(imgBuckets)}');
          }
          final vidBuckets = raw['videoBuckets'];
          if (vidBuckets is List) {
            probe.add('PROBE_VIDEO_BUCKETS: ${jsonEncode(vidBuckets)}');
          }
          probe.add('PROBE_DCIM_DIRS: ${jsonEncode(raw['dcimDirs'])}');
          probe.add('PROBE_PICTURES_DIRS: ${jsonEncode(raw['picturesDirs'])}');
        }
      } catch (e) {
        probe.add('PROBE_NATIVE_ERR: $e');
      }
    }

    if (Platform.isAndroid || Platform.isIOS) {
      try {
        final paths = await PhotoManager.getAssetPathList(type: RequestType.common, onlyAll: false);
        final summaries = <Map<String, dynamic>>[];
        for (final p in paths.take(30)) {
          int cnt = -1;
          try {
            cnt = await p.assetCountAsync;
          } catch (_) {}
          summaries.add({
            'id': p.id,
            'name': p.name,
            'isAll': p.isAll,
            'count': cnt,
          });
        }
        probe.add('PROBE_PHOTOMANAGER_ALBUMS: ${jsonEncode(summaries)}');
      } catch (e) {
        probe.add('PROBE_PHOTOMANAGER_ERR: $e');
      }
    }
    return probe;
  }

  /// Uploads diagnostic logs + optional native device album layout probe to the server.
  Future<Map<String, dynamic>> uploadLogs(
    MeshImageApiClient api, {
    String reason = 'manual',
    bool includeDeviceProbe = false,
    String summary = '',
  }) async {
    if (api.token.isEmpty) {
      throw Exception('not logged in');
    }
    if (_uploading) {
      return {'ok': false, 'skipped': true, 'reason': 'upload in progress'};
    }
    _uploading = true;
    try {
      await _ensureLoaded();
      final payloadLogs = <String>[];
      if (includeDeviceProbe || !_deviceProbedOnce) {
        _deviceProbedOnce = true;
        final probe = await _probeDeviceMediaLines();
        payloadLogs.addAll(probe);
      }
      payloadLogs.addAll(_lines);

      final model = _cachedDeviceModel.isNotEmpty ? _cachedDeviceModel : Platform.operatingSystem;
      final osVer = _cachedOsVersion.isNotEmpty ? _cachedOsVersion : Platform.operatingSystemVersion;

      final res = await api.uploadDiagnosticLogs(
        appVersion: kAppVersion,
        platform: Platform.operatingSystem,
        deviceModel: model,
        osVersion: osVer,
        reason: reason,
        summary: summary,
        logs: payloadLogs,
      );
      final accepted = (res['accepted_lines'] ?? payloadLogs.length) as int;
      final id = res['id'] ?? '';
      statusNotifier.value = '已上报 $accepted 条日志 (#$id)';
      return res;
    } finally {
      _uploading = false;
    }
  }

  /// Debounced best-effort automatic log upload after download/gallery operations.
  void scheduleAutoFlush(
    MeshImageApiClient? api, {
    String reason = 'download_trace',
    String summary = '',
  }) {
    if (api == null || api.token.isEmpty) return;
    _autoFlushTimer?.cancel();
    _autoFlushTimer = Timer(const Duration(seconds: 2), () async {
      final now = DateTime.now();
      if (_lastAutoUploadAt != null && now.difference(_lastAutoUploadAt!) < const Duration(seconds: 6)) {
        return;
      }
      _lastAutoUploadAt = now;
      try {
        await uploadLogs(
          api,
          reason: reason,
          includeDeviceProbe: !_deviceProbedOnce,
          summary: summary,
        );
      } catch (_) {}
    });
  }
}
