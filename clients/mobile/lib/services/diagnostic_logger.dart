import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:http/http.dart' as http;

/// Severity levels for diagnostic log entries.
enum DiagLevel { debug, info, warn, error }

/// A single structured diagnostic log entry.
class DiagEntry {
  final DateTime timestamp;
  final DiagLevel level;
  final String tag;
  final String message;
  final Map<String, dynamic> extra;

  DiagEntry({
    DateTime? timestamp,
    required this.level,
    required this.tag,
    required this.message,
    Map<String, dynamic>? extra,
  })  : timestamp = timestamp ?? DateTime.now().toUtc(),
        extra = extra ?? {};

  Map<String, dynamic> toJson() => {
        'ts': timestamp.toIso8601String(),
        'level': level.name,
        'tag': tag,
        'msg': message,
        if (extra.isNotEmpty) 'extra': extra,
      };

  factory DiagEntry.fromJson(Map<String, dynamic> json) => DiagEntry(
        timestamp: DateTime.tryParse(json['ts'] ?? '') ?? DateTime.now().toUtc(),
        level: DiagLevel.values.firstWhere(
          (e) => e.name == json['level'],
          orElse: () => DiagLevel.info,
        ),
        tag: json['tag'] ?? '',
        message: json['msg'] ?? '',
        extra: ((json['extra'] as Map?) ?? {}).cast<String, dynamic>(),
      );
}

/// Persistent diagnostic logger for the MeshImage mobile app.
///
/// Collects structured logs during upload, download, album commit, and
/// thumbnail processing flows. Persists entries locally and can batch-upload
/// them to the control-plane server for remote debugging.
class DiagnosticLogger extends ChangeNotifier {
  DiagnosticLogger._();
  static final DiagnosticLogger instance = DiagnosticLogger._();

  static const _prefsKey = 'meshimage_diag_log_v1';
  static const int maxLocalEntries = 500;

  final List<DiagEntry> _entries = [];
  bool _initialized = false;
  bool _enabled = true;

  List<DiagEntry> get entries => List.unmodifiable(_entries);
  bool get enabled => _enabled;
  set enabled(bool v) {
    _enabled = v;
    notifyListeners();
  }

  /// Initialize from persisted storage.
  Future<void> ensureInitialized() async {
    if (_initialized) return;
    _initialized = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw) as List;
        _entries.addAll(
          decoded.map((e) => DiagEntry.fromJson(e as Map<String, dynamic>)),
        );
      }
    } catch (_) {}
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // Keep only the most recent entries
      while (_entries.length > maxLocalEntries) {
        _entries.removeAt(0);
      }
      final json = _entries.map((e) => e.toJson()).toList();
      await prefs.setString(_prefsKey, jsonEncode(json));
    } catch (_) {}
  }

  /// Log a diagnostic entry.
  void log(DiagLevel level, String tag, String message, {Map<String, dynamic>? extra}) {
    if (!_enabled) return;
    final entry = DiagEntry(level: level, tag: tag, message: message, extra: extra);
    _entries.add(entry);
    debugPrint('[DIAG/${level.name}] $tag: $message${extra != null && extra.isNotEmpty ? ' $extra' : ''}');
    // Persist asynchronously; don't block caller
    _persist();
    notifyListeners();
  }

  /// Convenience methods for each severity level.
  void debug(String tag, String msg, {Map<String, dynamic>? extra}) =>
      log(DiagLevel.debug, tag, msg, extra: extra);

  void info(String tag, String msg, {Map<String, dynamic>? extra}) =>
      log(DiagLevel.info, tag, msg, extra: extra);

  void warn(String tag, String msg, {Map<String, dynamic>? extra}) =>
      log(DiagLevel.warn, tag, msg, extra: extra);

  void error(String tag, String msg, {Map<String, dynamic>? extra}) =>
      log(DiagLevel.error, tag, msg, extra: extra);

  /// Clear all local log entries.
  Future<void> clear() async {
    _entries.clear();
    notifyListeners();
    await _persist();
  }

  /// Upload all buffered diagnostic entries to the server.
  /// Returns the number of entries successfully uploaded.
  Future<int> uploadToServer({
    required String baseUrl,
    Map<String, String>? authHeaders,
    int? userId,
    String? deviceInfo,
  }) async {
    if (_entries.isEmpty) return 0;
    final cleanBase = baseUrl.replaceAll(RegExp(r'/$'), '');
    final payload = <String, dynamic>{
      'entries': _entries.map((e) => e.toJson()).toList(),
      'device': deviceInfo ?? _collectDeviceInfo(),
      if (userId != null) 'user_id': userId,
      'uploaded_at': DateTime.now().toUtc().toIso8601String(),
    };
    try {
      final uri = Uri.parse('$cleanBase/app/v1/diagnostic/report');
      final headers = <String, String>{
        'Content-Type': 'application/json',
        ...?authHeaders,
      };
      final res = await http.Client()
          .post(uri, headers: headers, body: jsonEncode(payload))
          .timeout(const Duration(seconds: 10));
      if (res.statusCode < 300) {
        final count = _entries.length;
        await clear();
        return count;
      }
    } catch (e) {
      debugPrint('DiagnosticLogger.uploadToServer failed: $e');
    }
    return 0;
  }

  String _collectDeviceInfo() {
    try {
      return '${Platform.operatingSystem} ${Platform.operatingSystemVersion} '
          '/ ${Platform.localeName}';
    } catch (_) {
      return 'unknown';
    }
  }

  /// Export all entries as a formatted string for display or sharing.
  String exportAsText() {
    final buf = StringBuffer();
    buf.writeln('=== MeshImage Diagnostic Log (${_entries.length} entries) ===');
    buf.writeln('Exported at: ${DateTime.now().toUtc().toIso8601String()}');
    buf.writeln('');
    for (final e in _entries) {
      buf.writeln('[${e.timestamp.toIso8601String()}] ${e.level.name.toUpperCase()} [${e.tag}] ${e.message}');
      if (e.extra.isNotEmpty) {
        buf.writeln('  extra: ${jsonEncode(e.extra)}');
      }
    }
    return buf.toString();
  }
}
