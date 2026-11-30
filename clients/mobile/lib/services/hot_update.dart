import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

const String kAppVersion = String.fromEnvironment('MESHIMAGE_APP_VERSION', defaultValue: '1.0.0');

class HotConfig {
  final int configVersion;
  final String announcement;
  final int galleryPageSize;
  final int uploadConcurrency;
  final bool autoSyncWifiOnly;

  const HotConfig({
    this.configVersion = 1,
    this.announcement = '',
    this.galleryPageSize = 60,
    this.uploadConcurrency = 3,
    this.autoSyncWifiOnly = true,
  });

  factory HotConfig.fromJson(Map<String, dynamic> json) {
    return HotConfig(
      configVersion: (json['config_version'] ?? 1) as int,
      announcement: (json['announcement'] ?? '') as String,
      galleryPageSize: (json['gallery_page_size'] ?? 60) as int,
      uploadConcurrency: (json['upload_concurrency'] ?? 3) as int,
      autoSyncWifiOnly: (json['auto_sync_wifi_only'] ?? true) as bool,
    );
  }
}

class UpdateCheckResult {
  final String currentVersion;
  final String latestVersion;
  final String buildTime;
  final bool hasApkUpdate;
  final String downloadUrl;
  final String releasePageUrl;
  final HotConfig hotConfig;

  UpdateCheckResult({
    required this.currentVersion,
    required this.latestVersion,
    required this.buildTime,
    required this.hasApkUpdate,
    required this.downloadUrl,
    required this.releasePageUrl,
    required this.hotConfig,
  });
}

class HotUpdateService {
  static const _channel = MethodChannel('meshimage/updater');
  static const _prefHotConfig = 'meshimage_hot_config_json';

  final String baseUrl;
  final http.Client _http;

  HotUpdateService({required this.baseUrl, http.Client? client}) : _http = client ?? http.Client();

  String get _cleanBase => baseUrl.replaceAll(RegExp(r'/$'), '');

  Future<UpdateCheckResult> checkAndApply({String? currentVersion}) async {
    final cur = currentVersion ?? kAppVersion;
    final uri = Uri.parse('$_cleanBase/api/v1/app/update').replace(
      queryParameters: {'platform': 'android', 'current_version': cur},
    );
    final res = await _http.get(uri).timeout(const Duration(seconds: 6));
    if (res.statusCode >= 300) {
      throw Exception('检查更新失败: HTTP ${res.statusCode}');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final manifestJson = (data['hot_update_manifest'] as Map<String, dynamic>? ?? {});
    final hotCfg = HotConfig.fromJson(manifestJson);

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefHotConfig, jsonEncode(manifestJson));

    final latest = (data['latest_version'] ?? cur) as String;
    return UpdateCheckResult(
      currentVersion: cur,
      latestVersion: latest,
      buildTime: (data['build_time'] ?? '') as String,
      hasApkUpdate: (data['has_update'] ?? (latest != cur)) as bool,
      downloadUrl: (data['download_url'] ?? 'https://github.com/liyuliang/meshimage/releases/latest/download/meshimage-android.apk') as String,
      releasePageUrl: (data['release_page_url'] ?? 'https://github.com/liyuliang/meshimage/releases/latest') as String,
      hotConfig: hotCfg,
    );
  }

  Future<HotConfig> loadCachedHotConfig() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefHotConfig);
    if (raw == null || raw.isEmpty) return const HotConfig();
    try {
      return HotConfig.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return const HotConfig();
    }
  }

  static Future<void> openDownloadUrl(String url) async {
    await _channel.invokeMethod('openUrl', {'url': url});
  }

  static Future<void> downloadAndInstallApk(
    String url, {
    void Function(int percent)? onProgress,
  }) async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onProgress' && onProgress != null) {
        onProgress((call.arguments as num).toInt());
      }
    });
    try {
      await _channel.invokeMethod('downloadAndInstall', {'url': url});
    } finally {
      _channel.setMethodCallHandler(null);
    }
  }
}
