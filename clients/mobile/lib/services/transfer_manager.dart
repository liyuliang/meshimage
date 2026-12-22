import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:photo_manager/photo_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'api_client.dart';
import 'app_logger.dart';
import 'diagnostic_logger.dart';
import 'media_cache.dart';
import 'media_metadata.dart';

enum TransferDirection { upload, download }

enum TransferStatus { queued, running, paused, completed, failed }

class TransferTask {
  final String id;
  final TransferDirection direction;
  final String filename;
  final int userId;
  final int assetId;
  final int totalBytes;
  int transferredBytes;
  int chunkSize;
  int totalChunks;
  Set<int> uploadedChunks;
  String uploadId;
  String objectHash;
  String mimeType;
  String localPath;
  String localThumbSmPath;
  String localThumbMdPath;
  String relativePath;
  String capturedAt;
  bool belongsToCameraAlbum;
  String albumGroup;
  TransferStatus status;
  double speedBytesPerSec;
  String error;
  DateTime updatedAt;
  Map<String, dynamic> commitMetadata;

  // Ephemeral in-memory bytes for active upload session (with localPath fallback).
  Uint8List? _memoryBytes;
  Uint8List? _memoryThumbSmBytes;
  Uint8List? _memoryThumbMdBytes;
  Uint8List? _motionVideoBytes;

  TransferTask({
    required this.id,
    required this.direction,
    required this.filename,
    required this.userId,
    this.assetId = 0,
    required this.totalBytes,
    this.transferredBytes = 0,
    this.chunkSize = 512 * 1024,
    this.totalChunks = 1,
    Set<int>? uploadedChunks,
    this.uploadId = '',
    this.objectHash = '',
    this.mimeType = 'application/octet-stream',
    this.localPath = '',
    this.localThumbSmPath = '',
    this.localThumbMdPath = '',
    this.relativePath = '',
    this.capturedAt = '',
    this.belongsToCameraAlbum = false,
    this.albumGroup = '',
    this.status = TransferStatus.queued,
    this.speedBytesPerSec = 0,
    this.error = '',
    DateTime? updatedAt,
    Map<String, dynamic>? commitMetadata,
    Uint8List? memoryBytes,
    Uint8List? memoryThumbBytes,
    Uint8List? memoryThumbMdBytes,
    Uint8List? motionVideoBytes,
  })  : uploadedChunks = uploadedChunks ?? <int>{},
        updatedAt = updatedAt ?? DateTime.now(),
        commitMetadata = commitMetadata ?? <String, dynamic>{},
        _memoryBytes = memoryBytes,
        _memoryThumbSmBytes = memoryThumbBytes,
        _memoryThumbMdBytes = memoryThumbMdBytes,
        _motionVideoBytes = motionVideoBytes;

  double get progress =>
      totalBytes <= 0 ? (status == TransferStatus.completed ? 1.0 : 0.0) : (transferredBytes / totalBytes).clamp(0.0, 1.0);

  Map<String, dynamic> toJson() => {
        'id': id,
        'direction': direction.name,
        'filename': filename,
        'user_id': userId,
        'asset_id': assetId,
        'total_bytes': totalBytes,
        'transferred_bytes': transferredBytes,
        'chunk_size': chunkSize,
        'total_chunks': totalChunks,
        'uploaded_chunks': uploadedChunks.toList()..sort(),
        'upload_id': uploadId,
        'object_hash': objectHash,
        'mime_type': mimeType,
        'local_path': localPath,
        'local_thumb_sm_path': localThumbSmPath,
        'local_thumb_md_path': localThumbMdPath,
        'relative_path': relativePath,
        'captured_at': capturedAt,
        'belongs_to_camera_album': belongsToCameraAlbum,
        'album_group': albumGroup,
        'status': status.name,
        'error': error,
        'updated_at': updatedAt.toIso8601String(),
        'commit_metadata': commitMetadata,
      };

  factory TransferTask.fromJson(Map<String, dynamic> json) {
    final dirStr = (json['direction'] ?? 'upload').toString();
    final stStr = (json['status'] ?? 'paused').toString();
    var st = TransferStatus.values.firstWhere(
      (e) => e.name == stStr,
      orElse: () => TransferStatus.paused,
    );
    if (st == TransferStatus.running || st == TransferStatus.queued) {
      st = TransferStatus.paused;
    }
    return TransferTask(
      id: (json['id'] ?? '').toString(),
      direction: dirStr == 'download' ? TransferDirection.download : TransferDirection.upload,
      filename: (json['filename'] ?? '').toString(),
      userId: (json['user_id'] ?? 1) as int,
      assetId: (json['asset_id'] ?? 0) as int,
      totalBytes: (json['total_bytes'] ?? 0) as int,
      transferredBytes: (json['transferred_bytes'] ?? 0) as int,
      chunkSize: (json['chunk_size'] ?? (512 * 1024)) as int,
      totalChunks: (json['total_chunks'] ?? 1) as int,
      uploadedChunks: ((json['uploaded_chunks'] as List?) ?? []).map((e) => (e as num).toInt()).toSet(),
      uploadId: (json['upload_id'] ?? '').toString(),
      objectHash: (json['object_hash'] ?? '').toString(),
      mimeType: (json['mime_type'] ?? 'application/octet-stream').toString(),
      localPath: (json['local_path'] ?? '').toString(),
      localThumbSmPath: (json['local_thumb_sm_path'] ?? '').toString(),
      localThumbMdPath: (json['local_thumb_md_path'] ?? '').toString(),
      relativePath: (json['relative_path'] ?? '').toString(),
      capturedAt: (json['captured_at'] ?? '').toString(),
      belongsToCameraAlbum: (json['belongs_to_camera_album'] ?? false) == true,
      albumGroup: (json['album_group'] ?? '').toString(),
      status: st,
      error: (json['error'] ?? '').toString(),
      updatedAt: DateTime.tryParse((json['updated_at'] ?? '').toString()) ?? DateTime.now(),
      commitMetadata: ((json['commit_metadata'] as Map?) ?? {}).cast<String, dynamic>(),
    );
  }
}

typedef SaveToGalleryFn = Future<bool> Function(
  String filePath, {
  required bool isVideo,
  required String title,
  required String relativePath,
  DateTime? creationDate,
});

typedef DetectCameraAlbumFn = Future<String> Function();

/// Persistent resumable upload & download manager backed by HTTP Range & server chunks.
class TransferManager extends ChangeNotifier {
  TransferManager._();
  static final TransferManager instance = TransferManager._();

  static TransferManager createForTest({
    Directory? downloadDir,
    SaveToGalleryFn? saveToGallery,
    DetectCameraAlbumFn? detectCameraAlbum,
  }) {
    final mgr = TransferManager._();
    mgr._overrideDownloadDir = downloadDir;
    mgr._saveToGalleryOverride = saveToGallery;
    mgr._detectCameraAlbumOverride = detectCameraAlbum;
    return mgr;
  }

  static const _prefsKey = 'myphoto_transfer_tasks_v1';
  static const _dlHashPrefsKey = 'myphoto_dl_hashes_v1';
  static const MethodChannel _galleryChannel = MethodChannel('meshimage/gallery');
  static const int defaultChunkSize = 512 * 1024; // 512 KB
  static const int maxConcurrentUploads = 3;

  final List<TransferTask> _tasks = [];
  final Map<String, String> _downloadedHashes = {};
  bool _initialized = false;
  Directory? _overrideDownloadDir;
  SaveToGalleryFn? _saveToGalleryOverride;
  DetectCameraAlbumFn? _detectCameraAlbumOverride;
  String? _cachedCameraAlbumPath;
  MeshImageApiClient? _boundApi;
  final Map<String, bool> _pauseFlags = {};
  int _uploadRunning = 0;
  final Queue<Completer<void>> _uploadWaitQueue = Queue<Completer<void>>();
  VoidCallback? onAnyUploadCompleted;

  List<TransferTask> get tasks => List.unmodifiable(_tasks);

  int get activeCount =>
      _tasks.where((t) => t.status == TransferStatus.running || t.status == TransferStatus.queued).length;

  bool hasQueuedOrRunningUpload(String hash) {
    if (hash.isEmpty) return false;
    return _tasks.any((t) =>
        t.direction == TransferDirection.upload &&
        t.objectHash == hash &&
        (t.status == TransferStatus.queued || t.status == TransferStatus.running));
  }

  Future<void> ensureInitialized([MeshImageApiClient? api]) async {
    if (api != null) _boundApi = api;
    if (_initialized) return;
    _initialized = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw) as List<dynamic>;
        _tasks
          ..clear()
          ..addAll(decoded.map((e) => TransferTask.fromJson(e as Map<String, dynamic>)));
      }
      final rawDl = prefs.getString(_dlHashPrefsKey);
      if (rawDl != null && rawDl.isNotEmpty) {
        final decodedDl = (jsonDecode(rawDl) as Map).cast<String, dynamic>();
        _downloadedHashes.clear();
        for (final entry in decodedDl.entries) {
          _downloadedHashes[entry.key] = entry.value.toString();
        }
      }
      notifyListeners();
    } catch (_) {}
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final capped = _tasks.take(100).map((t) => t.toJson()).toList();
      await prefs.setString(_prefsKey, jsonEncode(capped));
      if (_downloadedHashes.length > 500) {
        final keepKeys = _downloadedHashes.keys.toList().sublist(_downloadedHashes.length - 500);
        final trimmed = <String, String>{for (final k in keepKeys) k: _downloadedHashes[k]!};
        _downloadedHashes
          ..clear()
          ..addAll(trimmed);
      }
      await prefs.setString(_dlHashPrefsKey, jsonEncode(_downloadedHashes));
    } catch (_) {}
  }

  Future<String> _sha256File(File f) async {
    final bytes = await f.readAsBytes();
    return sha256.convert(bytes).toString();
  }

  Future<String?> _findExistingDownload(
    MeshImageApiClient api,
    MediaAsset asset,
    Directory dlDir,
    String targetPath,
  ) async {
    final hash = asset.primaryObjectHash;
    final targetFile = File(targetPath);
    if (await targetFile.exists()) {
      final len = await targetFile.length();
      if (hash.isEmpty) {
        if (asset.sizeBytes <= 0 || len == asset.sizeBytes) return targetPath;
      } else if ((asset.sizeBytes <= 0 || len == asset.sizeBytes) && await _sha256File(targetFile) == hash) {
        return targetPath;
      }
    }
    if (hash.isEmpty) return null;

    final indexed = _downloadedHashes[hash];
    if (indexed != null && indexed.isNotEmpty) {
      final idxFile = File(indexed);
      if (await idxFile.exists()) {
        final len = await idxFile.length();
        if ((asset.sizeBytes <= 0 || len == asset.sizeBytes) && await _sha256File(idxFile) == hash) {
          return indexed;
        }
      }
    }

    try {
      for (final ent in dlDir.listSync()) {
        if (ent is! File || ent.path.endsWith('.part')) continue;
        final len = await ent.length();
        if (asset.sizeBytes > 0 && len != asset.sizeBytes) continue;
        if (await _sha256File(ent) == hash) {
          return ent.path;
        }
      }
    } catch (_) {}

    if (asset.id > 0) {
      try {
        final cached = await MediaCacheService.instance.getCachedOnly(
          '${api.baseUrl}_asset_${asset.id}_original',
        );
        if (cached != null && sha256.convert(cached).toString() == hash) {
          await targetFile.writeAsBytes(cached, flush: true);
          return targetPath;
        }
      } catch (_) {}
    }
    return null;
  }

  Future<Directory> _resolveDownloadDir() async {
    if (_overrideDownloadDir != null) {
      if (!await _overrideDownloadDir!.exists()) {
        await _overrideDownloadDir!.create(recursive: true);
      }
      return _overrideDownloadDir!;
    }
    if (Platform.isAndroid) {
      final dl = Directory('/storage/emulated/0/Download/MyPhoto');
      try {
        if (!await dl.exists()) await dl.create(recursive: true);
        final probe = File('${dl.path}/.probe');
        await probe.writeAsString('ok');
        await probe.delete();
        return dl;
      } catch (_) {}
    }
    final fallback = Directory('${Directory.systemTemp.path}/myphoto_downloads');
    if (!await fallback.exists()) await fallback.create(recursive: true);
    return fallback;
  }

  /// Enqueues and starts a resumable chunked upload task.
  Future<TransferTask> enqueueUpload({
    required MeshImageApiClient api,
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
    String localPath = '',
    Uint8List? thumbBytes,
    Uint8List? thumbMdBytes,
    String localThumbSmPath = '',
    String localThumbMdPath = '',
    Uint8List? motionVideoBytes,
    int chunkSize = defaultChunkSize,
    bool autoStart = true,
  }) async {
    await ensureInitialized(api);
    final hash = sha256.convert(bytes).toString();
    final activeExisting = _tasks.where((t) =>
        t.direction == TransferDirection.upload &&
        t.userId == userId &&
        t.objectHash == hash &&
        (t.status == TransferStatus.queued || t.status == TransferStatus.running)).firstOrNull;
    if (activeExisting != null) return activeExisting;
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

    final resolvedMediaType = mediaType.toUpperCase() == 'VIDEO' ? 'video' : (motionVideoBytes != null ? 'live_photo' : 'photo');
    final commitMeta = <String, dynamic>{
      'owner_id': userId,
      'original_filename': filename,
      'media_type': resolvedMediaType,
      'mime_type': effectiveMime,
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
    };

    DiagnosticLogger.instance.info('upload.enqueue', 'Enqueue upload', extra: {
      'filename': filename,
      'hash': hash.substring(0, 12),
      'media_type': resolvedMediaType,
      'mime_type': effectiveMime,
      'format': effectiveFormat,
      'album_group': effectiveGroup,
      'size_bytes': bytes.length,
      'is_live_photo': motionVideoBytes != null,
      'width': effectiveWidth,
      'height': effectiveHeight,
      if (effectiveCapturedAt != null) 'captured_at': effectiveCapturedAt.toUtc().toIso8601String(),
    });

    final effChunkSize = chunkSize > 0 ? chunkSize : defaultChunkSize;
    final totalChunks = bytes.isEmpty ? 1 : ((bytes.length + effChunkSize - 1) ~/ effChunkSize);
    final taskId = 'up_${DateTime.now().microsecondsSinceEpoch}_${hash.substring(0, 8)}';

    var effThumbSmPath = localThumbSmPath;
    if (effThumbSmPath.isEmpty && thumbBytes != null && thumbBytes.isNotEmpty) {
      effThumbSmPath = await _persistTempThumb('${taskId}_sm.jpg', thumbBytes);
    }
    var effThumbMdPath = localThumbMdPath;
    if (effThumbMdPath.isEmpty && thumbMdBytes != null && thumbMdBytes.isNotEmpty) {
      effThumbMdPath = await _persistTempThumb('${taskId}_md.jpg', thumbMdBytes);
    }

    // Avoid keeping large full-file byte buffers in RAM when a readable local file exists.
    Uint8List? memBytes = bytes;
    if (localPath.isNotEmpty) {
      try {
        if (await File(localPath).exists()) {
          memBytes = null;
        }
      } catch (_) {}
    }

    final task = TransferTask(
      id: taskId,
      direction: TransferDirection.upload,
      filename: filename,
      userId: userId,
      totalBytes: bytes.length,
      chunkSize: effChunkSize,
      totalChunks: totalChunks,
      objectHash: hash,
      mimeType: effectiveMime,
      localPath: localPath,
      localThumbSmPath: effThumbSmPath,
      localThumbMdPath: effThumbMdPath,
      commitMetadata: commitMeta,
      memoryBytes: memBytes,
      memoryThumbBytes: thumbBytes,
      memoryThumbMdBytes: thumbMdBytes,
      motionVideoBytes: motionVideoBytes,
    );
    _tasks.insert(0, task);
    notifyListeners();
    await _persist();
    if (autoStart) {
      unawaited(_runUploadTask(api, task));
    }
    return task;
  }

  Future<Directory> _resolveThumbTempDir() async {
    final base = _overrideDownloadDir ?? Directory.systemTemp;
    final dir = Directory('${base.path}/myphoto_upload_thumbs');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  Future<String> _persistTempThumb(String fileName, Uint8List data) async {
    try {
      final dir = await _resolveThumbTempDir();
      final f = File('${dir.path}/$fileName');
      await f.writeAsBytes(data, flush: true);
      return f.path;
    } catch (_) {
      return '';
    }
  }

  Future<void> _cleanupTaskTempThumbs(TransferTask task) async {
    task._memoryThumbSmBytes = null;
    task._memoryThumbMdBytes = null;
    for (final p in [task.localThumbSmPath, task.localThumbMdPath]) {
      if (p.isNotEmpty && p.contains('myphoto_upload_thumbs')) {
        try {
          final f = File(p);
          if (await f.exists()) await f.delete();
        } catch (_) {}
      }
    }
  }

  Future<T> _withUploadConcurrencyLimit<T>(Future<T> Function() fn) async {
    if (_uploadRunning >= maxConcurrentUploads) {
      final gate = Completer<void>();
      _uploadWaitQueue.addLast(gate);
      await gate.future;
    }
    _uploadRunning++;
    try {
      return await fn();
    } finally {
      _uploadRunning--;
      if (_uploadWaitQueue.isNotEmpty) {
        _uploadWaitQueue.removeFirst().complete();
      }
    }
  }

  /// Enqueues and starts a resumable Range download task (or reuses verified local copy).
  Future<TransferTask> enqueueDownload({
    required MeshImageApiClient api,
    required MediaAsset asset,
    bool autoStart = true,
  }) async {
    await ensureInitialized(api);
    _boundApi = api;
    final activeExisting = _tasks.where((t) =>
        t.direction == TransferDirection.download &&
        (t.status == TransferStatus.queued || t.status == TransferStatus.running) &&
        (t.assetId == asset.id || (asset.primaryObjectHash.isNotEmpty && t.objectHash == asset.primaryObjectHash))).firstOrNull;
    if (activeExisting != null) return activeExisting;

    AppLogger.instance.info(
      'DL_ENQUEUE',
      'id=${asset.id} file=${asset.originalFilename} mime=${asset.mimeType} albumGroup=${asset.albumGroup} '
      'isScreenshot=${asset.isScreenshot} origRel=${asset.originalRelativePath} '
      'hasCamExif=${asset.hasCameraExif} belongsToCam=${asset.belongsToCameraAlbum} '
      'capturedAt=${asset.capturedAt} exif=${asset.exifJson}',
    );

    final dlDir = await _resolveDownloadDir();
    final safeName = (asset.originalFilename.isNotEmpty ? asset.originalFilename : 'asset_${asset.id}')
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final targetPath = '${dlDir.path}/$safeName';

    final existingPath = await _findExistingDownload(api, asset, dlDir, targetPath);
    if (existingPath != null) {
      if (existingPath != targetPath) {
        await File(existingPath).copy(targetPath);
      }
      if (asset.primaryObjectHash.isNotEmpty) {
        _downloadedHashes[asset.primaryObjectHash] = targetPath;
      }
      final existingLen = asset.sizeBytes > 0 ? asset.sizeBytes : await File(targetPath).length();
      final reusedTask = TransferTask(
        id: 'dl_${DateTime.now().microsecondsSinceEpoch}_${asset.id}',
        direction: TransferDirection.download,
        filename: safeName,
        userId: 0,
        assetId: asset.id,
        totalBytes: existingLen,
        transferredBytes: existingLen,
        objectHash: asset.primaryObjectHash,
        mimeType: asset.mimeType.isNotEmpty ? asset.mimeType : 'application/octet-stream',
        localPath: targetPath,
        relativePath: asset.originalRelativePath,
        capturedAt: asset.hasCapturedTime ? asset.capturedAt : '',
        belongsToCameraAlbum: asset.belongsToCameraAlbum,
        albumGroup: asset.albumGroup,
        status: TransferStatus.completed,
      );
      final saved = await _saveDownloadedToGallery(reusedTask, targetPath);
      if (!saved) {
        reusedTask.error = '保存相册失败';
      }
      _tasks.insert(0, reusedTask);
      notifyListeners();
      await _persist();
      return reusedTask;
    }

    final task = TransferTask(
      id: 'dl_${DateTime.now().microsecondsSinceEpoch}_${asset.id}',
      direction: TransferDirection.download,
      filename: safeName,
      userId: 0,
      assetId: asset.id,
      totalBytes: asset.sizeBytes,
      objectHash: asset.primaryObjectHash,
      mimeType: asset.mimeType.isNotEmpty ? asset.mimeType : 'application/octet-stream',
      localPath: targetPath,
      relativePath: asset.originalRelativePath,
      capturedAt: asset.hasCapturedTime ? asset.capturedAt : '',
      belongsToCameraAlbum: asset.belongsToCameraAlbum,
      albumGroup: asset.albumGroup,
    );
    _tasks.insert(0, task);
    notifyListeners();
    await _persist();
    if (autoStart) {
      unawaited(_runDownloadTask(api, task));
    }
    return task;
  }

  void pauseTask(String id) {
    final task = _tasks.where((t) => t.id == id).firstOrNull;
    if (task == null) return;
    _pauseFlags[id] = true;
    if (task.status == TransferStatus.running || task.status == TransferStatus.queued) {
      task.status = TransferStatus.paused;
      task.speedBytesPerSec = 0;
      task.updatedAt = DateTime.now();
      notifyListeners();
      unawaited(_persist());
    }
  }

  Future<void> resumeTask(String id, [MeshImageApiClient? api]) async {
    final task = _tasks.where((t) => t.id == id).firstOrNull;
    final client = api ?? _boundApi;
    if (task == null || client == null) return;
    _pauseFlags[id] = false;
    task.error = '';
    if (task.direction == TransferDirection.upload) {
      await _runUploadTask(client, task);
    } else {
      await _runDownloadTask(client, task);
    }
  }

  Future<void> removeTask(String id) async {
    _pauseFlags[id] = true;
    final removing = _tasks.where((t) => t.id == id).toList();
    _tasks.removeWhere((t) => t.id == id);
    for (final t in removing) {
      unawaited(_cleanupTaskTempThumbs(t));
    }
    notifyListeners();
    await _persist();
  }

  Future<void> clearCompleted() async {
    final completed = _tasks.where((t) => t.status == TransferStatus.completed).toList();
    _tasks.removeWhere((t) => t.status == TransferStatus.completed);
    for (final t in completed) {
      unawaited(_cleanupTaskTempThumbs(t));
    }
    notifyListeners();
    await _persist();
  }

  Future<void> retryFailed([MeshImageApiClient? api, TransferDirection? direction]) async {
    final client = api ?? _boundApi;
    if (client == null) return;
    final failed = _tasks
        .where((t) => t.status == TransferStatus.failed && (direction == null || t.direction == direction))
        .toList();
    for (final t in failed) {
      unawaited(resumeTask(t.id, client));
    }
  }

  Future<void> resumeAllPaused([MeshImageApiClient? api, TransferDirection? direction]) async {
    final client = api ?? _boundApi;
    if (client == null) return;
    final paused = _tasks
        .where((t) => t.status == TransferStatus.paused && (direction == null || t.direction == direction))
        .toList();
    for (final t in paused) {
      unawaited(resumeTask(t.id, client));
    }
  }

  Future<Uint8List?> _loadThumbBytes(Uint8List? memBytes, String localThumbPath) async {
    if (memBytes != null && memBytes.isNotEmpty) return memBytes;
    if (localThumbPath.isNotEmpty) {
      try {
        final f = File(localThumbPath);
        if (await f.exists()) {
          final disk = await f.readAsBytes();
          if (disk.isNotEmpty) return disk;
        }
      } catch (_) {}
    }
    return null;
  }

  Future<({String hash, String storageNodeId, int sizeBytes})?> _uploadThumbnailBlob(
    MeshImageApiClient api,
    int userId,
    Uint8List? memBytes,
    String localThumbPath, {
    String variant = '',
  }) async {
    final thumbBytes = await _loadThumbBytes(memBytes, localThumbPath);
    if (thumbBytes == null || thumbBytes.isEmpty) return null;
    final tHash = sha256.convert(thumbBytes).toString();

    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final ex = await api.batchCheck([tHash]);
        if (ex.contains(tHash)) {
          return (hash: tHash, storageNodeId: '', sizeBytes: thumbBytes.length);
        }

        // Align with main upload mode: try direct OSS/S3 presigned upload if enabled, else relay chunks.
        try {
          final initData = await api.uploadInit(
            hash: tHash,
            contentType: 'image/jpeg',
            sizeBytes: thumbBytes.length,
            variant: variant,
          );
          if (initData['direct_upload'] == true && (initData['upload_url'] as String? ?? '').isNotEmpty) {
            final uploadUrl = initData['upload_url'] as String;
            final targetNodeId = (initData['target_node_id'] ?? '').toString();
            final rawHdrs = (initData['upload_headers'] as Map?) ?? {};
            final directHdrs = <String, String>{};
            for (final entry in rawHdrs.entries) {
              directHdrs[entry.key.toString()] = entry.value.toString();
            }
            directHdrs.putIfAbsent('Content-Type', () => 'image/jpeg');
            final putRes = await api.rawClient.put(Uri.parse(uploadUrl), headers: directHdrs, body: thumbBytes);
            if (putRes.statusCode >= 200 && putRes.statusCode < 300 && targetNodeId.isNotEmpty) {
              return (hash: tHash, storageNodeId: targetNodeId, sizeBytes: thumbBytes.length);
            }
          }
        } catch (_) {
          // Fall back to relay chunk upload when uploadInit is unavailable or direct PUT fails.
        }

        final cInit = await api.initChunkUpload(
          userId: userId,
          objectHash: tHash,
          contentType: 'image/jpeg',
          sizeBytes: thumbBytes.length,
          chunkSize: defaultChunkSize,
          variant: variant,
        );
        final upId = (cInit['upload_id'] ?? '').toString();
        if (upId.isNotEmpty) {
          await api.putChunk(uploadId: upId, index: 0, chunk: thumbBytes);
          await api.completeChunkUpload(uploadId: upId);
          return (hash: tHash, storageNodeId: '', sizeBytes: thumbBytes.length);
        }
      } catch (e) {
        debugPrint('Thumbnail upload attempt ${attempt + 1} failed: $e');
        if (attempt == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 350));
        }
      }
    }
    return null;
  }

  Future<void> _attachThumbnailsAndCommit(
    MeshImageApiClient api,
    TransferTask task,
    Map<String, dynamic> commitPayload,
  ) async {
    final smRes = await _uploadThumbnailBlob(api, task.userId, task._memoryThumbSmBytes, task.localThumbSmPath, variant: 'thumb_sm');
    if (smRes != null && smRes.hash.isNotEmpty) {
      commitPayload['thumb_sm_hash'] = smRes.hash;
      if (smRes.storageNodeId.isNotEmpty) {
        commitPayload['thumb_sm_storage_node_id'] = smRes.storageNodeId;
        commitPayload['thumb_sm_size_bytes'] = smRes.sizeBytes;
      }
    }
    final mdRes = await _uploadThumbnailBlob(api, task.userId, task._memoryThumbMdBytes, task.localThumbMdPath, variant: 'thumb_md');
    if (mdRes != null && mdRes.hash.isNotEmpty) {
      commitPayload['thumb_md_hash'] = mdRes.hash;
      if (mdRes.storageNodeId.isNotEmpty) {
        commitPayload['thumb_md_storage_node_id'] = mdRes.storageNodeId;
        commitPayload['thumb_md_size_bytes'] = mdRes.sizeBytes;
      }
    }
    // Upload motion video blob for Live Photo / Motion Photo
    if (task._motionVideoBytes != null && task._motionVideoBytes!.isNotEmpty) {
      final mvHash = sha256.convert(task._motionVideoBytes!).toString();
      bool mvExists = false;
      try {
        final ex = await api.batchCheck([mvHash]);
        mvExists = ex.contains(mvHash);
      } catch (_) {}
      if (!mvExists) {
        try {
          final cInit = await api.initChunkUpload(
            userId: task.userId,
            objectHash: mvHash,
            contentType: 'video/mp4',
            sizeBytes: task._motionVideoBytes!.length,
            chunkSize: defaultChunkSize,
          );
          final upId = (cInit['upload_id'] ?? '').toString();
          if (upId.isNotEmpty) {
            final totalChunks = (cInit['total_chunks'] as num?)?.toInt() ?? 1;
            final chunkSz = (cInit['chunk_size'] as num?)?.toInt() ?? defaultChunkSize;
            for (var i = 0; i < totalChunks; i++) {
              final start = i * chunkSz;
              final end = (start + chunkSz) > task._motionVideoBytes!.length
                  ? task._motionVideoBytes!.length
                  : (start + chunkSz);
              await api.putChunk(uploadId: upId, index: i, chunk: task._motionVideoBytes!.sublist(start, end));
            }
            await api.completeChunkUpload(uploadId: upId);
          }
        } catch (e) {
          debugPrint('Motion video upload failed: $e');
        }
      }
      commitPayload['paired_video_hash'] = mvHash;
      task._motionVideoBytes = null;
    }
    DiagnosticLogger.instance.info('upload.commit', 'Committing backup asset', extra: {
      'filename': task.filename,
      'hash': task.objectHash.length > 12 ? task.objectHash.substring(0, 12) : task.objectHash,
      'media_type': commitPayload['media_type'] ?? '',
      'album_group': commitPayload['album_group'] ?? '',
      'mime_type': commitPayload['mime_type'] ?? '',
      'has_paired_video': commitPayload.containsKey('paired_video_hash'),
      'has_thumb_sm': commitPayload.containsKey('thumb_sm_hash'),
      'has_thumb_md': commitPayload.containsKey('thumb_md_hash'),
    });
    await api.commitBackupAsset(commitPayload);
    DiagnosticLogger.instance.info('upload.commit.ok', 'Commit success', extra: {
      'filename': task.filename,
      'album_group': commitPayload['album_group'] ?? '',
    });
    task._memoryBytes = null;
    await _cleanupTaskTempThumbs(task);
  }

  Future<void> _runUploadTask(MeshImageApiClient api, TransferTask task) async {
    _boundApi = api;
    _pauseFlags[task.id] = false;
    await _withUploadConcurrencyLimit(() => _executeUploadTask(api, task));
  }

  Future<void> _executeUploadTask(MeshImageApiClient api, TransferTask task) async {
    if (_pauseFlags[task.id] == true) {
      task.status = TransferStatus.paused;
      task.speedBytesPerSec = 0;
      notifyListeners();
      await _persist();
      return;
    }
    task.status = TransferStatus.running;
    task.error = '';
    task.updatedAt = DateTime.now();
    notifyListeners();

    try {
      Uint8List? bytes = task._memoryBytes;
      if (bytes == null && task.localPath.isNotEmpty) {
        final f = File(task.localPath);
        if (await f.exists()) {
          bytes = await f.readAsBytes();
        }
      }
      if (bytes == null) {
        throw Exception('无法读取文件');
      }

      // 1. Instant dedup check
      final existing = await api.batchCheck([task.objectHash]);
      if (existing.contains(task.objectHash)) {
        final commitPayload = Map<String, dynamic>.from(task.commitMetadata);
        await _attachThumbnailsAndCommit(api, task, commitPayload);
        task.transferredBytes = task.totalBytes;
        task.status = TransferStatus.completed;
        task.speedBytesPerSec = 0;
        task.updatedAt = DateTime.now();
        notifyListeners();
        await _persist();
        onAnyUploadCompleted?.call();
        return;
      }

      if (_pauseFlags[task.id] == true) return;

      // 2. Determine relay chunk upload vs direct OSS upload
      final initData = await api.uploadInit(
        hash: task.objectHash,
        contentType: task.mimeType,
        sizeBytes: bytes.length,
      );

      final commitPayload = Map<String, dynamic>.from(task.commitMetadata);
      if (initData['direct_upload'] == true && (initData['upload_url'] as String? ?? '').isNotEmpty) {
        final uploadUrl = initData['upload_url'] as String;
        final targetNodeId = (initData['target_node_id'] ?? '').toString();
        final rawHdrs = (initData['upload_headers'] as Map?) ?? {};
        final directHdrs = <String, String>{};
        for (final entry in rawHdrs.entries) {
          directHdrs[entry.key.toString()] = entry.value.toString();
        }
        directHdrs.putIfAbsent('Content-Type', () => task.mimeType);
        final sw = Stopwatch()..start();
        final putRes = await api.rawClient.put(Uri.parse(uploadUrl), headers: directHdrs, body: bytes);
        if (putRes.statusCode >= 300) throw Exception('Direct PUT failed: ${putRes.statusCode}');
        sw.stop();
        task.transferredBytes = bytes.length;
        task.speedBytesPerSec = sw.elapsedMilliseconds > 0
            ? (bytes.length * 1000.0 / sw.elapsedMilliseconds)
            : bytes.length.toDouble();
        if (targetNodeId.isNotEmpty) commitPayload['storage_node_id'] = targetNodeId;
      } else {
        // Chunked resumable upload
        final chunkInit = await api.initChunkUpload(
          userId: task.userId,
          objectHash: task.objectHash,
          contentType: task.mimeType,
          sizeBytes: bytes.length,
          chunkSize: task.chunkSize,
        );
        task.uploadId = (chunkInit['upload_id'] ?? '').toString();
        task.chunkSize = (chunkInit['chunk_size'] as num?)?.toInt() ?? task.chunkSize;
        task.totalChunks = (chunkInit['total_chunks'] as num?)?.toInt() ?? task.totalChunks;
        final serverDone = ((chunkInit['uploaded_chunks'] as List?) ?? []).map((e) => (e as num).toInt()).toSet();
        task.uploadedChunks.addAll(serverDone);

        int calcTransferred() {
          var sum = 0;
          for (final idx in task.uploadedChunks) {
            final start = idx * task.chunkSize;
            final end = (start + task.chunkSize) > bytes!.length ? bytes.length : (start + task.chunkSize);
            if (end > start) sum += (end - start);
          }
          return sum;
        }

        task.transferredBytes = calcTransferred();
        notifyListeners();
        await _persist();

        for (var i = 0; i < task.totalChunks; i++) {
          if (_pauseFlags[task.id] == true) {
            task.status = TransferStatus.paused;
            task.speedBytesPerSec = 0;
            task.updatedAt = DateTime.now();
            notifyListeners();
            await _persist();
            return;
          }
          if (task.uploadedChunks.contains(i)) continue;

          final start = i * task.chunkSize;
          final end = (start + task.chunkSize) > bytes.length ? bytes.length : (start + task.chunkSize);
          final slice = bytes.sublist(start, end);
          final sw = Stopwatch()..start();
          await api.putChunk(uploadId: task.uploadId, index: i, chunk: slice);
          sw.stop();

          task.uploadedChunks.add(i);
          task.transferredBytes = calcTransferred();
          task.speedBytesPerSec = sw.elapsedMilliseconds > 0
              ? (slice.length * 1000.0 / sw.elapsedMilliseconds)
              : slice.length.toDouble();
          task.updatedAt = DateTime.now();
          notifyListeners();
          await _persist();
        }

        if (_pauseFlags[task.id] == true) {
          task.status = TransferStatus.paused;
          task.speedBytesPerSec = 0;
          notifyListeners();
          await _persist();
          return;
        }

        await api.completeChunkUpload(uploadId: task.uploadId);
      }

      await _attachThumbnailsAndCommit(api, task, commitPayload);
      task.transferredBytes = task.totalBytes;
      task.status = TransferStatus.completed;
      task.speedBytesPerSec = 0;
      task.updatedAt = DateTime.now();
      DiagnosticLogger.instance.info('upload.complete', 'Upload completed', extra: {
        'filename': task.filename,
        'hash': task.objectHash.length > 12 ? task.objectHash.substring(0, 12) : task.objectHash,
        'total_bytes': task.totalBytes,
      });
      notifyListeners();
      await _persist();
      onAnyUploadCompleted?.call();
    } catch (e) {
      if (_pauseFlags[task.id] == true) {
        task.status = TransferStatus.paused;
      } else {
        task.status = TransferStatus.failed;
        task.error = e.toString();
        DiagnosticLogger.instance.error('upload.failed', 'Upload failed', extra: {
          'filename': task.filename,
          'hash': task.objectHash.length > 12 ? task.objectHash.substring(0, 12) : task.objectHash,
          'error': e.toString(),
        });
      }
      task.speedBytesPerSec = 0;
      task.updatedAt = DateTime.now();
      notifyListeners();
      await _persist();
    }
  }

  bool _isVideoTransfer(TransferTask task) {
    final mime = task.mimeType.toLowerCase();
    if (mime.startsWith('video/')) return true;
    final lower = task.filename.toLowerCase();
    return lower.endsWith('.mp4') ||
        lower.endsWith('.mov') ||
        lower.endsWith('.m4v') ||
        lower.endsWith('.avi') ||
        lower.endsWith('.mkv') ||
        lower.endsWith('.webm') ||
        lower.endsWith('.3gp');
  }

  /// Resolves the target MediaStore album relativePath, preferring the asset's
  /// original folder (when valid for Android MediaStore) and falling back to MyPhoto.
  static String resolveTargetGalleryRelativePath(String rawRelativePath, {required bool isVideo}) {
    final fallback = isVideo ? 'Movies/MyPhoto' : 'Pictures/MyPhoto';
    var cleaned = rawRelativePath.trim().replaceAll('\\', '/');
    for (final prefix in ['/storage/emulated/0/', 'storage/emulated/0/', '/sdcard/', 'sdcard/']) {
      if (cleaned.toLowerCase().startsWith(prefix)) {
        cleaned = cleaned.substring(prefix.length);
        break;
      }
    }
    cleaned = cleaned.replaceAll(RegExp(r'^/+|/+$'), '');
    if (cleaned.isEmpty) return fallback;

    final firstSeg = cleaned.split('/').first.toLowerCase();
    final allowedRoots = isVideo ? const {'dcim', 'movies', 'pictures'} : const {'dcim', 'pictures'};
    if (allowedRoots.contains(firstSeg)) {
      return cleaned;
    }
    return fallback;
  }

  Future<DateTime?> _resolveCreationDate(TransferTask task, String filePath, {required bool isVideo}) async {
    if (task.capturedAt.isNotEmpty) {
      final dt = DateTime.tryParse(task.capturedAt);
      if (dt != null && dt.year >= 1971) return dt.toLocal();
    }
    try {
      final f = File(filePath);
      final bytes = (await f.exists() && await f.length() <= 32 * 1024 * 1024)
          ? await f.readAsBytes()
          : Uint8List(0);
      final meta = extractFullMediaMetadata(
        bytes,
        filename: task.filename,
        mediaType: isVideo ? 'video' : 'photo',
      );
      if (meta.capturedAt != null && meta.capturedAt!.year >= 1971) {
        return meta.capturedAt!.toLocal();
      }
    } catch (_) {}
    final fnMatch = RegExp(r'(?:^|[^0-9])(20\d{2})(\d{2})(\d{2})[_-]?(\d{2})(\d{2})(\d{2})(?:[^0-9]|$)').firstMatch(task.filename);
    if (fnMatch != null) {
      final y = int.tryParse(fnMatch.group(1)!) ?? 0;
      final m = int.tryParse(fnMatch.group(2)!) ?? 0;
      final d = int.tryParse(fnMatch.group(3)!) ?? 0;
      final hh = int.tryParse(fnMatch.group(4)!) ?? 0;
      final mm = int.tryParse(fnMatch.group(5)!) ?? 0;
      final ss = int.tryParse(fnMatch.group(6)!) ?? 0;
      if (m >= 1 && m <= 12 && d >= 1 && d <= 31 && hh <= 23 && mm <= 59 && ss <= 59) {
        return DateTime(y, m, d, hh, mm, ss);
      }
    }
    return null;
  }

  Future<bool> _saveViaNativeAndroidGallery(
    String filePath, {
    required String title,
    required String relativePath,
    required String mimeType,
    required bool isVideo,
    DateTime? creationDate,
  }) async {
    try {
      final res = await _galleryChannel.invokeMethod<Map<dynamic, dynamic>>('saveToGalleryDetailed', {
        'path': filePath,
        'title': title,
        'relativePath': relativePath,
        'mimeType': mimeType,
        'isVideo': isVideo,
        if (creationDate != null) 'creationDateMs': creationDate.millisecondsSinceEpoch,
      });
      if (res == null) {
        AppLogger.instance.warn('GALLERY_NATIVE', 'saveToGalleryDetailed returned null for title=$title rel=$relativePath');
        return false;
      }
      final ok = res['ok'] == true;
      final actualRel = (res['actualRelativePath'] ?? '').toString();
      final actualBucket = (res['actualBucket'] ?? '').toString();
      final err = (res['error'] ?? '').toString();
      final rawLogs = (res['logs'] as List?)?.map((e) => e.toString()).join(' ; ') ?? '';
      AppLogger.instance.log(
        'GALLERY_NATIVE',
        'ok=$ok title=$title reqRel=$relativePath actualRel=$actualRel actualBucket=$actualBucket err=$err trace=[$rawLogs]',
        level: ok ? 'INFO' : 'WARN',
      );
      return ok;
    } catch (e) {
      AppLogger.instance.error('GALLERY_NATIVE', 'channel_error title=$title rel=$relativePath err=$e');
      return false;
    }
  }

  /// Detects the current device's default camera storage album relative path
  /// (e.g. `DCIM/Camera`, `DCIM/100ANDRO`, `DCIM`).
  Future<String> detectDefaultCameraAlbumRelativePath({bool refresh = false}) async {
    if (_detectCameraAlbumOverride != null) {
      final raw = await _detectCameraAlbumOverride!();
      final cleaned = raw.trim().replaceAll('\\', '/').replaceAll(RegExp(r'^/+|/+$'), '');
      AppLogger.instance.info('CAM_DETECT', 'source=override result=$cleaned');
      return cleaned;
    }
    if (!refresh && _cachedCameraAlbumPath != null && _cachedCameraAlbumPath!.isNotEmpty) {
      AppLogger.instance.info('CAM_DETECT', 'source=cache result=$_cachedCameraAlbumPath');
      return _cachedCameraAlbumPath!;
    }
    var detected = '';
    if (Platform.isAndroid) {
      try {
        final res = await _galleryChannel.invokeMethod<String>('detectCameraAlbum');
        if (res != null && res.trim().isNotEmpty) {
          detected = res.trim().replaceAll('\\', '/').replaceAll(RegExp(r'^/+|/+$'), '');
        }
      } catch (e) {
        AppLogger.instance.warn('CAM_DETECT', 'native_detect_err=$e');
      }
    }
    if (detected.isEmpty) {
      detected = 'DCIM/Camera';
    }
    _cachedCameraAlbumPath = detected;
    AppLogger.instance.info('CAM_DETECT', 'source=native result=$detected');
    return detected;
  }

  Future<bool> _saveDownloadedToGallery(TransferTask task, String filePath) async {
    final isVideo = _isVideoTransfer(task);
    final defaultPath = isVideo ? 'Movies/MyPhoto' : 'Pictures/MyPhoto';
    final creationDate = await _resolveCreationDate(task, filePath, isVideo: isVideo);
    if (creationDate != null) {
      try {
        await File(filePath).setLastModified(creationDate);
      } catch (_) {}
    }

    Future<String> resolveAlbumPath() async {
      if (task.belongsToCameraAlbum) {
        final detectedCamera = await detectDefaultCameraAlbumRelativePath();
        if (detectedCamera.isNotEmpty) {
          final resolvedCam = resolveTargetGalleryRelativePath(detectedCamera, isVideo: isVideo);
          AppLogger.instance.info(
            'DL_ALBUM',
            'file=${task.filename} belongsToCam=true albumGroup=${task.albumGroup} taskRel=${task.relativePath} detectedCam=$detectedCamera -> target=$resolvedCam',
          );
          return resolvedCam;
        }
      }
      final fallbackResolved = resolveTargetGalleryRelativePath(task.relativePath, isVideo: isVideo);
      AppLogger.instance.info(
        'DL_ALBUM',
        'file=${task.filename} belongsToCam=${task.belongsToCameraAlbum} albumGroup=${task.albumGroup} taskRel=${task.relativePath} -> target=$fallbackResolved',
      );
      return fallbackResolved;
    }

    if (_saveToGalleryOverride != null) {
      final targetRelPath = await resolveAlbumPath();
      task.relativePath = targetRelPath;
      return _saveToGalleryOverride!(
        filePath,
        isVideo: isVideo,
        title: task.filename,
        relativePath: targetRelPath,
        creationDate: creationDate,
      );
    }
    if (_overrideDownloadDir != null) return true;
    if (!Platform.isAndroid && !Platform.isIOS) return true;
    var finalSaved = false;
    try {
      final perm = await PhotoManager.requestPermissionExtend(
        requestOption: const PermissionRequestOption(
          androidPermission: AndroidPermission(
            type: RequestType.common,
            mediaLocation: true,
          ),
        ),
      );
      if (!perm.hasAccess) {
        AppLogger.instance.warn('DL_SAVE', 'permission denied file=${task.filename} state=$perm');
        return false;
      }
      final targetRelPath = await resolveAlbumPath();
      task.relativePath = targetRelPath;
      if (Platform.isAndroid) {
        if (await _saveViaNativeAndroidGallery(
          filePath,
          title: task.filename,
          relativePath: targetRelPath,
          mimeType: task.mimeType,
          isVideo: isVideo,
          creationDate: creationDate,
        )) {
          finalSaved = true;
          return true;
        }
        AppLogger.instance.warn('DL_SAVE', 'native primary failed, trying fallback defaultPath=$defaultPath file=${task.filename}');
        if (targetRelPath != defaultPath &&
            await _saveViaNativeAndroidGallery(
              filePath,
              title: task.filename,
              relativePath: defaultPath,
              mimeType: task.mimeType,
              isVideo: isVideo,
              creationDate: creationDate,
            )) {
          task.relativePath = defaultPath;
          finalSaved = true;
          return true;
        }
      }
      Future<AssetEntity?> trySave(String relPath) {
        return isVideo
            ? PhotoManager.editor.saveVideo(
                File(filePath),
                title: task.filename,
                relativePath: relPath,
                creationDate: creationDate,
              )
            : PhotoManager.editor.saveImageWithPath(
                filePath,
                title: task.filename,
                relativePath: relPath,
                creationDate: creationDate,
              );
      }

      AssetEntity? saved;
      try {
        saved = await trySave(targetRelPath);
        AppLogger.instance.info('DL_SAVE', 'PhotoManager fallback primary rel=$targetRelPath savedId=${saved?.id}');
      } catch (e) {
        AppLogger.instance.warn('DL_SAVE', 'PhotoManager fallback primary err=$e');
        saved = null;
      }
      if (saved == null && targetRelPath != defaultPath) {
        saved = await trySave(defaultPath);
        AppLogger.instance.info('DL_SAVE', 'PhotoManager fallback default rel=$defaultPath savedId=${saved?.id}');
        if (saved != null) task.relativePath = defaultPath;
      }
      finalSaved = saved != null;
      return finalSaved;
    } catch (e) {
      AppLogger.instance.error('DL_SAVE', 'Save to gallery failed file=${task.filename} err=$e');
      debugPrint('Save to gallery failed: $e');
      return false;
    } finally {
      AppLogger.instance.scheduleAutoFlush(
        _boundApi,
        reason: 'download_trace',
        summary: '${task.filename} -> ${task.relativePath} saved=$finalSaved',
      );
    }
  }

  Future<void> _finalizeDownload(TransferTask task, String targetPath) async {
    if (task.objectHash.isNotEmpty) {
      _downloadedHashes[task.objectHash] = targetPath;
    }
    final saved = await _saveDownloadedToGallery(task, targetPath);
    final actualLen = task.totalBytes > 0 ? task.totalBytes : await File(targetPath).length();
    task.transferredBytes = actualLen;
    task.status = TransferStatus.completed;
    task.error = saved ? '' : '保存相册失败';
    task.speedBytesPerSec = 0;
    task.updatedAt = DateTime.now();
    notifyListeners();
    await _persist();
  }

  Future<void> _runDownloadTask(MeshImageApiClient api, TransferTask task) async {
    _boundApi = api;
    _pauseFlags[task.id] = false;
    task.status = TransferStatus.running;
    task.error = '';
    task.updatedAt = DateTime.now();
    notifyListeners();

    RandomAccessFile? raf;
    try {
      final dlDir = await _resolveDownloadDir();
      final targetPath = task.localPath.isNotEmpty ? task.localPath : '${dlDir.path}/${task.filename}';
      task.localPath = targetPath;
      final targetFile = File(targetPath);
      if (await targetFile.exists() && task.totalBytes > 0 && await targetFile.length() >= task.totalBytes) {
        await _finalizeDownload(task, targetPath);
        return;
      }
      final partFile = File('$targetPath.part');
      var offset = 0;
      if (await partFile.exists()) {
        offset = await partFile.length();
      }
      if (task.totalBytes > 0 && offset >= task.totalBytes) {
        await partFile.rename(targetPath);
        await _finalizeDownload(task, targetPath);
        return;
      }

      final uri = Uri.parse(api.mediaUrl(task.assetId, variant: 'original'));
      final req = http.Request('GET', uri);
      req.headers.addAll(api.authHeaders());
      if (offset > 0) {
        req.headers['Range'] = 'bytes=$offset-';
      }

      final streamed = await api.rawClient.send(req);
      if (streamed.statusCode >= 300) {
        throw Exception('HTTP ${streamed.statusCode}');
      }

      final isPartial = streamed.statusCode == 206;
      if (!isPartial && offset > 0) {
        offset = 0;
      }
      task.transferredBytes = offset;

      final fileHandle = await partFile.open(mode: isPartial ? FileMode.append : FileMode.write);
      raf = fileHandle;
      var windowBytes = 0;
      final sw = Stopwatch()..start();

      await for (final chunk in streamed.stream) {
        if (_pauseFlags[task.id] == true) {
          await fileHandle.flush();
          await fileHandle.close();
          raf = null;
          task.status = TransferStatus.paused;
          task.speedBytesPerSec = 0;
          task.updatedAt = DateTime.now();
          notifyListeners();
          await _persist();
          return;
        }
        await fileHandle.writeFrom(chunk);
        task.transferredBytes += chunk.length;
        windowBytes += chunk.length;
        if (sw.elapsedMilliseconds >= 250) {
          task.speedBytesPerSec = windowBytes * 1000.0 / sw.elapsedMilliseconds;
          windowBytes = 0;
          sw.reset();
          notifyListeners();
        }
      }
      await fileHandle.flush();
      await fileHandle.close();
      raf = null;

      await partFile.rename(targetPath);
      await _finalizeDownload(task, targetPath);
    } catch (e) {
      try {
        await raf?.close();
      } catch (_) {}
      if (_pauseFlags[task.id] == true) {
        task.status = TransferStatus.paused;
      } else {
        task.status = TransferStatus.failed;
        task.error = e.toString();
      }
      task.speedBytesPerSec = 0;
      task.updatedAt = DateTime.now();
      notifyListeners();
      await _persist();
    }
  }
}
