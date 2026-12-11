import 'dart:math' as math;
import 'dart:typed_data';
import 'package:crypto/crypto.dart';
import 'package:flutter/cupertino.dart';
import 'package:photo_manager/photo_manager.dart';
import '../services/api_client.dart';
import '../services/app_logger.dart';
import '../services/backup_sync_service.dart';
import '../services/local_thumb_helper.dart';
import '../services/media_metadata.dart';
import '../services/transfer_manager.dart';
import '../theme/ios_theme.dart';
import '../widgets/fast_draggable_scrollbar.dart';

class LocalPickerScreen extends StatefulWidget {
  final MeshImageApiClient api;
  final int userId;

  const LocalPickerScreen({super.key, required this.api, required this.userId});

  @override
  State<LocalPickerScreen> createState() => _LocalPickerScreenState();
}

class _LocalPickerScreenState extends State<LocalPickerScreen> {
  static const int _pageSize = 200;

  final ScrollController _scrollCtrl = ScrollController();
  List<AssetPathEntity> _albums = [];
  final Map<String, int> _albumCounts = {};
  final Map<String, Uint8List?> _albumCoverCache = {};
  String _detectedCameraFolder = '';
  AssetPathEntity? _activeAlbum;
  List<AssetEntity> _items = [];
  int _totalCount = 0;
  int _loadedEndIndex = 0;
  bool _hasMore = false;
  bool _loadingMore = false;
  bool _jumpingYear = false;
  List<int> _yearOptions = [];
  int? _activeJumpYear;
  bool _limitedAccess = false;
  bool _permissionDenied = false;

  final Set<String> _selectedIds = {};
  final Set<String> _cloudHashes = {};
  final Map<String, Uint8List?> _thumbCache = {};
  bool _loading = true;
  bool _uploading = false;
  bool _mediaLocPermHint = false;
  String? _status;

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
    _loadLocalAssets();
  }

  @override
  void dispose() {
    _scrollCtrl.removeListener(_onScroll);
    _scrollCtrl.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients || _loadingMore || !_hasMore) return;
    if (_scrollCtrl.position.pixels >= _scrollCtrl.position.maxScrollExtent - 320) {
      _loadNextPage();
    }
  }

  void _sortDescending(List<AssetEntity> list) {
    list.sort((a, b) {
      final ad = a.createDateTime.year >= 1980 ? a.createDateTime : a.modifiedDateTime;
      final bd = b.createDateTime.year >= 1980 ? b.createDateTime : b.modifiedDateTime;
      return bd.compareTo(ad);
    });
  }

  bool _isPrimaryCameraAlbum(AssetPathEntity p) {
    if (p.isAll) return false;
    final n = p.name.trim().toLowerCase();
    if (_detectedCameraFolder.isNotEmpty && n == _detectedCameraFolder) return true;
    return n == 'camera' ||
        n == '相机' ||
        n == 'dcim' ||
        n == 'camera roll' ||
        n == '胶卷' ||
        n == '本机照片';
  }

  Future<void> _loadLocalAssets() async {
    setState(() {
      _loading = true;
      _status = null;
      _permissionDenied = false;
      _limitedAccess = false;
    });
    try {
      final perm = await PhotoManager.requestPermissionExtend(
        requestOption: const PermissionRequestOption(
          androidPermission: AndroidPermission(
            type: RequestType.common,
            mediaLocation: true,
          ),
        ),
      );
      _mediaLocPermHint = await ensureOsMediaLocationPermission();
      if (!perm.hasAccess) {
        setState(() {
          _permissionDenied = true;
          _status = IOSTheme.tr('需要相册权限', 'Permission needed');
        });
        return;
      }
      _limitedAccess = perm == PermissionState.limited;

      final filterOption = FilterOptionGroup(
        orders: [
          const OrderOption(type: OrderOptionType.createDate, asc: false),
        ],
      );
      final paths = await PhotoManager.getAssetPathList(
        type: RequestType.common,
        onlyAll: false,
        filterOption: filterOption,
      );
      if (paths.isEmpty) {
        setState(() {
          _albums = [];
          _albumCounts.clear();
          _items = [];
          _totalCount = 0;
        });
        return;
      }

      try {
        final camRel = await TransferManager.instance.detectDefaultCameraAlbumRelativePath();
        final seg = camRel.split('/').last.trim().toLowerCase();
        if (seg.isNotEmpty && !seg.contains('screenshot')) {
          _detectedCameraFolder = seg;
        }
      } catch (_) {}

      _albumCounts.clear();
      _albumCoverCache.clear();
      for (final p in paths) {
        try {
          _albumCounts[p.id] = await p.assetCountAsync;
        } catch (_) {
          _albumCounts[p.id] = 0;
        }
      }

      final nonEmpty = paths.where((p) => p.isAll || (_albumCounts[p.id] ?? 0) > 0).toList();
      final source = nonEmpty.isNotEmpty ? nonEmpty : paths;
      final others = source.where((p) => !p.isAll && !_isPrimaryCameraAlbum(p)).toList()
        ..sort((a, b) => (_albumCounts[b.id] ?? 0).compareTo(_albumCounts[a.id] ?? 0));
      final ordered = <AssetPathEntity>[
        ...source.where(_isPrimaryCameraAlbum),
        ...source.where((p) => p.isAll),
        ...others,
      ];

      final primaryAlbum = ordered.where((p) => _isPrimaryCameraAlbum(p) && (_albumCounts[p.id] ?? 0) > 0).firstOrNull;
      final defaultAlbum = primaryAlbum ?? ordered.firstWhere((p) => p.isAll, orElse: () => ordered.first);
      _albums = ordered;
      try {
        final synced = await widget.api.syncAlbums(userId: widget.userId);
        _cloudHashes
          ..clear()
          ..addAll(synced.map((a) => a.primaryObjectHash).where((h) => h.isNotEmpty));
      } catch (_) {}
      await _selectAlbum(defaultAlbum);
    } catch (e) {
      if (mounted) setState(() => _status = '${IOSTheme.tr('读取相册失败', 'Load failed')}: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _selectAlbum(AssetPathEntity path) async {
    final total = await path.assetCountAsync;
    final firstBatch = total > 0 ? await path.getAssetListRange(start: 0, end: math.min(total, _pageSize)) : <AssetEntity>[];
    _sortDescending(firstBatch);
    final years = <int>[];
    if (firstBatch.isNotEmpty && total > 0) {
      final newestYear = firstBatch.first.createDateTime.year;
      var oldestYear = firstBatch.last.createDateTime.year;
      if (total > firstBatch.length) {
        try {
          final tail = await path.getAssetListRange(start: total - 1, end: total);
          if (tail.isNotEmpty) oldestYear = tail.first.createDateTime.year;
        } catch (_) {}
      }
      if (newestYear >= 1990 && oldestYear >= 1990 && newestYear >= oldestYear) {
        for (var y = newestYear; y >= oldestYear && newestYear - y <= 15; y--) {
          years.add(y);
        }
      }
    }
    if (!mounted) return;
    setState(() {
      _activeAlbum = path;
      _totalCount = total;
      _items = firstBatch;
      _loadedEndIndex = firstBatch.length;
      _hasMore = firstBatch.length < total;
      _yearOptions = years;
      _activeJumpYear = null;
    });
    if (_scrollCtrl.hasClients) {
      _scrollCtrl.jumpTo(0);
    }
  }

  Future<void> _jumpToYear(int? targetYear) async {
    final album = _activeAlbum;
    if (album == null || _jumpingYear || _totalCount <= 0) return;
    if (targetYear == null) {
      setState(() => _jumpingYear = true);
      try {
        final batch = await album.getAssetListRange(start: 0, end: math.min(_totalCount, _pageSize));
        _sortDescending(batch);
        if (!mounted) return;
        setState(() {
          _items = batch;
          _loadedEndIndex = batch.length;
          _hasMore = batch.length < _totalCount;
          _activeJumpYear = null;
        });
        if (_scrollCtrl.hasClients) _scrollCtrl.jumpTo(0);
      } finally {
        if (mounted) setState(() => _jumpingYear = false);
      }
      return;
    }

    setState(() => _jumpingYear = true);
    try {
      var lo = 0;
      var hi = _totalCount - 1;
      var ans = 0;
      while (lo <= hi) {
        final mid = (lo + hi) >> 1;
        final probe = await album.getAssetListRange(start: mid, end: mid + 1);
        if (probe.isEmpty) break;
        final y = probe.first.createDateTime.year;
        if (y <= targetYear) {
          ans = mid;
          hi = mid - 1;
        } else {
          lo = mid + 1;
        }
      }
      final endIdx = math.min(_totalCount, ans + _pageSize);
      final batch = await album.getAssetListRange(start: ans, end: endIdx);
      _sortDescending(batch);
      if (!mounted) return;
      setState(() {
        _items = batch;
        _loadedEndIndex = endIdx;
        _hasMore = endIdx < _totalCount;
        _activeJumpYear = targetYear;
      });
      if (_scrollCtrl.hasClients) _scrollCtrl.jumpTo(0);
    } finally {
      if (mounted) setState(() => _jumpingYear = false);
    }
  }

  Future<void> _loadNextPage() async {
    final album = _activeAlbum;
    if (album == null || _loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    try {
      final nextEnd = math.min(_totalCount, _loadedEndIndex + _pageSize);
      final batch = await album.getAssetListRange(start: _loadedEndIndex, end: nextEnd);
      if (!mounted) return;
      setState(() {
        _items.addAll(batch);
        _sortDescending(_items);
        _loadedEndIndex = nextEnd;
        _hasMore = batch.isNotEmpty && _loadedEndIndex < _totalCount;
      });
    } finally {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  Future<void> _loadAllRemaining() async {
    while (_hasMore && mounted) {
      await _loadNextPage();
    }
  }

  Future<Uint8List?> _getThumb(AssetEntity asset) async {
    if (_thumbCache.containsKey(asset.id)) return _thumbCache[asset.id];
    final data = await asset.thumbnailDataWithSize(const ThumbnailSize.square(260));
    _thumbCache[asset.id] = data;
    return data;
  }

  Future<Uint8List?> _getAlbumCover(AssetPathEntity album) async {
    if (_albumCoverCache.containsKey(album.id)) return _albumCoverCache[album.id];
    try {
      final list = await album.getAssetListRange(start: 0, end: 1);
      if (list.isEmpty) {
        _albumCoverCache[album.id] = null;
        return null;
      }
      final data = await list.first.thumbnailDataWithSize(const ThumbnailSize.square(140));
      _albumCoverCache[album.id] = data;
      return data;
    } catch (_) {
      _albumCoverCache[album.id] = null;
      return null;
    }
  }

  void _toggleSelection(String id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
      } else {
        _selectedIds.add(id);
      }
    });
  }

  void _toggleSelectAll() {
    final allSelected = _items.isNotEmpty && _items.every((e) => _selectedIds.contains(e.id));
    setState(() {
      if (allSelected) {
        _selectedIds.clear();
      } else {
        _selectedIds.addAll(_items.map((e) => e.id));
      }
    });
  }

  void _toggleDateGroup(List<AssetEntity> groupItems) {
    final ids = groupItems.map((e) => e.id).toList();
    final allInGroup = ids.isNotEmpty && ids.every(_selectedIds.contains);
    setState(() {
      if (allInGroup) {
        _selectedIds.removeAll(ids);
      } else {
        _selectedIds.addAll(ids);
      }
    });
  }

  String _itemDateLabel(AssetEntity item) {
    final raw = item.createDateTime.year >= 1980 ? item.createDateTime : item.modifiedDateTime;
    final dt = raw.toLocal();
    if (dt.year < 1980) return IOSTheme.tr('更早', 'Earlier');
    return IOSTheme.tr('${dt.year}年${dt.month}月${dt.day}日', '${dt.year}-${dt.month}-${dt.day}');
  }

  List<MapEntry<String, List<AssetEntity>>> _groupedDateSections() {
    final map = <String, List<AssetEntity>>{};
    for (final item in _items) {
      final label = _itemDateLabel(item);
      map.putIfAbsent(label, () => []).add(item);
    }
    return map.entries.toList();
  }

  Future<void> _openPreview(int index) async {
    await Navigator.of(context).push(
      CupertinoPageRoute(
        builder: (_) => _LocalAssetPreviewScreen(
          items: _items,
          initialIndex: index,
          selectedIds: _selectedIds,
          onToggle: _toggleSelection,
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _uploadSelected() async {
    if (_selectedIds.isEmpty) return;
    if (!await BackupSyncService.confirmSyncOnCurrentNetwork(context)) {
      return;
    }
    final chosen = _items.where((e) => _selectedIds.contains(e.id)).toList();
    setState(() {
      _uploading = true;
      _status = '${IOSTheme.tr('加入队列', 'Queueing')} ${chosen.length}...';
    });
    try {
      var queued = 0;
      var skipped = 0;
      for (final item in chosen) {
        final origFile = await item.originFile;
        Uint8List? bytes = await item.originBytes;
        if (bytes == null && origFile != null) {
          bytes = await origFile.readAsBytes();
        }
        if (bytes == null) continue;
        final hash = sha256.convert(bytes).toString();
        if (_cloudHashes.contains(hash) || TransferManager.instance.hasQueuedOrRunningUpload(hash)) {
          skipped++;
          continue;
        }
        _cloudHashes.add(hash);
        queued++;
        final meta = await resolveAssetMetadata(item, bytes);
        if (meta.latitude == null || meta.longitude == null) {
          AppLogger.instance.info('GEO', 'no_gps file=${item.title ?? item.id} id=${item.id} rel=${item.relativePath ?? ''} perm=$_mediaLocPermHint');
        } else {
          AppLogger.instance.info('GEO', 'ok file=${item.title ?? item.id} lat=${meta.latitude!.toStringAsFixed(4)} lng=${meta.longitude!.toStringAsFixed(4)} loc=${meta.location}');
        }
        final motionVideo = meta.isLivePhoto ? extractMotionVideoBytes(bytes) : null;
        final thumbs = await extractLocalThumbnails(item);
        final fname = item.title ?? (item.type == AssetType.video ? 'video_${item.id}.mp4' : 'photo_${item.id}.jpg');
        if (mounted) {
          setState(() => _status = '${IOSTheme.tr('已加入队列', 'Queued')} $queued / ${chosen.length}');
        }
        final isShot = meta.albumGroup == 'screenshot' ||
            fname.toLowerCase().contains('screenshot') ||
            (item.relativePath?.toLowerCase().contains('screenshot') ?? false);
        var effectiveGroup = meta.albumGroup;
        final effectiveExif = Map<String, dynamic>.from(meta.exif);
        if (item.type == AssetType.image && (effectiveGroup == 'camera' || effectiveGroup == 'screenshot')) {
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
            }
          }
        }
        await TransferManager.instance.enqueueUpload(
          api: widget.api,
          userId: widget.userId,
          filename: fname,
          bytes: bytes,
          mediaType: item.type == AssetType.video ? 'VIDEO' : 'IMAGE',
          isScreenshot: isShot,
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
      }
      if (mounted) {
        if (queued == 0 && skipped > 0) {
          setState(() {
            _selectedIds.clear();
            _status = IOSTheme.tr('$skipped 项已备份', '$skipped already backed up');
          });
          return;
        }
        Navigator.of(context).pop(queued);
      }
    } catch (e) {
      if (mounted) setState(() => _status = '${IOSTheme.tr('加入传输失败', 'Queue failed')}: $e');
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  String _albumDisplayName(AssetPathEntity a) {
    if (a.isAll) return IOSTheme.tr('全部照片与视频', 'All Photos & Videos');
    return a.name;
  }

  void _pickAlbumSheet() {
    if (_albums.isEmpty) return;
    showCupertinoModalPopup<void>(
      context: context,
      builder: (sheetCtx) => DefaultTextStyle(
        style: TextStyle(
          color: IOSTheme.textPrimary,
          fontSize: 14,
          decoration: TextDecoration.none,
        ),
        child: Container(
          constraints: BoxConstraints(maxHeight: MediaQuery.of(sheetCtx).size.height * 0.72),
          decoration: BoxDecoration(
            color: IOSTheme.bgPanel,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
            border: Border(top: BorderSide(color: IOSTheme.border, width: 0.9)),
          ),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const SizedBox(height: 10),
                Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: IOSTheme.borderStrong,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 12, 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              IOSTheme.tr('选择设备相册', 'Device Albums'),
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                                color: IOSTheme.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              IOSTheme.tr('共 ${_albums.length} 个相册', '${_albums.length} albums'),
                              style: TextStyle(fontSize: 12, color: IOSTheme.textDim),
                            ),
                          ],
                        ),
                      ),
                      CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        minSize: 28,
                        onPressed: () => Navigator.of(sheetCtx).pop(),
                        child: Text(
                          IOSTheme.tr('关闭', 'Close'),
                          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ],
                  ),
                ),
                Container(height: 0.6, color: IOSTheme.border),
                Flexible(
                  child: ListView.separated(
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 16),
                    itemCount: _albums.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (_, idx) {
                      final a = _albums[idx];
                      final isActive = _activeAlbum?.id == a.id;
                      final isPrimary = _isPrimaryCameraAlbum(a);
                      final cachedCount = _albumCounts[a.id];
                      return GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          Navigator.of(sheetCtx).pop();
                          _selectAlbum(a);
                        },
                        child: Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: isActive ? IOSTheme.accentBlue.withOpacity(0.12) : IOSTheme.bgElev,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: isActive ? IOSTheme.accentBlue.withOpacity(0.55) : IOSTheme.border,
                              width: isActive ? 1.1 : 0.8,
                            ),
                          ),
                          child: Row(
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: Container(
                                  width: 52,
                                  height: 52,
                                  color: IOSTheme.bgHover,
                                  child: FutureBuilder<Uint8List?>(
                                    future: _getAlbumCover(a),
                                    builder: (_, snap) {
                                      if (snap.hasData && snap.data != null) {
                                        return Image.memory(snap.data!, fit: BoxFit.cover);
                                      }
                                      return Icon(
                                        isPrimary
                                            ? CupertinoIcons.camera_fill
                                            : (a.isAll ? CupertinoIcons.photo_on_rectangle : CupertinoIcons.folder_fill),
                                        size: 22,
                                        color: isActive ? IOSTheme.accentBlue : IOSTheme.textFaint,
                                      );
                                    },
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Flexible(
                                          child: Text(
                                            _albumDisplayName(a),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 15,
                                              fontWeight: FontWeight.w600,
                                              color: IOSTheme.textPrimary,
                                            ),
                                          ),
                                        ),
                                        if (isPrimary) ...[
                                          const SizedBox(width: 6),
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: IOSTheme.accentBlue.withOpacity(0.16),
                                              borderRadius: BorderRadius.circular(6),
                                            ),
                                            child: Text(
                                              IOSTheme.tr('原相册', 'Camera'),
                                              style: const TextStyle(
                                                fontSize: 10,
                                                fontWeight: FontWeight.w600,
                                                color: IOSTheme.accentBlue,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    FutureBuilder<int>(
                                      initialData: cachedCount,
                                      future: cachedCount != null ? null : a.assetCountAsync,
                                      builder: (_, snap) {
                                        final cnt = snap.data;
                                        return Text(
                                          cnt != null
                                              ? IOSTheme.tr('$cnt 项媒体', '$cnt items')
                                              : IOSTheme.tr('读取中...', 'Loading...'),
                                          style: TextStyle(fontSize: 12, color: IOSTheme.textDim),
                                        );
                                      },
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              Icon(
                                isActive ? CupertinoIcons.checkmark_circle_fill : CupertinoIcons.chevron_right,
                                size: isActive ? 22 : 16,
                                color: isActive ? IOSTheme.accentBlue : IOSTheme.textFaint,
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final albumTitle = _activeAlbum == null
        ? IOSTheme.tr('全部', 'All')
        : (_activeAlbum!.isAll ? IOSTheme.tr('全部', 'All') : _activeAlbum!.name);

    return CupertinoPageScaffold(
      backgroundColor: IOSTheme.bgBase,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: IOSTheme.barBackground,
        middle: GestureDetector(
          onTap: _albums.length > 1 ? _pickAlbumSheet : null,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 5),
            decoration: BoxDecoration(
              color: IOSTheme.bgElev,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: IOSTheme.border, width: 0.8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  _activeAlbum != null && _isPrimaryCameraAlbum(_activeAlbum!)
                      ? CupertinoIcons.camera_fill
                      : CupertinoIcons.photo_on_rectangle,
                  size: 13,
                  color: IOSTheme.accentBlue,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    '$albumTitle ($_totalCount)',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: IOSTheme.textPrimary),
                  ),
                ),
                if (_albums.length > 1)
                  Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: Icon(CupertinoIcons.chevron_down, size: 12, color: IOSTheme.textDim),
                  ),
              ],
            ),
          ),
        ),
        trailing: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: (_uploading || _selectedIds.isEmpty) ? null : _uploadSelected,
          child: _uploading
              ? const CupertinoActivityIndicator()
              : Text(
                  '${IOSTheme.tr('上传', 'Upload')}(${_selectedIds.length})',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
        ),
      ),
      child: SafeArea(
        child: Column(
          children: [
            if (_limitedAccess)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                color: IOSTheme.bgPanel,
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        IOSTheme.tr('仅部分相册权限', 'Limited photo access'),
                        style: TextStyle(fontSize: 12, color: IOSTheme.textDim),
                      ),
                    ),
                    CupertinoButton(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      color: IOSTheme.accentBlue,
                      minSize: 26,
                      onPressed: () async {
                        await PhotoManager.presentLimited();
                        await _loadLocalAssets();
                      },
                      child: Text(IOSTheme.tr('授权全部', 'Allow All'), style: const TextStyle(fontSize: 12, color: CupertinoColors.white)),
                    ),
                  ],
                ),
              ),
            if (_status != null)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                color: IOSTheme.bgPanel,
                child: Row(
                  children: [
                    Expanded(
                      child: Text(_status!, style: TextStyle(fontSize: 12, color: IOSTheme.textDim)),
                    ),
                    if (_permissionDenied)
                      CupertinoButton(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                        minSize: 24,
                        onPressed: PhotoManager.openSetting,
                        child: Text(IOSTheme.tr('去设置', 'Settings'), style: const TextStyle(fontSize: 12)),
                      ),
                  ],
                ),
              ),
            if (_yearOptions.length > 1)
              Container(
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: IOSTheme.bgPanel,
                  border: Border(bottom: BorderSide(color: IOSTheme.border, width: 0.4)),
                ),
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: GestureDetector(
                        onTap: _jumpingYear ? null : () => _jumpToYear(null),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: _activeJumpYear == null ? IOSTheme.accentBlue : IOSTheme.bgElev,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            IOSTheme.tr('最新', 'Latest'),
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: _activeJumpYear == null ? CupertinoColors.white : IOSTheme.textPrimary,
                            ),
                          ),
                        ),
                      ),
                    ),
                    for (final y in _yearOptions)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: GestureDetector(
                          onTap: _jumpingYear ? null : () => _jumpToYear(y),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: _activeJumpYear == y ? IOSTheme.accentBlue : IOSTheme.bgElev,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '$y',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: _activeJumpYear == y ? CupertinoColors.white : IOSTheme.textPrimary,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            if (_items.isNotEmpty)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: IOSTheme.bgPanel,
                  border: Border(bottom: BorderSide(color: IOSTheme.border, width: 0.5)),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    CupertinoButton(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      minSize: 28,
                      color: IOSTheme.bgElev,
                      borderRadius: BorderRadius.circular(14),
                      onPressed: _uploading ? null : _toggleSelectAll,
                      child: Text(
                        (_items.isNotEmpty && _items.every((e) => _selectedIds.contains(e.id)))
                            ? IOSTheme.tr('取消全选', 'Deselect All')
                            : IOSTheme.tr('全选', 'Select All'),
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: IOSTheme.accentBlue),
                      ),
                    ),
                    Text(
                      IOSTheme.tr('${_selectedIds.length}/${_items.length} · 点日期全选', '${_selectedIds.length}/${_items.length} selected'),
                      style: TextStyle(fontSize: 12, color: IOSTheme.textDim),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: _loading
                  ? const Center(child: CupertinoActivityIndicator())
                  : _items.isEmpty
                      ? Center(child: Text(IOSTheme.tr('暂无媒体', 'No media'), style: TextStyle(color: IOSTheme.textDim)))
                      : FastDraggableScrollbar(
                          controller: _scrollCtrl,
                          labelBuilder: (frac) {
                            if (_items.isEmpty) return '';
                            final idx = (frac * (_items.length - 1)).round().clamp(0, _items.length - 1);
                            final dt = _items[idx].createDateTime;
                            return '${dt.year}-${dt.month.toString().padLeft(2, '0')}';
                          },
                          child: CustomScrollView(
                            controller: _scrollCtrl,
                            slivers: [
                            for (final sec in _groupedDateSections()) ...[
                              SliverToBoxAdapter(
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: _uploading ? null : () => _toggleDateGroup(sec.value),
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(10, 10, 10, 6),
                                    child: Row(
                                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                      children: [
                                        Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Builder(builder: (_) {
                                              final allInGroup = sec.value.isNotEmpty &&
                                                  sec.value.every((e) => _selectedIds.contains(e.id));
                                              return Container(
                                                width: 18,
                                                height: 18,
                                                margin: const EdgeInsets.only(right: 7),
                                                decoration: BoxDecoration(
                                                  shape: BoxShape.circle,
                                                  color: allInGroup ? IOSTheme.accentBlue : CupertinoColors.transparent,
                                                  border: Border.all(
                                                    color: allInGroup ? IOSTheme.accentBlue : IOSTheme.borderStrong,
                                                    width: 1.4,
                                                  ),
                                                ),
                                                child: allInGroup
                                                    ? const Icon(CupertinoIcons.check_mark, size: 11, color: CupertinoColors.white)
                                                    : null,
                                              );
                                            }),
                                            Text(
                                              sec.key,
                                              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
                                            ),
                                          ],
                                        ),
                                        Text(
                                          '${sec.value.where((e) => _selectedIds.contains(e.id)).length}/${sec.value.length}',
                                          style: TextStyle(fontSize: 12, color: IOSTheme.textFaint),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              SliverPadding(
                                padding: const EdgeInsets.symmetric(horizontal: 3),
                                sliver: SliverGrid(
                                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: 3,
                                    mainAxisSpacing: 3,
                                    crossAxisSpacing: 3,
                                  ),
                                  delegate: SliverChildBuilderDelegate(
                                    (context, index) {
                                      final item = sec.value[index];
                                      final flatIndex = _items.indexOf(item);
                                      final selected = _selectedIds.contains(item.id);
                                      return ClipRRect(
                                        borderRadius: BorderRadius.circular(6),
                                        child: Stack(
                                          fit: StackFit.expand,
                                          children: [
                                            GestureDetector(
                                              onTap: _uploading ? null : () => _openPreview(flatIndex < 0 ? 0 : flatIndex),
                                              child: FutureBuilder<Uint8List?>(
                                                future: _getThumb(item),
                                                builder: (context, snap) {
                                                  if (snap.hasData && snap.data != null) {
                                                    return Image.memory(snap.data!, fit: BoxFit.cover);
                                                  }
                                                  return Container(color: IOSTheme.bgElev);
                                                },
                                              ),
                                            ),
                                            if (item.type == AssetType.video)
                                              Positioned(
                                                left: 5,
                                                bottom: 5,
                                                child: IOSTheme.frostedPill(
                                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                                  child: Text(
                                                    '${(item.duration ~/ 60).toString().padLeft(2, '0')}:${(item.duration % 60).toString().padLeft(2, '0')}',
                                                    style: const TextStyle(color: CupertinoColors.white, fontSize: 10, fontWeight: FontWeight.w600),
                                                  ),
                                                ),
                                              ),
                                            Positioned(
                                              top: 0,
                                              right: 0,
                                              child: GestureDetector(
                                                behavior: HitTestBehavior.opaque,
                                                onTap: _uploading ? null : () => _toggleSelection(item.id),
                                                child: Padding(
                                                  padding: const EdgeInsets.all(6),
                                                  child: Container(
                                                    width: 24,
                                                    height: 24,
                                                    decoration: BoxDecoration(
                                                      shape: BoxShape.circle,
                                                      color: selected ? IOSTheme.accentBlue : CupertinoColors.black.withOpacity(0.45),
                                                      border: Border.all(color: CupertinoColors.white, width: 1.5),
                                                    ),
                                                    child: selected
                                                        ? const Icon(CupertinoIcons.check_mark, size: 14, color: CupertinoColors.white)
                                                        : null,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                                    childCount: sec.value.length,
                                  ),
                                ),
                              ),
                            ],
                            if (_hasMore)
                              SliverToBoxAdapter(
                                child: Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: GestureDetector(
                                    onTap: _loadAllRemaining,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(vertical: 14),
                                      decoration: BoxDecoration(
                                        color: IOSTheme.bgElev,
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: Row(
                                        mainAxisAlignment: MainAxisAlignment.center,
                                        children: [
                                          _loadingMore
                                              ? const CupertinoActivityIndicator()
                                              : const Icon(CupertinoIcons.arrow_down_circle, color: IOSTheme.accentBlue, size: 18),
                                          const SizedBox(width: 6),
                                          Text(
                                            IOSTheme.tr('加载全部', 'Load All'),
                                            style: TextStyle(fontSize: 13, color: IOSTheme.textDim, fontWeight: FontWeight.w600),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            const SliverPadding(padding: EdgeInsets.only(bottom: 24)),
                          ],
                        ),
                      ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LocalAssetPreviewScreen extends StatefulWidget {
  final List<AssetEntity> items;
  final int initialIndex;
  final Set<String> selectedIds;
  final ValueChanged<String> onToggle;

  const _LocalAssetPreviewScreen({
    required this.items,
    required this.initialIndex,
    required this.selectedIds,
    required this.onToggle,
  });

  @override
  State<_LocalAssetPreviewScreen> createState() => _LocalAssetPreviewScreenState();
}

class _LocalAssetPreviewScreenState extends State<_LocalAssetPreviewScreen> {
  late PageController _pageCtrl;
  late int _currentIndex;
  final Map<String, Uint8List?> _previewCache = {};

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex;
    _pageCtrl = PageController(initialPage: widget.initialIndex);
  }

  @override
  void dispose() {
    _pageCtrl.dispose();
    super.dispose();
  }

  Future<Uint8List?> _loadFullPreview(AssetEntity entity) async {
    if (_previewCache.containsKey(entity.id)) return _previewCache[entity.id];
    Uint8List? data;
    if (entity.type != AssetType.video) {
      data = await entity.originBytes;
    }
    data ??= await entity.thumbnailDataWithSize(const ThumbnailSize(1600, 1600));
    _previewCache[entity.id] = data;
    return data;
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.items[_currentIndex];
    final isSelected = widget.selectedIds.contains(item.id);
    final dt = item.createDateTime.year >= 1980 ? item.createDateTime.toLocal() : item.modifiedDateTime.toLocal();

    return CupertinoPageScaffold(
      backgroundColor: CupertinoColors.black,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: CupertinoColors.black.withOpacity(0.55),
        border: null,
        leading: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: () => Navigator.of(context).pop(),
          child: const Icon(CupertinoIcons.back, color: CupertinoColors.white),
        ),
        middle: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              item.title ?? item.id,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(color: CupertinoColors.white, fontSize: 13, fontWeight: FontWeight.w600),
            ),
            Text(
              '${formatAssetTimestamp(dt)}${item.width > 0 ? ' · ${item.width}×${item.height}' : ''}',
              style: const TextStyle(color: CupertinoColors.systemGrey, fontSize: 11),
            ),
          ],
        ),
        trailing: GestureDetector(
          onTap: () {
            widget.onToggle(item.id);
            setState(() {});
          },
          child: Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: isSelected ? IOSTheme.accentBlue : CupertinoColors.black.withOpacity(0.45),
              border: Border.all(color: CupertinoColors.white, width: 1.6),
            ),
            child: isSelected ? const Icon(CupertinoIcons.check_mark, size: 15, color: CupertinoColors.white) : null,
          ),
        ),
      ),
      child: Stack(
        children: [
          PageView.builder(
            scrollDirection: Axis.vertical,
            controller: _pageCtrl,
            itemCount: widget.items.length,
            onPageChanged: (idx) => setState(() => _currentIndex = idx),
            itemBuilder: (context, idx) {
              final e = widget.items[idx];
              return Center(
                child: InteractiveViewer(
                  panEnabled: false,
                  minScale: 1.0,
                  maxScale: 5.0,
                  child: FutureBuilder<Uint8List?>(
                    future: _loadFullPreview(e),
                    builder: (_, snap) {
                      if (snap.hasData && snap.data != null) {
                        return Image.memory(snap.data!, fit: BoxFit.contain);
                      }
                      return const CupertinoActivityIndicator(color: CupertinoColors.white);
                    },
                  ),
                ),
              );
            },
          ),
          Positioned(
            left: 20,
            right: 20,
            bottom: 28,
            child: Center(
              child: GestureDetector(
                onTap: () {
                  widget.onToggle(item.id);
                  setState(() {});
                },
                child: IOSTheme.frostedPill(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isSelected ? CupertinoIcons.check_mark_circled_solid : CupertinoIcons.circle,
                        color: isSelected ? IOSTheme.accentBlue : CupertinoColors.white,
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        isSelected
                            ? IOSTheme.tr('已选', 'Selected')
                            : IOSTheme.tr('选择', 'Select'),
                        style: const TextStyle(color: CupertinoColors.white, fontSize: 13, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
