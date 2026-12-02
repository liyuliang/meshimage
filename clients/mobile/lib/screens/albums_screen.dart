import 'package:flutter/cupertino.dart';
import '../services/api_client.dart';
import '../services/media_cache.dart';
import '../services/transfer_manager.dart';
import '../theme/ios_theme.dart';
import '../widgets/asset_metadata_sheet.dart';
import '../widgets/cached_media_image.dart';
import 'asset_viewer_screen.dart';
import 'groups_screen.dart';

class _AlbumCategoryDef {
  final String key;
  final String titleZh;
  final String titleEn;
  final IconData icon;
  final Color color;

  const _AlbumCategoryDef({
    required this.key,
    required this.titleZh,
    required this.titleEn,
    required this.icon,
    required this.color,
  });

  String get title => IOSTheme.tr(titleZh, titleEn);
}

class AlbumsScreen extends StatefulWidget {
  final MeshImageApiClient api;
  final int userId;

  const AlbumsScreen({super.key, required this.api, required this.userId});

  @override
  State<AlbumsScreen> createState() => _AlbumsScreenState();
}

class _AlbumsScreenState extends State<AlbumsScreen> {
  static const List<_AlbumCategoryDef> _categories = [
    _AlbumCategoryDef(
      key: 'camera',
      titleZh: '相机',
      titleEn: 'Camera',
      icon: CupertinoIcons.camera_fill,
      color: IOSTheme.accentBlue,
    ),
    _AlbumCategoryDef(
      key: 'video',
      titleZh: '视频',
      titleEn: 'Videos',
      icon: CupertinoIcons.video_camera_solid,
      color: IOSTheme.accentPurple,
    ),
    _AlbumCategoryDef(
      key: 'screenshot',
      titleZh: '截图',
      titleEn: 'Screenshots',
      icon: CupertinoIcons.device_phone_portrait,
      color: IOSTheme.okGreen,
    ),
    _AlbumCategoryDef(
      key: 'people',
      titleZh: '人物',
      titleEn: 'People',
      icon: CupertinoIcons.person_crop_rectangle_fill,
      color: Color(0xFFFF7A59),
    ),
    _AlbumCategoryDef(
      key: 'location',
      titleZh: '地点',
      titleEn: 'Places',
      icon: CupertinoIcons.location_solid,
      color: IOSTheme.archiveAmber,
    ),
    _AlbumCategoryDef(
      key: 'document',
      titleZh: '文档',
      titleEn: 'Documents',
      icon: CupertinoIcons.doc_text_fill,
      color: Color(0xFF38BDF8),
    ),
    _AlbumCategoryDef(
      key: 'idcard',
      titleZh: '卡证',
      titleEn: 'ID Cards',
      icon: CupertinoIcons.creditcard_fill,
      color: Color(0xFFA78BFA),
    ),
    _AlbumCategoryDef(
      key: 'selfie',
      titleZh: '自拍',
      titleEn: 'Selfies',
      icon: CupertinoIcons.person_crop_circle,
      color: Color(0xFFF472B6),
    ),
  ];

  List<MediaAsset> _assets = [];
  bool _loading = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  Future<void> _sync() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await widget.api.syncAlbums(userId: widget.userId);
      if (!mounted) return;
      list.sort((a, b) {
        final cmp = b.displayTime.compareTo(a.displayTime);
        return cmp != 0 ? cmp : b.id.compareTo(a.id);
      });
      setState(() => _assets = list);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<MediaAsset> _assetsForCategory(String key) {
    return _assets.where((a) => a.matchesAlbumCategory(key)).toList();
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      backgroundColor: IOSTheme.bgBase,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: IOSTheme.barBackground,
        border: Border(bottom: BorderSide(color: IOSTheme.border, width: 0.6)),
        leading: Text(
          IOSTheme.tr('相册', 'Albums'),
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
        ),
        trailing: CupertinoButton(
          padding: EdgeInsets.zero,
          minSize: 28,
          onPressed: _loading ? null : _sync,
          child: const Icon(CupertinoIcons.refresh, size: 20),
        ),
      ),
      child: SafeArea(
        child: CustomScrollView(
          physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
          slivers: [
            CupertinoSliverRefreshControl(onRefresh: _sync),
            if (_error != null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
                  child: Text(_error!, style: const TextStyle(color: IOSTheme.dangerRed, fontSize: 12)),
                ),
              ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 10),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                  childAspectRatio: 0.92,
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    final cat = _categories[index];
                    final items = _assetsForCategory(cat.key);
                    final cover = items.isNotEmpty ? items.first : null;
                    return GestureDetector(
                      onTap: () async {
                        await Navigator.of(context).push(
                          CupertinoPageRoute(
                            builder: (_) => _AlbumCategoryDetailScreen(
                              api: widget.api,
                              userId: widget.userId,
                              category: cat,
                              initialAssets: items,
                              onMutated: _sync,
                            ),
                          ),
                        );
                      },
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(16),
                        child: Container(
                          decoration: BoxDecoration(
                            color: IOSTheme.bgPanel,
                            border: Border.all(color: IOSTheme.border, width: 0.8),
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              if (cover != null)
                                CachedMediaImage(
                                  cacheKey: '${widget.api.baseUrl}_asset_${cover.id}_thumb_sm',
                                  url: widget.api.mediaUrl(cover.id, variant: 'thumb_sm'),
                                  headers: widget.api.authHeaders(),
                                  fit: BoxFit.cover,
                                  errorBuilder: (_) => _emptyCover(cat),
                                )
                              else
                                _emptyCover(cat),
                              Positioned(
                                left: 0,
                                right: 0,
                                bottom: 0,
                                child: Container(
                                  padding: const EdgeInsets.fromLTRB(12, 22, 12, 10),
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: [
                                        CupertinoColors.black.withOpacity(0.0),
                                        CupertinoColors.black.withOpacity(0.72),
                                      ],
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(cat.icon, size: 15, color: cat.color),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          cat.title,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w700,
                                            color: CupertinoColors.white,
                                          ),
                                        ),
                                      ),
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                        decoration: BoxDecoration(
                                          color: CupertinoColors.white.withOpacity(0.22),
                                          borderRadius: BorderRadius.circular(999),
                                        ),
                                        child: Text(
                                          '${items.length}',
                                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: CupertinoColors.white),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                  childCount: _categories.length,
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 4, 14, 28),
                child: GestureDetector(
                  onTap: () {
                    Navigator.of(context).push(
                      CupertinoPageRoute(
                        builder: (_) => GroupsScreen(api: widget.api, userId: widget.userId),
                      ),
                    );
                  },
                  child: IOSTheme.card(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
                    child: Row(
                      children: [
                        Container(
                          width: 38,
                          height: 38,
                          decoration: BoxDecoration(
                            color: IOSTheme.accentBlue.withOpacity(0.14),
                            borderRadius: BorderRadius.circular(11),
                          ),
                          child: const Icon(CupertinoIcons.person_2_fill, size: 19, color: IOSTheme.accentBlue),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                IOSTheme.tr('共享相册群组', 'Shared Albums'),
                                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: IOSTheme.textPrimary),
                              ),
                              Text(
                                IOSTheme.tr('家庭/团队零拷贝共享相册', 'Family & group zero-copy sharing'),
                                style: TextStyle(fontSize: 11, color: IOSTheme.textFaint),
                              ),
                            ],
                          ),
                        ),
                        const CupertinoListTileChevron(),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _emptyCover(_AlbumCategoryDef cat) {
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            cat.color.withOpacity(0.22),
            IOSTheme.bgElev,
          ],
        ),
      ),
      child: Center(
        child: Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(
            color: cat.color.withOpacity(0.18),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Icon(cat.icon, size: 24, color: cat.color),
        ),
      ),
    );
  }
}

class _AlbumCategoryDetailScreen extends StatefulWidget {
  final MeshImageApiClient api;
  final int userId;
  final _AlbumCategoryDef category;
  final List<MediaAsset> initialAssets;
  final Future<void> Function() onMutated;

  const _AlbumCategoryDetailScreen({
    required this.api,
    required this.userId,
    required this.category,
    required this.initialAssets,
    required this.onMutated,
  });

  @override
  State<_AlbumCategoryDetailScreen> createState() => _AlbumCategoryDetailScreenState();
}

class _AlbumCategoryDetailScreenState extends State<_AlbumCategoryDetailScreen> {
  late List<MediaAsset> _items;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _items = List<MediaAsset>.from(widget.initialAssets);
  }

  Future<void> _refresh() async {
    setState(() => _loading = true);
    try {
      final all = await widget.api.syncAlbums(userId: widget.userId);
      all.sort((a, b) {
        final cmp = b.displayTime.compareTo(a.displayTime);
        return cmp != 0 ? cmp : b.id.compareTo(a.id);
      });
      if (!mounted) return;
      setState(() {
        _items = all.where((a) => a.matchesAlbumCategory(widget.category.key)).toList();
      });
      await widget.onMutated();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _deleteOne(MediaAsset asset) async {
    final confirmed = await showCupertinoDialog<bool>(
      context: context,
      builder: (dlgCtx) => CupertinoAlertDialog(
        title: Text(IOSTheme.tr('确认删除', 'Delete')),
        content: Text(asset.originalFilename),
        actions: [
          CupertinoDialogAction(
            child: Text(IOSTheme.tr('取消', 'Cancel')),
            onPressed: () => Navigator.of(dlgCtx).pop(false),
          ),
          CupertinoDialogAction(
            isDestructiveAction: true,
            child: Text(IOSTheme.tr('删除', 'Delete')),
            onPressed: () => Navigator.of(dlgCtx).pop(true),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await widget.api.deleteAssets(actorId: widget.userId, assetIds: [asset.id]);
    await MediaCacheService.instance.clearCache();
    await _refresh();
  }

  void _showTileMenu(MediaAsset asset) {
    showCupertinoModalPopup(
      context: context,
      builder: (sheetCtx) => CupertinoActionSheet(
        title: Text(asset.originalFilename),
        actions: [
          CupertinoActionSheetAction(
            onPressed: () {
              Navigator.of(sheetCtx).pop();
              TransferManager.instance.enqueueDownload(api: widget.api, asset: asset);
            },
            child: Text(IOSTheme.tr('下载原图', 'Download')),
          ),
          CupertinoActionSheetAction(
            onPressed: () {
              Navigator.of(sheetCtx).pop();
              showAssetMetadataSheet(context, asset);
            },
            child: Text(IOSTheme.tr('详情', 'Info')),
          ),
          CupertinoActionSheetAction(
            isDestructiveAction: true,
            onPressed: () {
              Navigator.of(sheetCtx).pop();
              _deleteOne(asset);
            },
            child: Text(IOSTheme.tr('删除', 'Delete')),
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
    final isLocationCategory = widget.category.key == 'location';
    final locationGroups = <String, List<MediaAsset>>{};
    if (isLocationCategory) {
      for (final a in _items) {
        final locKey = a.displayLocation.isNotEmpty ? a.displayLocation : IOSTheme.tr('未标记坐标', 'Unspecified Place');
        locationGroups.putIfAbsent(locKey, () => []).add(a);
      }
    }

    return CupertinoPageScaffold(
      backgroundColor: IOSTheme.bgBase,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: IOSTheme.barBackground,
        border: Border(bottom: BorderSide(color: IOSTheme.border, width: 0.6)),
        middle: Text('${widget.category.title} (${_items.length})', style: TextStyle(color: IOSTheme.textPrimary)),
        trailing: CupertinoButton(
          padding: EdgeInsets.zero,
          minSize: 28,
          onPressed: _loading ? null : _refresh,
          child: const Icon(CupertinoIcons.refresh, size: 20),
        ),
      ),
      child: SafeArea(
        child: _items.isEmpty
            ? Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(widget.category.icon, size: 40, color: widget.category.color),
                    const SizedBox(height: 10),
                    Text(
                      IOSTheme.tr('${widget.category.title}相册暂无内容', 'No items in ${widget.category.title}'),
                      style: TextStyle(color: IOSTheme.textDim, fontSize: 14),
                    ),
                  ],
                ),
              )
            : CustomScrollView(
                physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                slivers: [
                  CupertinoSliverRefreshControl(onRefresh: _refresh),
                  if (isLocationCategory)
                    for (final entry in locationGroups.entries) ...[
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
                          child: Row(
                            children: [
                              const Icon(CupertinoIcons.location_solid, size: 14, color: IOSTheme.archiveAmber),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  entry.key,
                                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
                                ),
                              ),
                              Text('${entry.value.length}', style: TextStyle(fontSize: 12, color: IOSTheme.textFaint)),
                            ],
                          ),
                        ),
                      ),
                      _buildGridSliver(entry.value),
                    ]
                  else
                    _buildGridSliver(_items),
                  const SliverPadding(padding: EdgeInsets.only(bottom: 24)),
                ],
              ),
      ),
    );
  }

  Widget _buildGridSliver(List<MediaAsset> items) {
    return SliverPadding(
      padding: const EdgeInsets.all(4),
      sliver: SliverGrid(
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          mainAxisSpacing: 2.5,
          crossAxisSpacing: 2.5,
        ),
        delegate: SliverChildBuilderDelegate(
          (context, index) {
            final asset = items[index];
            return GestureDetector(
              onLongPress: () => _showTileMenu(asset),
              onTap: () async {
                final changed = await Navigator.of(context).push<bool>(
                  CupertinoPageRoute(
                    builder: (_) => AssetViewerScreen(
                      api: widget.api,
                      userId: widget.userId,
                      asset: asset,
                    ),
                  ),
                );
                if (changed == true) _refresh();
              },
              child: ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: CachedMediaImage(
                  cacheKey: '${widget.api.baseUrl}_asset_${asset.id}_thumb_sm',
                  url: widget.api.mediaUrl(asset.id, variant: 'thumb_sm'),
                  headers: widget.api.authHeaders(),
                  fit: BoxFit.cover,
                  errorBuilder: (_) => Container(
                    color: IOSTheme.bgElev,
                    child: Icon(
                      asset.mediaType.toLowerCase() == 'video'
                          ? CupertinoIcons.play_circle_fill
                          : CupertinoIcons.photo,
                      color: IOSTheme.textFaint,
                    ),
                  ),
                ),
              ),
            );
          },
          childCount: items.length,
        ),
      ),
    );
  }
}
