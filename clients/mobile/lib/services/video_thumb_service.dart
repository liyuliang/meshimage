import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'api_client.dart';
import 'media_cache.dart';

typedef VideoFrameExtractor = Future<Uint8List?> Function(String url, Map<String, String> headers);

/// Lazily extracts JPEG cover frames for video assets missing `thumb_sm_hash`
/// using Android's native `MediaMetadataRetriever` (HTTP Range friendly), caches
/// locally in `MediaCacheService`, and backfills `thumb_sm_hash` to the server.
class VideoThumbnailService {
  VideoThumbnailService._();
  static final VideoThumbnailService instance = VideoThumbnailService._();

  static VideoThumbnailService createForTest({
    MediaCacheService? cache,
    VideoFrameExtractor? extractor,
  }) {
    final svc = VideoThumbnailService._();
    svc._cache = cache;
    svc.extractorOverride = extractor;
    return svc;
  }

  static const MethodChannel _channel = MethodChannel('meshimage/video_thumb');
  static const int maxConcurrentExtractions = 2;

  MediaCacheService? _cache;
  VideoFrameExtractor? extractorOverride;

  final Map<int, Future<Uint8List?>> _inFlight = {};
  final Set<int> _backfilledIds = {};
  final Set<int> _failedIds = {};

  int _running = 0;
  final Queue<Completer<void>> _waitQueue = Queue<Completer<void>>();

  MediaCacheService get _cacheSvc => _cache ?? MediaCacheService.instance;

  bool hasBackfilled(int assetId) => _backfilledIds.contains(assetId);

  Future<T> _withConcurrencyLimit<T>(Future<T> Function() fn) async {
    if (_running >= maxConcurrentExtractions) {
      final gate = Completer<void>();
      _waitQueue.addLast(gate);
      await gate.future;
    }
    _running++;
    try {
      return await fn();
    } finally {
      _running--;
      if (_waitQueue.isNotEmpty) {
        _waitQueue.removeFirst().complete();
      }
    }
  }

  Future<Uint8List?> getOrExtract({
    required MeshImageApiClient api,
    required int userId,
    required MediaAsset asset,
  }) async {
    final cacheKey = asset.thumbCacheKey(api.baseUrl, variant: 'thumb_sm');
    final local = await _cacheSvc.getCachedOnly(cacheKey);
    if (local != null && local.isNotEmpty) {
      return local;
    }
    if (asset.thumbSmHash.isNotEmpty) {
      return _cacheSvc.getOrFetch(
        cacheKey,
        api.mediaUrl(asset.id, variant: 'thumb_sm'),
        headers: api.authHeaders(),
      );
    }
    if (asset.isArchivePendingRestore || _failedIds.contains(asset.id)) {
      return null;
    }

    final existingTask = _inFlight[asset.id];
    if (existingTask != null) return existingTask;

    final task = _withConcurrencyLimit<Uint8List?>(() async {
      final url = api.mediaUrl(asset.id, variant: 'original');
      final hdrs = api.authHeaders();
      Uint8List? frameBytes;
      try {
        if (extractorOverride != null) {
          frameBytes = await extractorOverride!(url, hdrs);
        } else {
          frameBytes = await _channel.invokeMethod<Uint8List>('extractThumbnail', {
            'url': url,
            'headers': hdrs,
            'maxEdge': 360,
          });
        }
      } catch (_) {
        frameBytes = null;
      }

      if (frameBytes == null || frameBytes.isEmpty) {
        _failedIds.add(asset.id);
        return null;
      }

      await _cacheSvc.putCached(cacheKey, frameBytes);
      if (!_backfilledIds.contains(asset.id)) {
        _backfilledIds.add(asset.id);
        unawaited(_backfillCoverToServer(api: api, userId: userId, assetId: asset.id, jpegBytes: frameBytes));
      }
      return frameBytes;
    });

    _inFlight[asset.id] = task;
    try {
      return await task;
    } finally {
      if (identical(_inFlight[asset.id], task)) {
        _inFlight.remove(asset.id);
      }
    }
  }

  Future<void> _backfillCoverToServer({
    required MeshImageApiClient api,
    required int userId,
    required int assetId,
    required Uint8List jpegBytes,
  }) async {
    try {
      final tHash = sha256.convert(jpegBytes).toString();
      final existing = await api.batchCheck([tHash]);
      if (!existing.contains(tHash)) {
        final initRes = await api.initChunkUpload(
          userId: userId,
          objectHash: tHash,
          contentType: 'image/jpeg',
          sizeBytes: jpegBytes.length,
          chunkSize: 512 * 1024,
        );
        final upId = (initRes['upload_id'] ?? '').toString();
        if (upId.isEmpty) return;
        await api.putChunk(uploadId: upId, index: 0, chunk: jpegBytes);
        await api.completeChunkUpload(uploadId: upId);
      }
      await api.updateAsset(assetId: assetId, actorId: userId, thumbSmHash: tHash);
      final tag = tHash.length > 12 ? tHash.substring(0, 12) : tHash;
      await _cacheSvc.putCached('${api.baseUrl}_asset_${assetId}_thumb_sm_$tag', jpegBytes);
    } catch (_) {
      _backfilledIds.remove(assetId);
    }
  }
}
