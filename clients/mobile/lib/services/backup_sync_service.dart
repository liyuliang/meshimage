import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../theme/ios_theme.dart';
import 'api_client.dart';
import 'diagnostic_logger.dart';
import 'local_thumb_helper.dart';
import 'media_metadata.dart';
import 'transfer_manager.dart';

class BackupSyncSettings {
  final bool autoSyncNewMedia;
  final bool syncScreenshots;
  final bool syncDocuments;
  final bool syncIdCards;

  const BackupSyncSettings({
    this.autoSyncNewMedia = false,
    this.syncScreenshots = true,
    this.syncDocuments = true,
    this.syncIdCards = true,
  });

  BackupSyncSettings copyWith({
    bool? autoSyncNewMedia,
    bool? syncScreenshots,
    bool? syncDocuments,
    bool? syncIdCards,
  }) {
    return BackupSyncSettings(
      autoSyncNewMedia: autoSyncNewMedia ?? this.autoSyncNewMedia,
      syncScreenshots: syncScreenshots ?? this.syncScreenshots,
      syncDocuments: syncDocuments ?? this.syncDocuments,
      syncIdCards: syncIdCards ?? this.syncIdCards,
    );
  }
}

/// Manages persisted backup filter/auto-sync preferences and incremental sync execution.
class BackupSyncService {
  BackupSyncService._();
  static final BackupSyncService instance = BackupSyncService._();

  static const _kAutoSync = 'meshimage_backup_auto_sync_new';
  static const _kSyncScreenshots = 'meshimage_backup_sync_screenshots';
  static const _kSyncDocuments = 'meshimage_backup_sync_documents';
  static const _kSyncIdCards = 'meshimage_backup_sync_idcards';
  static const MethodChannel _galleryChannel = MethodChannel('meshimage/gallery');

  Future<bool> Function()? wifiCheckOverride;

  BackupSyncSettings _settings = const BackupSyncSettings();
  bool _loaded = false;
  bool _running = false;
  bool _changeHookRegistered = false;
  Timer? _debounce;
  MeshImageApiClient? _boundApi;
  int _boundUserId = 0;

  /// Returns true immediately on Wi-Fi/Ethernet, or prompts the user to confirm cellular sync.
  static Future<bool> confirmSyncOnCurrentNetwork(BuildContext context) async {
    if (await instance.isWifiConnected()) return true;
    if (!context.mounted) return false;
    final confirmed = await showCupertinoDialog<bool>(
      context: context,
      builder: (dlgCtx) => CupertinoAlertDialog(
        title: Text(IOSTheme.tr('非 Wi-Fi 网络', 'Not on Wi-Fi')),
        content: Text(IOSTheme.tr('当前为移动网络，是否继续同步？', 'Sync over mobile data?')),
        actions: [
          CupertinoDialogAction(
            child: Text(IOSTheme.tr('取消', 'Cancel')),
            onPressed: () => Navigator.of(dlgCtx).pop(false),
          ),
          CupertinoDialogAction(
            isDefaultAction: true,
            child: Text(IOSTheme.tr('继续', 'Continue')),
            onPressed: () => Navigator.of(dlgCtx).pop(true),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  BackupSyncSettings get settings => _settings;
  bool get isRunning => _running;

  /// Returns true when the device is on Wi-Fi (or Ethernet). Defaults to true on unsupported platforms.
  Future<bool> isWifiConnected() async {
    if (wifiCheckOverride != null) {
      return wifiCheckOverride!();
    }
    if (!Platform.isAndroid) return true;
    try {
      final res = await _galleryChannel.invokeMethod<bool>('isWifiConnected');
      return res ?? true;
    } catch (_) {
      return true;
    }
  }

  Future<BackupSyncSettings> loadSettings() async {
    if (_loaded) return _settings;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      _settings = BackupSyncSettings(
        autoSyncNewMedia: prefs.getBool(_kAutoSync) ?? false,
        syncScreenshots: prefs.getBool(_kSyncScreenshots) ?? true,
        syncDocuments: prefs.getBool(_kSyncDocuments) ?? true,
        syncIdCards: prefs.getBool(_kSyncIdCards) ?? true,
      );
    } catch (_) {}
    return _settings;
  }

  Future<void> updateSettings(BackupSyncSettings next) async {
    _settings = next;
    _loaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_kAutoSync, next.autoSyncNewMedia);
      await prefs.setBool(_kSyncScreenshots, next.syncScreenshots);
      await prefs.setBool(_kSyncDocuments, next.syncDocuments);
      await prefs.setBool(_kSyncIdCards, next.syncIdCards);
    } catch (_) {}
    if (next.autoSyncNewMedia && _boundApi != null && _boundUserId > 0) {
      _ensureChangeHook();
      _scheduleAutoSync();
    }
  }

  Future<void> bindAndMaybeAutoSync({
    required MeshImageApiClient api,
    required int userId,
  }) async {
    _boundApi = api;
    _boundUserId = userId;
    await loadSettings();
    if (_settings.autoSyncNewMedia) {
      _ensureChangeHook();
      _scheduleAutoSync();
    }
  }

  void _ensureChangeHook() {
    if (_changeHookRegistered) return;
    _changeHookRegistered = true;
    try {
      PhotoManager.addChangeCallback((_) {
        if (_settings.autoSyncNewMedia) {
          _scheduleAutoSync();
        }
      });
      PhotoManager.startChangeNotify();
    } catch (_) {}
  }

  void _scheduleAutoSync() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 3), () async {
      final api = _boundApi;
      final uid = _boundUserId;
      if (api == null || uid <= 0 || api.token.isEmpty || !_settings.autoSyncNewMedia) return;
      if (!await isWifiConnected()) {
        debugPrint('Auto sync skipped: not on Wi-Fi');
        return;
      }
      await runIncrementalBackup(api: api, userId: uid, silent: true);
    });
  }

  Future<void> runIncrementalBackup({
    required MeshImageApiClient api,
    required int userId,
    bool silent = false,
    void Function(String status)? onStatus,
  }) async {
    if (_running) return;
    _running = true;
    await loadSettings();
    void report(String msg) => onStatus?.call(msg);

    try {
      report(IOSTheme.tr('请求权限...', 'Checking permission...'));
      final perm = await PhotoManager.requestPermissionExtend(
        requestOption: const PermissionRequestOption(
          androidPermission: AndroidPermission(
            type: RequestType.common,
            mediaLocation: true,
          ),
        ),
      );
      await ensureOsMediaLocationPermission();
      if (!perm.hasAccess) {
        report(IOSTheme.tr('需要相册权限', 'Permission needed'));
        return;
      }

      final paths = await PhotoManager.getAssetPathList(
        type: RequestType.common,
        onlyAll: true,
        filterOption: FilterOptionGroup(
          orders: [const OrderOption(type: OrderOptionType.createDate, asc: false)],
        ),
      );
      if (paths.isEmpty) {
        report(IOSTheme.tr('暂无照片', 'No media'));
        return;
      }

      final allAlbum = paths.first;
      final totalCount = await allAlbum.assetCountAsync;
      if (totalCount == 0) {
        report(IOSTheme.tr('暂无照片', 'No media'));
        return;
      }

      final cloudHashes = <String>{};
      try {
        final synced = await api.syncAlbums(userId: userId);
        for (final a in synced) {
          if (a.primaryObjectHash.isNotEmpty) cloudHashes.add(a.primaryObjectHash);
        }
      } catch (_) {}

      const pageSize = 200;
      var queued = 0;
      var skipped = 0;
      for (var page = 0; page * pageSize < totalCount; page++) {
        final batch = await allAlbum.getAssetListPaged(page: page, size: pageSize);
        if (batch.isEmpty) break;
        for (final entity in batch) {
          final filename = entity.title ?? (entity.type == AssetType.video ? 'video_${entity.id}.mp4' : 'asset_${entity.id}.jpg');
          final quickShot = filename.toLowerCase().contains('screenshot') ||
              (entity.relativePath?.toLowerCase().contains('screenshot') ?? false);
          if (!_settings.syncScreenshots && quickShot) {
            skipped++;
            report('${IOSTheme.tr('排队', 'Queued')} $queued · ${IOSTheme.tr('跳过', 'Skip')} $skipped / $totalCount');
            continue;
          }

          final origFile = await entity.originFile;
          Uint8List? bytes = await entity.originBytes;
          if (bytes == null && origFile != null) {
            bytes = await origFile.readAsBytes();
          }
          if (bytes == null) continue;
          final hash = sha256.convert(bytes).toString();
          if (cloudHashes.contains(hash) || TransferManager.instance.hasQueuedOrRunningUpload(hash)) {
            skipped++;
            report('${IOSTheme.tr('排队', 'Queued')} $queued · ${IOSTheme.tr('跳过', 'Skip')} $skipped / $totalCount');
            continue;
          }
          cloudHashes.add(hash);

          final meta = await resolveAssetMetadata(entity, bytes);
          final isScreenshot = meta.albumGroup == 'screenshot' || quickShot;
          if (!shouldIncludeInFullSync(
            albumGroup: meta.albumGroup,
            isScreenshot: isScreenshot,
            syncScreenshots: _settings.syncScreenshots,
            syncDocuments: _settings.syncDocuments,
            syncIdCards: _settings.syncIdCards,
          )) {
            skipped++;
            report('${IOSTheme.tr('排队', 'Queued')} $queued · ${IOSTheme.tr('跳过', 'Skip')} $skipped / $totalCount');
            continue;
          }

          var effectiveGroup = meta.albumGroup;
          final effectiveExif = Map<String, dynamic>.from(meta.exif);
          if (entity.type == AssetType.image && (effectiveGroup == 'camera' || effectiveGroup == 'screenshot')) {
            final faces = await detectOsFaces(localPath: origFile?.path ?? '', bytes: bytes);
            if (faces > 0) {
              effectiveExif['face_count'] = faces;
              effectiveExif['has_person'] = true;
              if (effectiveGroup == 'camera') {
                effectiveGroup = 'people';
              }
            } else if (effectiveGroup == 'camera') {
              final visualGroup = await analyzeOsImageContent(localPath: origFile?.path ?? '', bytes: bytes);
              if (visualGroup == 'idcard' || visualGroup == 'document') {
                effectiveGroup = visualGroup;
                if (!shouldIncludeInFullSync(
                  albumGroup: effectiveGroup,
                  isScreenshot: isScreenshot,
                  syncScreenshots: _settings.syncScreenshots,
                  syncDocuments: _settings.syncDocuments,
                  syncIdCards: _settings.syncIdCards,
                )) {
                  skipped++;
                  report('${IOSTheme.tr('排队', 'Queued')} $queued · ${IOSTheme.tr('跳过', 'Skip')} $skipped / $totalCount');
                  continue;
                }
              }
            }
          }

          final motionVideo = meta.isLivePhoto ? extractMotionVideoBytes(bytes) : null;
          DiagnosticLogger.instance.debug('backup.asset', 'Resolved asset metadata', extra: {
            'filename': filename,
            'media_type': entity.type == AssetType.video ? 'VIDEO' : 'IMAGE',
            'album_group': effectiveGroup,
            if (effectiveExif['face_count'] != null) 'face_count': effectiveExif['face_count'],
            'relative_path': entity.relativePath ?? '',
          });
          final thumbs = await extractLocalThumbnails(entity);
          await TransferManager.instance.enqueueUpload(
            api: api,
            userId: userId,
            filename: filename,
            bytes: bytes,
            mediaType: entity.type == AssetType.video ? 'VIDEO' : 'IMAGE',
            isScreenshot: isScreenshot,
            capturedAt: meta.capturedAt,
            width: meta.width,
            height: meta.height,
            durationMs: meta.durationMs,
            format: meta.format,
            mimeType: meta.mimeType,
            latitude: meta.latitude,
            longitude: meta.longitude,
            location: meta.location,
            exif: effectiveExif,
            albumGroup: effectiveGroup,
            localPath: origFile?.path ?? '',
            thumbBytes: thumbs.thumbSm,
            thumbMdBytes: thumbs.thumbMd,
            motionVideoBytes: motionVideo,
          );
          queued++;
          report('${IOSTheme.tr('排队', 'Queued')} $queued · ${IOSTheme.tr('跳过', 'Skip')} $skipped / $totalCount');
        }
      }
      report(skipped > 0
          ? IOSTheme.tr('排队 $queued · 跳过 $skipped', 'Queued $queued · Skip $skipped')
          : IOSTheme.tr('已排队 $queued', 'Queued $queued'));
    } catch (e) {
      if (!silent) {
        report('${IOSTheme.tr('失败', 'Failed')}: $e');
      } else {
        debugPrint('Auto sync failed: $e');
      }
    } finally {
      _running = false;
    }
  }
}
