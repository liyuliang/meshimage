import 'dart:async';
import 'dart:convert';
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

class BackupProgress {
  final int total;
  final int processed;
  final int queued;
  final int skipped;
  final bool paused;
  final bool running;
  final String message;

  const BackupProgress({
    required this.total,
    required this.processed,
    required this.queued,
    required this.skipped,
    required this.paused,
    required this.running,
    this.message = '',
  });

  double get fraction => total > 0 ? (processed / total).clamp(0.0, 1.0) : 0.0;
  bool get canResume => paused && !running && total > 0 && processed < total;

  Map<String, dynamic> toJson() => {
        'total': total,
        'processed': processed,
        'queued': queued,
        'skipped': skipped,
        'paused': paused,
        'message': message,
      };

  factory BackupProgress.fromJson(Map<String, dynamic> json) {
    return BackupProgress(
      total: (json['total'] ?? 0) as int,
      processed: (json['processed'] ?? 0) as int,
      queued: (json['queued'] ?? 0) as int,
      skipped: (json['skipped'] ?? 0) as int,
      paused: (json['paused'] ?? false) == true,
      running: false,
      message: (json['message'] ?? '').toString(),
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

  final ValueNotifier<BackupProgress?> progressNotifier = ValueNotifier<BackupProgress?>(null);
  bool _pauseRequested = false;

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

  String _checkpointKey(int userId) => 'meshimage_backup_checkpoint_v1_$userId';

  Future<BackupProgress?> loadSavedProgress(int userId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_checkpointKey(userId));
      if (raw != null && raw.isNotEmpty) {
        final p = BackupProgress.fromJson(jsonDecode(raw) as Map<String, dynamic>);
        if (!_running) {
          progressNotifier.value = p;
        }
        return p;
      }
    } catch (_) {}
    return null;
  }

  Future<void> _saveCheckpoint(int userId, BackupProgress progress) async {
    progressNotifier.value = progress;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_checkpointKey(userId), jsonEncode(progress.toJson()));
    } catch (_) {}
  }

  Future<void> clearCheckpoint(int userId) async {
    if (!_running) {
      progressNotifier.value = null;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_checkpointKey(userId));
    } catch (_) {}
  }

  void requestPauseBackup() {
    if (_running) {
      _pauseRequested = true;
    }
  }

  Future<void> runIncrementalBackup({
    required MeshImageApiClient api,
    required int userId,
    bool silent = false,
    bool resumeFromCheckpoint = false,
    void Function(String status)? onStatus,
  }) async {
    if (_running) return;
    _running = true;
    _pauseRequested = false;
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
      var processed = 0;
      if (resumeFromCheckpoint) {
        final saved = await loadSavedProgress(userId);
        if (saved != null && saved.processed > 0 && saved.processed < totalCount) {
          processed = saved.processed;
          queued = saved.queued;
          skipped = saved.skipped;
        }
      }
      final startPage = processed ~/ pageSize;
      var skipInFirstPage = processed % pageSize;
      await _saveCheckpoint(
        userId,
        BackupProgress(
          total: totalCount,
          processed: processed,
          queued: queued,
          skipped: skipped,
          paused: true,
          running: true,
          message: IOSTheme.tr('备份中 $processed / $totalCount', 'Backing up $processed / $totalCount'),
        ),
      );

      for (var page = startPage; page * pageSize < totalCount; page++) {
        if (_pauseRequested) break;
        final batch = await allAlbum.getAssetListPaged(page: page, size: pageSize);
        if (batch.isEmpty) break;
        for (var idx = 0; idx < batch.length; idx++) {
          if (_pauseRequested) break;
          if (page == startPage && skipInFirstPage > 0) {
            skipInFirstPage--;
            continue;
          }
          final entity = batch[idx];
          final filename = entity.title ?? (entity.type == AssetType.video ? 'video_${entity.id}.mp4' : 'asset_${entity.id}.jpg');
          final quickShot = filename.toLowerCase().contains('screenshot') ||
              (entity.relativePath?.toLowerCase().contains('screenshot') ?? false);
          if (!_settings.syncScreenshots && quickShot) {
            skipped++;
            processed++;
            report('${IOSTheme.tr('排队', 'Queued')} $queued · ${IOSTheme.tr('跳过', 'Skip')} $skipped ($processed/$totalCount)');
            if (processed % 10 == 0) {
              await _saveCheckpoint(userId, BackupProgress(total: totalCount, processed: processed, queued: queued, skipped: skipped, paused: true, running: true));
            }
            continue;
          }

          final origFile = await entity.originFile;
          Uint8List? bytes = await entity.originBytes;
          if (bytes == null && origFile != null) {
            bytes = await origFile.readAsBytes();
          }
          if (bytes == null) {
            skipped++;
            processed++;
            continue;
          }
          final hash = sha256.convert(bytes).toString();
          if (cloudHashes.contains(hash) || TransferManager.instance.hasQueuedOrRunningUpload(hash)) {
            skipped++;
            processed++;
            report('${IOSTheme.tr('排队', 'Queued')} $queued · ${IOSTheme.tr('跳过', 'Skip')} $skipped ($processed/$totalCount)');
            if (processed % 10 == 0) {
              await _saveCheckpoint(userId, BackupProgress(total: totalCount, processed: processed, queued: queued, skipped: skipped, paused: true, running: true));
            }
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
            processed++;
            report('${IOSTheme.tr('排队', 'Queued')} $queued · ${IOSTheme.tr('跳过', 'Skip')} $skipped ($processed/$totalCount)');
            if (processed % 10 == 0) {
              await _saveCheckpoint(userId, BackupProgress(total: totalCount, processed: processed, queued: queued, skipped: skipped, paused: true, running: true));
            }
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
                  processed++;
                  report('${IOSTheme.tr('排队', 'Queued')} $queued · ${IOSTheme.tr('跳过', 'Skip')} $skipped ($processed/$totalCount)');
                  if (processed % 10 == 0) {
                    await _saveCheckpoint(userId, BackupProgress(total: totalCount, processed: processed, queued: queued, skipped: skipped, paused: true, running: true));
                  }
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
          processed++;
          final statusLine = '${IOSTheme.tr('排队', 'Queued')} $queued · ${IOSTheme.tr('跳过', 'Skip')} $skipped ($processed/$totalCount)';
          report(statusLine);
          if (processed % 10 == 0) {
            await _saveCheckpoint(
              userId,
              BackupProgress(
                total: totalCount,
                processed: processed,
                queued: queued,
                skipped: skipped,
                paused: true,
                running: true,
                message: statusLine,
              ),
            );
          }
        }
      }
      if (_pauseRequested) {
        final pauseMsg = IOSTheme.tr('已暂停：$processed / $totalCount（排队 $queued · 跳过 $skipped）', 'Paused: $processed / $totalCount');
        await _saveCheckpoint(
          userId,
          BackupProgress(
            total: totalCount,
            processed: processed,
            queued: queued,
            skipped: skipped,
            paused: true,
            running: false,
            message: pauseMsg,
          ),
        );
        report(pauseMsg);
      } else {
        await clearCheckpoint(userId);
        report(skipped > 0
            ? IOSTheme.tr('排队 $queued · 跳过 $skipped', 'Queued $queued · Skip $skipped')
            : IOSTheme.tr('已排队 $queued', 'Queued $queued'));
      }
    } catch (e) {
      if (!silent) {
        report('${IOSTheme.tr('失败', 'Failed')}: $e');
      } else {
        debugPrint('Auto sync failed: $e');
      }
    } finally {
      _running = false;
      _pauseRequested = false;
      final cur = progressNotifier.value;
      if (cur != null && cur.running) {
        progressNotifier.value = BackupProgress(
          total: cur.total,
          processed: cur.processed,
          queued: cur.queued,
          skipped: cur.skipped,
          paused: cur.paused,
          running: false,
          message: cur.message,
        );
      }
    }
  }
}
