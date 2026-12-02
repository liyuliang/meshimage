import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'api_client.dart';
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
  TransferStatus status;
  double speedBytesPerSec;
  String error;
  DateTime updatedAt;
  Map<String, dynamic> commitMetadata;

  // Ephemeral in-memory bytes for active upload session (with localPath fallback).
  Uint8List? _memoryBytes;
  Uint8List? _memoryThumbBytes;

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
    this.status = TransferStatus.queued,
    this.speedBytesPerSec = 0,
    this.error = '',
    DateTime? updatedAt,
    Map<String, dynamic>? commitMetadata,
    Uint8List? memoryBytes,
    Uint8List? memoryThumbBytes,
  })  : uploadedChunks = uploadedChunks ?? <int>{},
        updatedAt = updatedAt ?? DateTime.now(),
        commitMetadata = commitMetadata ?? <String, dynamic>{},
        _memoryBytes = memoryBytes,
        _memoryThumbBytes = memoryThumbBytes;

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
      status: st,
      error: (json['error'] ?? '').toString(),
      updatedAt: DateTime.tryParse((json['updated_at'] ?? '').toString()) ?? DateTime.now(),
      commitMetadata: ((json['commit_metadata'] as Map?) ?? {}).cast<String, dynamic>(),
    );
  }
}

/// Persistent resumable upload & download manager backed by HTTP Range & server chunks.
class TransferManager extends ChangeNotifier {
  TransferManager._();
  static final TransferManager instance = TransferManager._();

  static TransferManager createForTest({Directory? downloadDir}) {
    final mgr = TransferManager._();
    mgr._overrideDownloadDir = downloadDir;
    return mgr;
  }

  static const _prefsKey = 'myphoto_transfer_tasks_v1';
  static const _dlHashPrefsKey = 'myphoto_dl_hashes_v1';
  static const int defaultChunkSize = 512 * 1024; // 512 KB

  final List<TransferTask> _tasks = [];
  final Map<String, String> _downloadedHashes = {};
  bool _initialized = false;
  Directory? _overrideDownloadDir;
  MeshImageApiClient? _boundApi;
  final Map<String, bool> _pauseFlags = {};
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

    final commitMeta = <String, dynamic>{
      'owner_id': userId,
      'original_filename': filename,
      'media_type': mediaType.toUpperCase() == 'VIDEO' ? 'video' : 'photo',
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

    final effChunkSize = chunkSize > 0 ? chunkSize : defaultChunkSize;
    final totalChunks = bytes.isEmpty ? 1 : ((bytes.length + effChunkSize - 1) ~/ effChunkSize);
    final task = TransferTask(
      id: 'up_${DateTime.now().microsecondsSinceEpoch}_${hash.substring(0, 8)}',
      direction: TransferDirection.upload,
      filename: filename,
      userId: userId,
      totalBytes: bytes.length,
      chunkSize: effChunkSize,
      totalChunks: totalChunks,
      objectHash: hash,
      mimeType: effectiveMime,
      localPath: localPath,
      commitMetadata: commitMeta,
      memoryBytes: bytes,
      memoryThumbBytes: thumbBytes,
    );
    _tasks.insert(0, task);
    notifyListeners();
    await _persist();
    if (autoStart) {
      unawaited(_runUploadTask(api, task));
    }
    return task;
  }

  /// Enqueues and starts a resumable Range download task (or reuses verified local copy).
  Future<TransferTask> enqueueDownload({
    required MeshImageApiClient api,
    required MediaAsset asset,
    bool autoStart = true,
  }) async {
    await ensureInitialized(api);
    final activeExisting = _tasks.where((t) =>
        t.direction == TransferDirection.download &&
        (t.status == TransferStatus.queued || t.status == TransferStatus.running) &&
        (t.assetId == asset.id || (asset.primaryObjectHash.isNotEmpty && t.objectHash == asset.primaryObjectHash))).firstOrNull;
    if (activeExisting != null) return activeExisting;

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
        status: TransferStatus.completed,
      );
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
    _tasks.removeWhere((t) => t.id == id);
    notifyListeners();
    await _persist();
  }

  Future<void> clearCompleted() async {
    _tasks.removeWhere((t) => t.status == TransferStatus.completed);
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

  Future<String?> _uploadThumbnailBlob(MeshImageApiClient api, int userId, Uint8List? thumbBytes) async {
    if (thumbBytes == null || thumbBytes.isEmpty) return null;
    try {
      final tHash = sha256.convert(thumbBytes).toString();
      final ex = await api.batchCheck([tHash]);
      if (!ex.contains(tHash)) {
        final cInit = await api.initChunkUpload(
          userId: userId,
          objectHash: tHash,
          contentType: 'image/jpeg',
          sizeBytes: thumbBytes.length,
          chunkSize: defaultChunkSize,
        );
        final upId = (cInit['upload_id'] ?? '').toString();
        if (upId.isNotEmpty) {
          await api.putChunk(uploadId: upId, index: 0, chunk: thumbBytes);
          await api.completeChunkUpload(uploadId: upId);
        }
      }
      return tHash;
    } catch (_) {
      return null;
    }
  }

  Future<void> _runUploadTask(MeshImageApiClient api, TransferTask task) async {
    _boundApi = api;
    _pauseFlags[task.id] = false;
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
          task._memoryBytes = bytes;
        }
      }
      if (bytes == null) {
        throw Exception('无法读取本地待上传文件数据，请重新选择');
      }

      // 1. Instant dedup check
      final existing = await api.batchCheck([task.objectHash]);
      if (existing.contains(task.objectHash)) {
        final commitPayload = Map<String, dynamic>.from(task.commitMetadata);
        final thumbHash = await _uploadThumbnailBlob(api, task.userId, task._memoryThumbBytes);
        if (thumbHash != null && thumbHash.isNotEmpty) {
          commitPayload['thumb_sm_hash'] = thumbHash;
        }
        await api.commitBackupAsset(commitPayload);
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

      final thumbHash = await _uploadThumbnailBlob(api, task.userId, task._memoryThumbBytes);
      if (thumbHash != null && thumbHash.isNotEmpty) {
        commitPayload['thumb_sm_hash'] = thumbHash;
      }
      await api.commitBackupAsset(commitPayload);
      task.transferredBytes = task.totalBytes;
      task.status = TransferStatus.completed;
      task.speedBytesPerSec = 0;
      task.updatedAt = DateTime.now();
      notifyListeners();
      await _persist();
      onAnyUploadCompleted?.call();
    } catch (e) {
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
      final partFile = File('$targetPath.part');
      var offset = 0;
      if (await partFile.exists()) {
        offset = await partFile.length();
      }
      if (task.totalBytes > 0 && offset >= task.totalBytes) {
        await partFile.rename(targetPath);
        task.transferredBytes = task.totalBytes;
        task.status = TransferStatus.completed;
        task.speedBytesPerSec = 0;
        notifyListeners();
        await _persist();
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
      if (task.objectHash.isNotEmpty) {
        _downloadedHashes[task.objectHash] = targetPath;
      }
      task.status = TransferStatus.completed;
      task.speedBytesPerSec = 0;
      task.updatedAt = DateTime.now();
      notifyListeners();
      await _persist();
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
