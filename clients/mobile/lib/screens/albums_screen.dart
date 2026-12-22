import 'package:flutter/cupertino.dart';
import '../services/api_client.dart';
import '../services/media_cache.dart';
import '../services/transfer_manager.dart';
import '../services/video_thumb_service.dart';
import '../theme/ios_theme.dart';
import '../widgets/asset_metadata_sheet.dart';
import '../widgets/cached_media_image.dart';
import '../widgets/fast_draggable_scrollbar.dart';
import '../widgets/sync_error_view.dart';
import 'asset_viewer_screen.dart';
import 'city_footprints_screen.dart';
import 'groups_screen.dart';
import 'private_album_screen.dart';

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
  // iOS 18 Featured Collections (2x2 large cards)
  static const List<_AlbumCategoryDef> _collectionCards = [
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
  ];

  // iOS 18 Media Types & Utilities rows
  static const List<_AlbumCategoryDef> _utilityCategories = [
    _AlbumCategoryDef(
      key: 'screenshot',
      titleZh: '截图',
      titleEn: 'Screenshots',
      icon: CupertinoIcons.device_phone_portrait,
      color: IOSTheme.okGreen,
    ),
    _AlbumCategoryDef(
      key: 'selfie',
      titleZh: '自拍',
      titleEn: 'Selfies',
      icon: CupertinoIcons.person_crop_circle,
      color: Color(0xFFF472B6),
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
  ];

  List<MediaAsset> _assets = [];
  bool _loading = false;
  int _refreshRevision = 0;
  Object? _error;
  bool _privateHasPin = false;
  int _privateCount = 0;

  @override
  void initState() {
    super.initState();
    MeshImageApiClient.albumsChangeRevision.addListener(_onAlbumsChanged);
    _sync();
  }

  @override
  void dispose() {
    MeshImageApiClient.albumsChangeRevision.removeListener(_onAlbumsChanged);
    super.dispose();
  }

  void _onAlbumsChanged() {
    if (mounted) _sync();
  }

  Future<void> _sync() async {
    if (_assets.isEmpty) {
      final cached = await widget.api.getCachedAlbums(widget.userId);
      if (cached.isNotEmpty && mounted) {
        cached.sort((a, b) {
          final cmp = b.displayTime.compareTo(a.displayTime);
          return cmp != 0 ? cmp : b.id.compareTo(a.id);
        });
        setState(() {
          _assets = cached;
          _loading = false;
          _error = null;
        });
      } else if (mounted) {
        setState(() {
          _loading = true;
          _error = null;
        });
      }
    } else {
      setState(() => _error = null);
    }
    try {
      final list = await widget.api.syncAlbums(userId: widget.userId);
      if (!mounted) return;
      list.sort((a, b) {
        final cmp = b.displayTime.compareTo(a.displayTime);
        return cmp != 0 ? cmp : b.id.compareTo(a.id);
      });
      setState(() {
        _assets = list;
        _refreshRevision++;
      });
      try {
        final priv = await widget.api.getPrivateAlbumStatus();
        if (mounted) {
          setState(() {
            _privateHasPin = priv.hasPin;
            _privateCount = priv.count;
          });
        }
      } catch (_) {}
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<MediaAsset> _assetsForCategory(String key) {
    return _assets.where((a) => a.matchesAlbumCategory(key)).toList();
  }

  void _openCategory(_AlbumCategoryDef cat) {
    Navigator.of(context).push(
      CupertinoPageRoute(
        builder: (_) => _AlbumCategoryDetailScreen(
          api: widget.api,
          userId: widget.userId,
          category: cat,
          initialAssets: _assetsForCategory(cat.key),
          onMutated: _sync,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      backgroundColor: IOSTheme.bgBase,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: IOSTheme.barBackground,
        border: Border(bottom: BorderSide(color: IOSTheme.border, width: 0.5)),
        leading: Text(
          IOSTheme.tr('相册', 'Collections'),
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, letterSpacing: -0.3, color: IOSTheme.textPrimary),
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
            if (_error != null && _assets.isNotEmpty)
              SliverToBoxAdapter(
                child: SyncErrorBanner(
                  error: _error!,
                  onRetry: _sync,
                  onRelogin: widget.api.onUnauthorized,
                ),
              )
            else if (_error != null && _assets.isEmpty && !_loading)
              SliverToBoxAdapter(
                child: SyncErrorStateCard(
                  error: _error!,
                  onRetry: _sync,
                  onRelogin: widget.api.onUnauthorized,
                ),
              ),

            // 1. iOS 18 Featured Collections Header
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                child: Text(
                  IOSTheme.tr('精选', 'Featured'),
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  mainAxisSpacing: 12,
                  crossAxisSpacing: 12,
                  childAspectRatio: 0.94,
                ),
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    final cat = _collectionCards[index];
                    final items = _assetsForCategory(cat.key);
                    final cover = items.isNotEmpty ? items.first : null;
                    return GestureDetector(
                      onTap: () => _openCategory(cat),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(18),
                        child: Container(
                          decoration: BoxDecoration(
                            color: IOSTheme.bgPanel,
                            borderRadius: BorderRadius.circular(18),
                          ),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              if (cover != null)
                                CachedMediaImage(
                                  cacheKey: cover.thumbCacheKey(widget.api.baseUrl, variant: 'thumb_md'),
                                  url: widget.api.mediaUrl(cover.id, variant: 'thumb_md'),
                                  headers: widget.api.authHeaders(),
                                  fit: BoxFit.cover,
                                  refreshRevision: _refreshRevision,
                                  customLoader: (cover.mediaType.toLowerCase() == 'video' && cover.thumbSmHash.isEmpty && cover.thumbMdHash.isEmpty)
                                      ? () => VideoThumbnailService.instance.getOrExtract(
                                            api: widget.api,
                                            userId: widget.userId,
                                            asset: cover,
                                          )
                                      : null,
                                  errorBuilder: (_) => _emptyCover(cat),
                                )
                              else
                                _emptyCover(cat),
                              Positioned(
                                left: 0,
                                right: 0,
                                bottom: 0,
                                child: Container(
                                  padding: const EdgeInsets.fromLTRB(12, 28, 12, 12),
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      begin: Alignment.topCenter,
                                      end: Alignment.bottomCenter,
                                      colors: [
                                        CupertinoColors.black.withOpacity(0.0),
                                        CupertinoColors.black.withOpacity(0.76),
                                      ],
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(cat.icon, size: 16, color: cat.color),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          cat.title,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: CupertinoColors.white),
                                        ),
                                      ),
                                      Text(
                                        '${items.length}',
                                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: CupertinoColors.white.withOpacity(0.85)),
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
                  childCount: _collectionCards.length,
                ),
              ),
            ),

            // 2. iOS 18 Media Types & Utilities List
            SliverToBoxAdapter(
              child: CupertinoListSection.insetGrouped(
                backgroundColor: IOSTheme.bgBase,
                header: Text(IOSTheme.tr('分类', 'Types'), style: TextStyle(color: IOSTheme.textDim, fontWeight: FontWeight.w600)),
                children: [
                  for (final cat in _utilityCategories)
                    CupertinoListTile(
                      backgroundColor: IOSTheme.bgPanel,
                      leading: Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(
                          color: cat.color.withOpacity(0.15),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Icon(cat.icon, size: 16, color: cat.color),
                      ),
                      title: Text(cat.title, style: TextStyle(color: IOSTheme.textPrimary, fontWeight: FontWeight.w500)),
                      additionalInfo: Text('${_assetsForCategory(cat.key).length}', style: TextStyle(color: IOSTheme.textFaint)),
                      trailing: const CupertinoListTileChevron(),
                      onTap: () => _openCategory(cat),
                    ),
                  CupertinoListTile(
                    backgroundColor: IOSTheme.bgPanel,
                    leading: Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: const Color(0xFF6366F1).withOpacity(0.15),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Icon(CupertinoIcons.lock_shield_fill, size: 16, color: Color(0xFF6366F1)),
                    ),
                    title: Text(IOSTheme.tr('私密相册', 'Private Album'), style: TextStyle(color: IOSTheme.textPrimary, fontWeight: FontWeight.w500)),
                    additionalInfo: Text(
                      _privateHasPin ? '$_privateCount' : IOSTheme.tr('未设密码', 'Locked'),
                      style: TextStyle(color: IOSTheme.textFaint),
                    ),
                    trailing: const CupertinoListTileChevron(),
                    onTap: () => PrivateAlbumHelper.openPrivateAlbum(context, widget.api, widget.userId, _sync),
                  ),
                ],
              ),
            ),

            // 3. Shared Albums & Duplicates Cleanup
            SliverToBoxAdapter(
              child: CupertinoListSection.insetGrouped(
                backgroundColor: IOSTheme.bgBase,
                header: Text(IOSTheme.tr('更多', 'More'), style: TextStyle(color: IOSTheme.textDim, fontWeight: FontWeight.w600)),
                children: [
                  CupertinoListTile(
                    backgroundColor: IOSTheme.bgPanel,
                    leading: Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: IOSTheme.accentBlue.withOpacity(0.15),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Icon(CupertinoIcons.person_2_fill, size: 16, color: IOSTheme.accentBlue),
                    ),
                    title: Text(IOSTheme.tr('共享群组', 'Shared'), style: TextStyle(color: IOSTheme.textPrimary, fontWeight: FontWeight.w500)),
                    trailing: const CupertinoListTileChevron(),
                    onTap: () {
                      Navigator.of(context).push(
                        CupertinoPageRoute(builder: (_) => GroupsScreen(api: widget.api, userId: widget.userId)),
                      );
                    },
                  ),
                  CupertinoListTile(
                    backgroundColor: IOSTheme.bgPanel,
                    leading: Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: IOSTheme.accentPurple.withOpacity(0.15),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Icon(CupertinoIcons.sparkles, size: 16, color: IOSTheme.accentPurple),
                    ),
                    title: Text(IOSTheme.tr('相似清理', 'Duplicates'), style: TextStyle(color: IOSTheme.textPrimary, fontWeight: FontWeight.w500)),
                    trailing: const CupertinoListTileChevron(),
                    onTap: () {
                      Navigator.of(context).push(
                        CupertinoPageRoute(
                          builder: (_) => _SimilarGroupsScreen(api: widget.api, userId: widget.userId, onCleaned: _sync),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
            const SliverPadding(padding: EdgeInsets.only(bottom: 32)),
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
          colors: [cat.color.withOpacity(0.24), IOSTheme.bgElev],
        ),
      ),
      child: Center(
        child: Container(
          width: 48,
          height: 48,
          decoration: BoxDecoration(color: cat.color.withOpacity(0.18), borderRadius: BorderRadius.circular(14)),
          child: Icon(cat.icon, size: 24, color: cat.color),
        ),
      ),
    );
  }
}

class _SimilarGroupsScreen extends StatefulWidget {
  final MeshImageApiClient api;
  final int userId;
  final Future<void> Function() onCleaned;

  const _SimilarGroupsScreen({required this.api, required this.userId, required this.onCleaned});

  @override
  State<_SimilarGroupsScreen> createState() => _SimilarGroupsScreenState();
}

class _SimilarGroupsScreenState extends State<_SimilarGroupsScreen> {
  List<SimilarGroup> _groups = [];
  bool _loading = true;
  bool _selectMode = false;
  final Set<int> _selectedKeepIds = {};
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final g = await widget.api.getSimilarGroups(userId: widget.userId);
      if (mounted) {
        setState(() {
          _groups = g;
          _selectedKeepIds.clear();
        });
      }
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _toggleSelectAll() {
    final allSelected = _groups.isNotEmpty && _groups.every((g) => _selectedKeepIds.contains(g.recommendedKeepId));
    setState(() {
      if (allSelected) {
        _selectedKeepIds.clear();
      } else {
        _selectedKeepIds.addAll(_groups.map((g) => g.recommendedKeepId));
      }
    });
  }

  Future<void> _cleanGroup(SimilarGroup g) async {
    final toDelete = g.assets.where((a) => a.id != g.recommendedKeepId).map((a) => a.id).toList();
    if (toDelete.isEmpty) return;
    await widget.api.deleteAssets(actorId: widget.userId, assetIds: toDelete);
    await MediaCacheService.instance.clearCache();
    await _load();
    await widget.onCleaned();
  }

  Future<void> _cleanSelectedGroups() async {
    final toDelete = <int>[];
    for (final g in _groups) {
      if (_selectedKeepIds.contains(g.recommendedKeepId)) {
        toDelete.addAll(g.assets.where((a) => a.id != g.recommendedKeepId).map((a) => a.id));
      }
    }
    if (toDelete.isEmpty) return;
    await widget.api.deleteAssets(actorId: widget.userId, assetIds: toDelete);
    await MediaCacheService.instance.clearCache();
    if (mounted) setState(() => _selectMode = false);
    await _load();
    await widget.onCleaned();
  }

  @override
  Widget build(BuildContext context) {
    final allSelected = _groups.isNotEmpty && _groups.every((g) => _selectedKeepIds.contains(g.recommendedKeepId));
    return CupertinoPageScaffold(
      backgroundColor: IOSTheme.bgBase,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: IOSTheme.barBackground,
        middle: Text(IOSTheme.tr('相似清理', 'Duplicates'), style: TextStyle(color: IOSTheme.textPrimary)),
        trailing: _groups.isEmpty
            ? null
            : CupertinoButton(
                padding: EdgeInsets.zero,
                minSize: 28,
                onPressed: () {
                  setState(() {
                    _selectMode = !_selectMode;
                    _selectedKeepIds.clear();
                  });
                },
                child: Text(
                  _selectMode ? IOSTheme.tr('完成', 'Done') : IOSTheme.tr('选择', 'Select'),
                  style: const TextStyle(color: IOSTheme.accentBlue, fontSize: 14, fontWeight: FontWeight.w600),
                ),
              ),
      ),
      child: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: _loading
                  ? const Center(child: CupertinoActivityIndicator())
                  : _error != null
                      ? SyncErrorStateCard(
                          error: _error!,
                          onRetry: _load,
                          onRelogin: widget.api.onUnauthorized,
                        )
                      : _groups.isEmpty
                          ? Center(
                              child: Text(
                                IOSTheme.tr('暂无相似照片', 'No duplicates'),
                                style: TextStyle(color: IOSTheme.textDim, fontSize: 14),
                              ),
                            )
                          : ListView.separated(
                              padding: const EdgeInsets.all(14),
                              itemCount: _groups.length,
                              separatorBuilder: (_, __) => const SizedBox(height: 12),
                              itemBuilder: (context, idx) {
                                final g = _groups[idx];
                                final isSel = _selectedKeepIds.contains(g.recommendedKeepId);
                                return GestureDetector(
                                  onTap: _selectMode
                                      ? () => setState(() {
                                            if (isSel) {
                                              _selectedKeepIds.remove(g.recommendedKeepId);
                                            } else {
                                              _selectedKeepIds.add(g.recommendedKeepId);
                                            }
                                          })
                                      : null,
                                  child: IOSTheme.card(
                                    padding: const EdgeInsets.all(12),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.stretch,
                                      children: [
                                        Row(
                                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                          children: [
                                            Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                if (_selectMode)
                                                  Container(
                                                    width: 20,
                                                    height: 20,
                                                    margin: const EdgeInsets.only(right: 8),
                                                    decoration: BoxDecoration(
                                                      shape: BoxShape.circle,
                                                      color: isSel ? IOSTheme.accentBlue : CupertinoColors.transparent,
                                                      border: Border.all(
                                                        color: isSel ? IOSTheme.accentBlue : IOSTheme.borderStrong,
                                                        width: 1.5,
                                                      ),
                                                    ),
                                                    child: isSel
                                                        ? const Icon(CupertinoIcons.check_mark, size: 12, color: CupertinoColors.white)
                                                        : null,
                                                  ),
                                                Text(
                                                  '${IOSTheme.tr('相似组', 'Group')} #${idx + 1} (${g.assets.length})',
                                                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
                                                ),
                                              ],
                                            ),
                                            if (!_selectMode)
                                              CupertinoButton(
                                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                                minSize: 26,
                                                color: IOSTheme.dangerRed,
                                                onPressed: () => _cleanGroup(g),
                                                child: Text(IOSTheme.tr('留最佳', 'Keep Best'), style: const TextStyle(fontSize: 12, color: CupertinoColors.white)),
                                              ),
                                          ],
                                        ),
                                        const SizedBox(height: 10),
                                        SizedBox(
                                          height: 92,
                                          child: ListView.separated(
                                            scrollDirection: Axis.horizontal,
                                            itemCount: g.assets.length,
                                            separatorBuilder: (_, __) => const SizedBox(width: 6),
                                            itemBuilder: (_, i) {
                                              final a = g.assets[i];
                                              final best = a.id == g.recommendedKeepId;
                                              return Stack(
                                                children: [
                                                  ClipRRect(
                                                    borderRadius: BorderRadius.circular(8),
                                                    child: SizedBox(
                                                      width: 92,
                                                      height: 92,
                                                      child: CachedMediaImage(
                                                        cacheKey: a.thumbCacheKey(widget.api.baseUrl, variant: 'thumb_sm'),
                                                        url: widget.api.mediaUrl(a.id, variant: 'thumb_sm'),
                                                        headers: widget.api.authHeaders(),
                                                        fit: BoxFit.cover,
                                                        customLoader: (a.mediaType.toLowerCase() == 'video' && a.thumbSmHash.isEmpty)
                                                            ? () => VideoThumbnailService.instance.getOrExtract(
                                                                  api: widget.api,
                                                                  userId: widget.userId,
                                                                  asset: a,
                                                                )
                                                            : null,
                                                      ),
                                                    ),
                                                  ),
                                                  if (best)
                                                    Positioned(
                                                      left: 4,
                                                      bottom: 4,
                                                      child: Container(
                                                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                                                        decoration: BoxDecoration(color: IOSTheme.okGreen, borderRadius: BorderRadius.circular(6)),
                                                        child: Text(IOSTheme.tr('保留', 'Best'), style: const TextStyle(fontSize: 10, color: CupertinoColors.white, fontWeight: FontWeight.w700)),
                                                      ),
                                                    ),
                                                ],
                                              );
                                            },
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
            ),
            if (_selectMode)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  color: IOSTheme.barBackground,
                  border: Border(top: BorderSide(color: IOSTheme.border, width: 0.6)),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          minSize: 30,
                          color: IOSTheme.bgElev,
                          borderRadius: BorderRadius.circular(16),
                          onPressed: _toggleSelectAll,
                          child: Text(
                            allSelected ? IOSTheme.tr('取消全选', 'Deselect All') : IOSTheme.tr('全选', 'Select All'),
                            style: const TextStyle(color: IOSTheme.accentBlue, fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          IOSTheme.tr('已选 ${_selectedKeepIds.length} 组', '${_selectedKeepIds.length} groups'),
                          style: TextStyle(color: IOSTheme.textDim, fontSize: 12),
                        ),
                      ],
                    ),
                    CupertinoButton(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      minSize: 30,
                      color: IOSTheme.dangerRed,
                      borderRadius: BorderRadius.circular(16),
                      onPressed: _selectedKeepIds.isEmpty ? null : _cleanSelectedGroups,
                      child: Text(
                        IOSTheme.tr('清理所选 (${_selectedKeepIds.length})', 'Clean Selected'),
                        style: const TextStyle(color: CupertinoColors.white, fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ),
          ],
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
  final String? locationGroup;

  const _AlbumCategoryDetailScreen({
    required this.api,
    required this.userId,
    required this.category,
    required this.initialAssets,
    required this.onMutated,
    this.locationGroup,
  });

  @override
  State<_AlbumCategoryDetailScreen> createState() => _AlbumCategoryDetailScreenState();
}

class _AlbumCategoryDetailScreenState extends State<_AlbumCategoryDetailScreen> {
  late List<MediaAsset> _items;
  bool _loading = false;
  int _refreshRevision = 0;
  Object? _error;
  bool _selectMode = false;
  final Set<int> _selectedIds = {};
  final ScrollController _scrollCtrl = ScrollController();

  @override
  void initState() {
    super.initState();
    _items = List<MediaAsset>.from(widget.initialAssets);
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  static String _cityGroupName(MediaAsset a) {
    final locText = a.displayLocation.trim();
    final rawLoc = locText.replaceAll(RegExp(r'\s*\([^)]*\)$'), '').trim();
    if (rawLoc.isNotEmpty && !rawLoc.contains('°')) {
      final parts = rawLoc
          .split(RegExp(r'[\s·/,]+'))
          .map((s) => s.trim())
          .where((s) => s.isNotEmpty)
          .toList();
      if (parts.isNotEmpty) return parts.last;
      return rawLoc;
    }
    if (a.hasCoordinates) {
      return IOSTheme.tr('其他地点', 'Other Places');
    }
    return IOSTheme.tr('未知地点', 'Unknown');
  }

  static bool _cityMatches(String aCity, String targetCity) {
    if (aCity == targetCity) return true;
    final normA = aCity.replaceAll('市', '').trim();
    final normB = targetCity.replaceAll('市', '').trim();
    return normA.isNotEmpty && normA == normB;
  }

  List<MediaAsset> _filterForScreen(List<MediaAsset> all) {
    final matched = all.where((a) => a.matchesAlbumCategory(widget.category.key));
    if (widget.locationGroup != null) {
      return matched.where((a) => _cityMatches(_cityGroupName(a), widget.locationGroup!)).toList();
    }
    return matched.toList();
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final all = await widget.api.syncAlbums(userId: widget.userId);
      all.sort((a, b) {
        final cmp = b.displayTime.compareTo(a.displayTime);
        return cmp != 0 ? cmp : b.id.compareTo(a.id);
      });
      if (!mounted) return;
      setState(() {
        _items = _filterForScreen(all);
        _refreshRevision++;
      });
      await widget.onMutated();
    } catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _toggleSelectAll() {
    final allSel = _items.isNotEmpty && _items.every((a) => _selectedIds.contains(a.id));
    setState(() {
      if (allSel) {
        _selectedIds.clear();
      } else {
        _selectedIds.addAll(_items.map((a) => a.id));
      }
    });
  }

  void _toggleGroup(List<MediaAsset> group) {
    final ids = group.map((e) => e.id).toList();
    final allIn = ids.isNotEmpty && ids.every(_selectedIds.contains);
    setState(() {
      if (allIn) {
        _selectedIds.removeAll(ids);
      } else {
        _selectedIds.addAll(ids);
      }
    });
  }

  String _dateLabel(MediaAsset a) {
    final dt = a.displayTime;
    if (dt.millisecondsSinceEpoch == 0) return IOSTheme.tr('更早', 'Earlier');
    return IOSTheme.tr('${dt.year}年${dt.month}月${dt.day}日', '${dt.year}-${dt.month}-${dt.day}');
  }

  Future<void> _deleteAssets(List<int> ids) async {
    if (ids.isEmpty) return;
    final confirmed = await showCupertinoDialog<bool>(
      context: context,
      builder: (dlgCtx) => CupertinoAlertDialog(
        title: Text(IOSTheme.tr('删除 ${ids.length} 项?', 'Delete ${ids.length}?')),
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
    await widget.api.deleteAssets(actorId: widget.userId, assetIds: ids);
    await MediaCacheService.instance.clearCache();
    if (mounted) {
      setState(() {
        _selectedIds.clear();
        _selectMode = false;
      });
    }
    await _refresh();
  }

  Future<void> _deleteOne(MediaAsset asset) => _deleteAssets([asset.id]);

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
            child: Text(IOSTheme.tr('下载', 'Download')),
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
    final isLocationHub = widget.category.key == 'location' && widget.locationGroup == null;
    final groups = <String, List<MediaAsset>>{};
    for (final a in _items) {
      final key = isLocationHub ? _cityGroupName(a) : _dateLabel(a);
      groups.putIfAbsent(key, () => []).add(a);
    }
    final locationEntries = groups.entries.toList()
      ..sort((a, b) {
        final unknownLabel = IOSTheme.tr('未知地点', 'Unknown');
        if (a.key == unknownLabel && b.key != unknownLabel) return 1;
        if (b.key == unknownLabel && a.key != unknownLabel) return -1;
        return b.value.length.compareTo(a.value.length);
      });
    final orderedAll = [for (final g in groups.values) ...g];
    final allSel = _items.isNotEmpty && _items.every((a) => _selectedIds.contains(a.id));
    final navTitle = widget.locationGroup != null
        ? '${widget.locationGroup} (${_items.length})'
        : isLocationHub
            ? '${widget.category.title} (${locationEntries.length})'
            : '${widget.category.title} (${_items.length})';

    return CupertinoPageScaffold(
      backgroundColor: IOSTheme.bgBase,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: IOSTheme.barBackground,
        border: Border(bottom: BorderSide(color: IOSTheme.border, width: 0.6)),
        middle: Text(navTitle, style: TextStyle(color: IOSTheme.textPrimary)),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_items.isNotEmpty && !isLocationHub)
              CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                minSize: 28,
                onPressed: () {
                  setState(() {
                    _selectMode = !_selectMode;
                    _selectedIds.clear();
                  });
                },
                child: Text(
                  _selectMode ? IOSTheme.tr('完成', 'Done') : IOSTheme.tr('选择', 'Select'),
                  style: const TextStyle(fontSize: 14, color: IOSTheme.accentBlue, fontWeight: FontWeight.w600),
                ),
              ),
            CupertinoButton(
              padding: EdgeInsets.zero,
              minSize: 28,
              onPressed: _loading ? null : _refresh,
              child: const Icon(CupertinoIcons.refresh, size: 20),
            ),
          ],
        ),
      ),
      child: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: _items.isEmpty && _error != null && !_loading
                  ? SyncErrorStateCard(
                      error: _error!,
                      onRetry: _refresh,
                      onRelogin: widget.api.onUnauthorized,
                    )
                  : _items.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(widget.category.icon, size: 40, color: widget.category.color),
                          const SizedBox(height: 10),
                          Text(
                            IOSTheme.tr('暂无内容', 'Empty'),
                            style: TextStyle(color: IOSTheme.textDim, fontSize: 14),
                          ),
                        ],
                      ),
                    )
                  : FastDraggableScrollbar(
                      controller: _scrollCtrl,
                      labelBuilder: (frac) {
                        if (_items.isEmpty) return '';
                        final idx = (frac * (_items.length - 1)).round().clamp(0, _items.length - 1);
                        final dt = _items[idx].displayTime;
                        return '${dt.year}-${dt.month.toString().padLeft(2, '0')}';
                      },
                      child: CustomScrollView(
                        controller: _scrollCtrl,
                        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                      slivers: [
                        CupertinoSliverRefreshControl(onRefresh: _refresh),
                        if (_error != null)
                          SliverToBoxAdapter(
                            child: SyncErrorBanner(
                              error: _error!,
                              onRetry: _refresh,
                              onRelogin: widget.api.onUnauthorized,
                            ),
                          ),
                        if (isLocationHub) ...[
                          SliverToBoxAdapter(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(14, 12, 14, 2),
                              child: GestureDetector(
                                onTap: () {
                                  Navigator.of(context).push(
                                    CupertinoPageRoute(
                                      builder: (_) => CityFootprintsScreen(
                                        api: widget.api,
                                        userId: widget.userId,
                                        onOpenCity: (cityName) {
                                          final cityAssets = _items
                                              .where((a) => _cityMatches(_cityGroupName(a), cityName))
                                              .toList();
                                          Navigator.of(context).push(
                                            CupertinoPageRoute(
                                              builder: (_) => _AlbumCategoryDetailScreen(
                                                api: widget.api,
                                                userId: widget.userId,
                                                category: widget.category,
                                                initialAssets: cityAssets,
                                                onMutated: widget.onMutated,
                                                locationGroup: cityName,
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                    ),
                                  );
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                                  decoration: BoxDecoration(
                                    gradient: const LinearGradient(
                                      colors: [Color(0xFF1D4ED8), Color(0xFF3B82F6)],
                                    ),
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                  child: Row(
                                    children: [
                                      const Icon(CupertinoIcons.map_fill, color: CupertinoColors.white, size: 22),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              IOSTheme.tr('城市足迹', 'City Footprints'),
                                              style: const TextStyle(color: CupertinoColors.white, fontSize: 15, fontWeight: FontWeight.w700),
                                            ),
                                            Text(
                                              IOSTheme.tr('查看点亮城市与分布', 'Map & percentage'),
                                              style: const TextStyle(color: Color(0xDDFFFFFF), fontSize: 11),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const Icon(CupertinoIcons.chevron_right, color: CupertinoColors.white, size: 16),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                          SliverPadding(
                            padding: const EdgeInsets.all(14),
                            sliver: SliverGrid(
                              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 2,
                                mainAxisSpacing: 12,
                                crossAxisSpacing: 12,
                                childAspectRatio: 0.86,
                              ),
                              delegate: SliverChildBuilderDelegate(
                                (ctx, idx) {
                                  final entry = locationEntries[idx];
                                  final cover = entry.value.first;
                                  return GestureDetector(
                                    onTap: () {
                                      Navigator.of(context).push(
                                        CupertinoPageRoute(
                                          builder: (_) => _AlbumCategoryDetailScreen(
                                            api: widget.api,
                                            userId: widget.userId,
                                            category: widget.category,
                                            initialAssets: entry.value,
                                            onMutated: widget.onMutated,
                                            locationGroup: entry.key,
                                          ),
                                        ),
                                      );
                                    },
                                    child: Container(
                                      decoration: BoxDecoration(
                                        color: IOSTheme.bgPanel,
                                        borderRadius: BorderRadius.circular(14),
                                        border: Border.all(color: IOSTheme.border, width: 0.7),
                                      ),
                                      clipBehavior: Clip.antiAlias,
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.stretch,
                                        children: [
                                          Expanded(
                                            child: Stack(
                                              fit: StackFit.expand,
                                              children: [
                                                CachedMediaImage(
                                                  cacheKey: cover.thumbCacheKey(widget.api.baseUrl, variant: 'thumb_md'),
                                                  url: widget.api.mediaUrl(cover.id, variant: 'thumb_md'),
                                                  headers: widget.api.authHeaders(),
                                                  fit: BoxFit.cover,
                                                  refreshRevision: _refreshRevision,
                                                ),
                                                Positioned(
                                                  top: 8,
                                                  right: 8,
                                                  child: Container(
                                                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                                                    decoration: BoxDecoration(
                                                      color: const Color(0xAA000000),
                                                      borderRadius: BorderRadius.circular(999),
                                                    ),
                                                    child: Text(
                                                      '${entry.value.length}',
                                                      style: const TextStyle(color: CupertinoColors.white, fontSize: 11, fontWeight: FontWeight.w600),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          Padding(
                                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                            child: Row(
                                              children: [
                                                const Icon(CupertinoIcons.location_solid, size: 13, color: IOSTheme.archiveAmber),
                                                const SizedBox(width: 5),
                                                Expanded(
                                                  child: Text(
                                                    entry.key,
                                                    maxLines: 1,
                                                    overflow: TextOverflow.ellipsis,
                                                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: IOSTheme.textPrimary),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                                childCount: locationEntries.length,
                              ),
                            ),
                          ),
                        ]
                        else
                          for (final entry in groups.entries) ...[
                            SliverToBoxAdapter(
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: _selectMode ? () => _toggleGroup(entry.value) : null,
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
                                  child: Row(
                                    children: [
                                      if (_selectMode)
                                        Builder(builder: (_) {
                                          final allIn = entry.value.isNotEmpty &&
                                              entry.value.every((a) => _selectedIds.contains(a.id));
                                          return Container(
                                            width: 18,
                                            height: 18,
                                            margin: const EdgeInsets.only(right: 8),
                                            decoration: BoxDecoration(
                                              shape: BoxShape.circle,
                                              color: allIn ? IOSTheme.accentBlue : CupertinoColors.transparent,
                                              border: Border.all(
                                                color: allIn ? IOSTheme.accentBlue : IOSTheme.borderStrong,
                                                width: 1.5,
                                              ),
                                            ),
                                            child: allIn
                                                ? const Icon(CupertinoIcons.check_mark, size: 11, color: CupertinoColors.white)
                                                : null,
                                          );
                                        }),
                                      Expanded(
                                        child: Text(
                                          entry.key,
                                          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
                                        ),
                                      ),
                                      Text(
                                        _selectMode
                                            ? '${entry.value.where((a) => _selectedIds.contains(a.id)).length}/${entry.value.length}'
                                            : '${entry.value.length}',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: _selectMode ? IOSTheme.accentBlue : IOSTheme.textFaint,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                            _buildGridSliver(entry.value, orderedAll),
                          ],
                        const SliverPadding(padding: EdgeInsets.only(bottom: 24)),
                      ],
                    ),
                  ),
            ),
            if (_selectMode)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: IOSTheme.barBackground,
                  border: Border(top: BorderSide(color: IOSTheme.border, width: 0.6)),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          minSize: 30,
                          color: IOSTheme.bgElev,
                          borderRadius: BorderRadius.circular(16),
                          onPressed: _toggleSelectAll,
                          child: Text(
                            allSel ? IOSTheme.tr('取消全选', 'Deselect All') : IOSTheme.tr('全选', 'Select All'),
                            style: const TextStyle(color: IOSTheme.accentBlue, fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          IOSTheme.tr('已选 ${_selectedIds.length}', '${_selectedIds.length}'),
                          style: TextStyle(color: IOSTheme.textDim, fontSize: 12),
                        ),
                      ],
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                          minSize: 30,
                          color: const Color(0xFF6366F1),
                          borderRadius: BorderRadius.circular(16),
                          onPressed: _selectedIds.isEmpty
                              ? null
                              : () async {
                                  final ok = await PrivateAlbumHelper.moveAssetsToPrivate(
                                    context,
                                    widget.api,
                                    _selectedIds.toList(),
                                  );
                                  if (ok && mounted) {
                                    setState(() {
                                      _items.removeWhere((x) => _selectedIds.contains(x.id));
                                      _selectedIds.clear();
                                      _selectMode = false;
                                    });
                                    await widget.onMutated();
                                  }
                                },
                          child: Text(
                            IOSTheme.tr('私密', 'Hide'),
                            style: const TextStyle(color: CupertinoColors.white, fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                        ),
                        const SizedBox(width: 6),
                        CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          minSize: 30,
                          color: IOSTheme.accentBlue,
                          borderRadius: BorderRadius.circular(16),
                          onPressed: _selectedIds.isEmpty
                              ? null
                              : () async {
                                  for (final a in _items.where((x) => _selectedIds.contains(x.id))) {
                                    await TransferManager.instance.enqueueDownload(api: widget.api, asset: a);
                                  }
                                  if (mounted) {
                                    setState(() {
                                      _selectMode = false;
                                      _selectedIds.clear();
                                    });
                                  }
                                },
                          child: Text(
                            IOSTheme.tr('下载', 'Download'),
                            style: const TextStyle(color: CupertinoColors.white, fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                        ),
                        const SizedBox(width: 8),
                        CupertinoButton(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                          minSize: 30,
                          color: IOSTheme.dangerRed,
                          borderRadius: BorderRadius.circular(16),
                          onPressed: _selectedIds.isEmpty ? null : () => _deleteAssets(_selectedIds.toList()),
                          child: Text(
                            IOSTheme.tr('删除 (${_selectedIds.length})', 'Delete'),
                            style: const TextStyle(color: CupertinoColors.white, fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildGridSliver(List<MediaAsset> items, List<MediaAsset> orderedAll) {
    return SliverGrid(
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisSpacing: 2.0,
        crossAxisSpacing: 2.0,
      ),
      delegate: SliverChildBuilderDelegate(
        (context, index) {
          final asset = items[index];
          final selected = _selectedIds.contains(asset.id);
          return GestureDetector(
            onLongPress: () => _showTileMenu(asset),
            onTap: () async {
              if (_selectMode) {
                setState(() {
                  if (selected) {
                    _selectedIds.remove(asset.id);
                  } else {
                    _selectedIds.add(asset.id);
                  }
                });
                return;
              }
              final initIdx = orderedAll.indexWhere((x) => x.id == asset.id);
              final changed = await Navigator.of(context, rootNavigator: true).push<bool>(
                CupertinoPageRoute(
                  builder: (_) => AssetViewerScreen(
                    api: widget.api,
                    userId: widget.userId,
                    asset: asset,
                    assets: orderedAll,
                    initialIndex: initIdx >= 0 ? initIdx : 0,
                  ),
                ),
              );
              if (changed == true) _refresh();
            },
            child: Stack(
              fit: StackFit.expand,
              children: [
                CachedMediaImage(
                  cacheKey: asset.thumbCacheKey(widget.api.baseUrl, variant: 'thumb_sm'),
                  url: widget.api.mediaUrl(asset.id, variant: 'thumb_sm'),
                  headers: widget.api.authHeaders(),
                  fit: BoxFit.cover,
                  refreshRevision: _refreshRevision,
                  customLoader: (asset.mediaType.toLowerCase() == 'video' && asset.thumbSmHash.isEmpty)
                      ? () => VideoThumbnailService.instance.getOrExtract(
                            api: widget.api,
                            userId: widget.userId,
                            asset: asset,
                          )
                      : null,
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
                if (asset.mediaType.toLowerCase() == 'video')
                  Positioned(
                    left: 4,
                    bottom: 4,
                    child: IOSTheme.frostedPill(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                      child: const Icon(CupertinoIcons.play_fill, color: CupertinoColors.white, size: 10),
                    ),
                  )
                else if (asset.isLivePhoto)
                  Positioned(
                    left: 4,
                    bottom: 4,
                    child: IOSTheme.frostedPill(
                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                      child: const Icon(CupertinoIcons.circle_grid_hex, color: CupertinoColors.white, size: 10),
                    ),
                  ),
                if (_selectMode)
                  Positioned(
                    top: 5,
                    right: 5,
                    child: Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: selected ? IOSTheme.accentBlue : CupertinoColors.black.withOpacity(0.45),
                        border: Border.all(color: CupertinoColors.white, width: 1.4),
                      ),
                      child: selected
                          ? const Icon(CupertinoIcons.check_mark, size: 13, color: CupertinoColors.white)
                          : null,
                    ),
                  ),
              ],
            ),
          );
        },
        childCount: items.length,
      ),
    );
  }
}
