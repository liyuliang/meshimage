import 'dart:typed_data';
import 'package:flutter/cupertino.dart';
import 'package:photo_manager/photo_manager.dart';
import '../services/api_client.dart';
import '../services/media_metadata.dart';
import '../theme/ios_theme.dart';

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
  AssetPathEntity? _activeAlbum;
  List<AssetEntity> _items = [];
  int _totalCount = 0;
  int _nextPage = 0;
  bool _hasMore = false;
  bool _loadingMore = false;
  bool _limitedAccess = false;
  bool _permissionDenied = false;

  final Set<String> _selectedIds = {};
  final Map<String, Uint8List?> _thumbCache = {};
  bool _loading = true;
  bool _uploading = false;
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
      if (!perm.hasAccess) {
        setState(() {
          _permissionDenied = true;
          _status = IOSTheme.tr('未获得相册权限，请授权访问全部图片与视频', 'Photo/video permission denied');
        });
        return;
      }
      _limitedAccess = perm == PermissionState.limited;

      final paths = await PhotoManager.getAssetPathList(
        type: RequestType.common,
        onlyAll: false,
      );
      if (paths.isEmpty) {
        setState(() {
          _albums = [];
          _items = [];
          _totalCount = 0;
        });
        return;
      }

      final allPath = paths.firstWhere((p) => p.isAll, orElse: () => paths.first);
      _albums = paths;
      await _selectAlbum(allPath);
    } catch (e) {
      if (mounted) setState(() => _status = '${IOSTheme.tr('读取相册失败', 'Load failed')}: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _selectAlbum(AssetPathEntity path) async {
    final total = await path.assetCountAsync;
    final firstBatch = total > 0 ? await path.getAssetListPaged(page: 0, size: _pageSize) : <AssetEntity>[];
    if (!mounted) return;
    setState(() {
      _activeAlbum = path;
      _totalCount = total;
      _items = firstBatch;
      _nextPage = 1;
      _hasMore = firstBatch.length < total;
    });
  }

  Future<void> _loadNextPage() async {
    final album = _activeAlbum;
    if (album == null || _loadingMore || !_hasMore) return;
    setState(() => _loadingMore = true);
    try {
      final batch = await album.getAssetListPaged(page: _nextPage, size: _pageSize);
      if (!mounted) return;
      setState(() {
        _items.addAll(batch);
        _nextPage++;
        _hasMore = batch.isNotEmpty && _items.length < _totalCount;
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
    final data = await asset.thumbnailDataWithSize(const ThumbnailSize.square(240));
    _thumbCache[asset.id] = data;
    return data;
  }

  Future<void> _uploadSelected() async {
    if (_selectedIds.isEmpty) return;
    final chosen = _items.where((e) => _selectedIds.contains(e.id)).toList();
    setState(() {
      _uploading = true;
      _status = '${IOSTheme.tr('准备解析并上传', 'Preparing')} ${chosen.length}...';
    });
    try {
      var done = 0;
      for (final item in chosen) {
        Uint8List? bytes = await item.originBytes;
        if (bytes == null) {
          final f = await item.originFile;
          if (f != null) {
            bytes = await f.readAsBytes();
          }
        }
        if (bytes == null) continue;
        done++;
        final meta = await resolveAssetMetadata(item, bytes);
        final fname = item.title ?? (item.type == AssetType.video ? 'video_${item.id}.mp4' : 'photo_${item.id}.jpg');
        if (mounted) {
          setState(() => _status = '${IOSTheme.tr('正在上传', 'Uploading')} $done / ${chosen.length}: $fname');
        }
        final isShot = meta.albumGroup == 'screenshot' ||
            fname.toLowerCase().contains('screenshot') ||
            (item.relativePath?.toLowerCase().contains('screenshot') ?? false);
        await widget.api.uploadBytesAndCommit(
          userId: widget.userId,
          filename: fname,
          bytes: bytes,
          mediaType: item.type == AssetType.video ? 'video' : 'photo',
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
          exif: meta.exif,
          albumGroup: meta.albumGroup,
        );
      }
      if (mounted) {
        Navigator.of(context).pop(done);
      }
    } catch (e) {
      if (mounted) setState(() => _status = '${IOSTheme.tr('上传失败', 'Upload failed')}: $e');
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  void _pickAlbumSheet() {
    if (_albums.isEmpty) return;
    showCupertinoModalPopup(
      context: context,
      builder: (sheetCtx) => CupertinoActionSheet(
        title: Text(IOSTheme.tr('选择设备相册', 'Device Album')),
        actions: [
          for (final a in _albums)
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.of(sheetCtx).pop();
                _selectAlbum(a);
              },
              child: FutureBuilder<int>(
                future: a.assetCountAsync,
                builder: (_, snap) {
                  final name = a.isAll ? IOSTheme.tr('全部图片与视频', 'All Photos & Videos') : a.name;
                  final cnt = snap.data;
                  return Text(cnt != null ? '$name ($cnt)' : name);
                },
              ),
            ),
        ],
        cancelButton: CupertinoActionSheetAction(
          onPressed: () => Navigator.of(sheetCtx).pop(),
          child: Text(IOSTheme.tr('取消', 'Cancel')),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final albumTitle = _activeAlbum == null
        ? IOSTheme.tr('全部照片与视频', 'All Media')
        : (_activeAlbum!.isAll ? IOSTheme.tr('全部照片与视频', 'All Media') : _activeAlbum!.name);

    return CupertinoPageScaffold(
      backgroundColor: IOSTheme.bgBase,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: IOSTheme.barBackground,
        middle: GestureDetector(
          onTap: _albums.length > 1 ? _pickAlbumSheet : null,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  '$albumTitle (${_items.length}/$_totalCount)',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14, color: IOSTheme.textPrimary),
                ),
              ),
              if (_albums.length > 1)
                Icon(CupertinoIcons.chevron_down, size: 14, color: IOSTheme.textDim),
            ],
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
                        IOSTheme.tr('当前仅授权部分照片，点击可授权全部图片与视频', 'Limited photo access granted'),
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
                      child: Text(IOSTheme.tr('全部授权', 'Allow All'), style: const TextStyle(fontSize: 12, color: CupertinoColors.white)),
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
            Expanded(
              child: _loading
                  ? const Center(child: CupertinoActivityIndicator())
                  : _items.isEmpty
                      ? Center(child: Text(IOSTheme.tr('本机暂无图片或视频', 'No media on device'), style: TextStyle(color: IOSTheme.textDim)))
                      : GridView.builder(
                          controller: _scrollCtrl,
                          padding: const EdgeInsets.all(2),
                          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            mainAxisSpacing: 2,
                            crossAxisSpacing: 2,
                          ),
                          itemCount: _items.length + (_hasMore ? 1 : 0),
                          itemBuilder: (context, index) {
                            if (index >= _items.length) {
                              return GestureDetector(
                                onTap: _loadAllRemaining,
                                child: Container(
                                  color: IOSTheme.bgElev,
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      _loadingMore
                                          ? const CupertinoActivityIndicator()
                                          : const Icon(CupertinoIcons.arrow_down_circle, color: IOSTheme.accentBlue),
                                      const SizedBox(height: 4),
                                      Text(
                                        IOSTheme.tr('加载全部', 'Load All'),
                                        style: TextStyle(fontSize: 11, color: IOSTheme.textDim),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            }
                            final item = _items[index];
                            final selected = _selectedIds.contains(item.id);
                            return GestureDetector(
                              onTap: _uploading
                                  ? null
                                  : () {
                                      setState(() {
                                        if (selected) {
                                          _selectedIds.remove(item.id);
                                        } else {
                                          _selectedIds.add(item.id);
                                        }
                                      });
                                    },
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  FutureBuilder<Uint8List?>(
                                    future: _getThumb(item),
                                    builder: (context, snap) {
                                      if (snap.hasData && snap.data != null) {
                                        return Image.memory(snap.data!, fit: BoxFit.cover);
                                      }
                                      return Container(color: IOSTheme.bgElev);
                                    },
                                  ),
                                  if (item.type == AssetType.video)
                                    const Positioned(
                                      left: 6,
                                      bottom: 6,
                                      child: Icon(CupertinoIcons.video_camera_solid, color: CupertinoColors.white, size: 18),
                                    ),
                                  Positioned(
                                    top: 6,
                                    right: 6,
                                    child: Container(
                                      width: 24,
                                      height: 24,
                                      decoration: BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: selected ? IOSTheme.accentBlue : CupertinoColors.black.withOpacity(0.35),
                                        border: Border.all(color: CupertinoColors.white, width: 1.5),
                                      ),
                                      child: selected
                                          ? const Icon(CupertinoIcons.check_mark, size: 14, color: CupertinoColors.white)
                                          : null,
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
            ),
          ],
        ),
      ),
    );
  }
}
