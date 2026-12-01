import 'dart:async';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import '../services/api_client.dart';
import '../services/media_cache.dart';
import '../theme/ios_theme.dart';
import '../widgets/cached_media_image.dart';
import 'asset_viewer_screen.dart';
import 'local_picker_screen.dart';

class _TimelineSection {
  final String key;
  final String label;
  final String shortLabel;
  final List<MediaAsset> assets;
  double startOffset = 0;

  _TimelineSection({
    required this.key,
    required this.label,
    required this.shortLabel,
    required this.assets,
  });
}

class GalleryScreen extends StatefulWidget {
  final MeshImageApiClient api;
  final int userId;

  const GalleryScreen({super.key, required this.api, required this.userId});

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  final ScrollController _scrollCtrl = ScrollController();
  final TextEditingController _searchCtrl = TextEditingController();

  List<MediaAsset> _assets = [];
  bool _loading = false;
  String? _error;
  String _filter = 'all'; // all | photo | video | screenshot
  bool _selectMode = false;
  final Set<int> _selectedIds = {};

  double _scrubFraction = 0.0;
  bool _scrubbing = false;
  bool _showTimeBubble = false;
  String _activeTimeLabel = '';
  Timer? _bubbleHideTimer;

  static const double _gridPadding = 6.0;
  static const double _gridSpacing = 3.0;
  static const double _headerHeight = 36.0;

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
    _sync();
  }

  @override
  void dispose() {
    _bubbleHideTimer?.cancel();
    _scrollCtrl.removeListener(_onScroll);
    _scrollCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  List<MediaAsset> get _filteredAssets {
    final q = _searchCtrl.text.trim().toLowerCase();
    final list = _assets.where((a) {
      final mt = a.mediaType.toLowerCase();
      if (_filter == 'photo' && mt == 'video') return false;
      if (_filter == 'video' && mt != 'video') return false;
      if (_filter == 'screenshot' && !a.isScreenshot) return false;
      if (q.isNotEmpty && !a.originalFilename.toLowerCase().contains(q)) return false;
      return true;
    }).toList();
    list.sort((a, b) {
      final cmp = b.displayTime.compareTo(a.displayTime);
      return cmp != 0 ? cmp : b.id.compareTo(a.id);
    });
    return list;
  }

  String _formatDateLabel(DateTime dt) {
    if (dt.millisecondsSinceEpoch == 0) {
      return IOSTheme.tr('更早', 'Earlier');
    }
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final d = DateTime(dt.year, dt.month, dt.day);
    final diff = today.difference(d).inDays;
    if (diff == 0) return IOSTheme.tr('今天', 'Today');
    if (diff == 1) return IOSTheme.tr('昨天', 'Yesterday');
    if (dt.year == now.year) {
      return IOSTheme.tr('${dt.month}月${dt.day}日', '${dt.month}/${dt.day}');
    }
    return IOSTheme.tr('${dt.year}年${dt.month}月${dt.day}日', '${dt.year}-${dt.month}-${dt.day}');
  }

  String _formatShortLabel(DateTime dt) {
    if (dt.millisecondsSinceEpoch == 0) return IOSTheme.tr('早期', 'Old');
    return IOSTheme.tr('${dt.year}年${dt.month}月', '${dt.year}/${dt.month}');
  }

  List<_TimelineSection> _buildSections(double viewportWidth) {
    final list = _filteredAssets;
    final map = <String, _TimelineSection>{};
    for (final a in list) {
      final dt = a.displayTime;
      final key = dt.millisecondsSinceEpoch == 0
          ? '0000-00-00'
          : '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
      map.putIfAbsent(
        key,
        () => _TimelineSection(
          key: key,
          label: _formatDateLabel(dt),
          shortLabel: _formatShortLabel(dt),
          assets: [],
        ),
      ).assets.add(a);
    }

    final sections = map.values.toList();
    final tileW = (viewportWidth - _gridPadding * 2 - _gridSpacing * 2) / 3;
    double offset = 0;
    for (final s in sections) {
      s.startOffset = offset;
      final rows = (s.assets.length + 2) ~/ 3;
      offset += _headerHeight + rows * (tileW + _gridSpacing) + 6;
    }
    return sections;
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients || _scrubbing) return;
    final maxExt = _scrollCtrl.position.maxScrollExtent;
    if (maxExt <= 0) return;
    final off = _scrollCtrl.offset.clamp(0.0, maxExt);
    final frac = (off / maxExt).clamp(0.0, 1.0);
    final width = MediaQuery.of(context).size.width;
    final sections = _buildSections(width);
    String label = _activeTimeLabel;
    for (final s in sections) {
      if (s.startOffset <= off + 80) {
        label = s.label;
      } else {
        break;
      }
    }
    setState(() {
      _scrubFraction = frac;
      if (label.isNotEmpty) _activeTimeLabel = label;
      _showTimeBubble = true;
    });
    _scheduleBubbleHide();
  }

  void _scheduleBubbleHide() {
    _bubbleHideTimer?.cancel();
    _bubbleHideTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted && !_scrubbing) {
        setState(() => _showTimeBubble = false);
      }
    });
  }

  void _scrubToFraction(double frac, double railHeight, List<_TimelineSection> sections) {
    if (!_scrollCtrl.hasClients) return;
    final maxExt = _scrollCtrl.position.maxScrollExtent;
    final clamped = frac.clamp(0.0, 1.0);
    final targetOffset = clamped * maxExt;
    _scrollCtrl.jumpTo(targetOffset);

    String label = _activeTimeLabel;
    for (final s in sections) {
      if (s.startOffset <= targetOffset + 80) {
        label = '${s.shortLabel} · ${s.label}';
      } else {
        break;
      }
    }
    if (label != _activeTimeLabel) {
      HapticFeedback.selectionClick();
    }
    setState(() {
      _scrubFraction = clamped;
      _activeTimeLabel = label;
      _showTimeBubble = true;
    });
  }

  Future<void> _sync() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await widget.api.syncAlbums(userId: widget.userId);
      if (!mounted) return;
      setState(() => _assets = list);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _renameAsset(MediaAsset asset) async {
    final ctrl = TextEditingController(text: asset.originalFilename);
    final newName = await showCupertinoDialog<String>(
      context: context,
      builder: (dlgCtx) => CupertinoAlertDialog(
        title: Text(IOSTheme.tr('重命名', 'Rename')),
        content: Padding(
          padding: const EdgeInsets.only(top: 10),
          child: CupertinoTextField(
            controller: ctrl,
            autofocus: true,
            placeholder: IOSTheme.tr('文件名', 'Filename'),
          ),
        ),
        actions: [
          CupertinoDialogAction(
            child: Text(IOSTheme.tr('取消', 'Cancel')),
            onPressed: () => Navigator.of(dlgCtx).pop(),
          ),
          CupertinoDialogAction(
            isDefaultAction: true,
            child: Text(IOSTheme.tr('保存', 'Save')),
            onPressed: () => Navigator.of(dlgCtx).pop(ctrl.text.trim()),
          ),
        ],
      ),
    );
    if (newName == null || newName.isEmpty || newName == asset.originalFilename) return;
    try {
      await widget.api.updateAsset(assetId: asset.id, actorId: widget.userId, originalFilename: newName);
      await _sync();
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _deleteAssets(List<int> ids) async {
    if (ids.isEmpty) return;
    final confirmed = await showCupertinoDialog<bool>(
      context: context,
      builder: (dlgCtx) => CupertinoAlertDialog(
        title: Text(IOSTheme.tr('确认删除', 'Delete')),
        content: Text(IOSTheme.tr('删除所选 ${ids.length} 项文件？', 'Delete ${ids.length} selected item(s)?')),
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
    try {
      await widget.api.deleteAssets(actorId: widget.userId, assetIds: ids);
      await MediaCacheService.instance.clearCache();
      if (!mounted) return;
      setState(() {
        _selectMode = false;
        _selectedIds.clear();
      });
      await _sync();
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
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
              _renameAsset(asset);
            },
            child: Text(IOSTheme.tr('重命名', 'Rename')),
          ),
          CupertinoActionSheetAction(
            isDestructiveAction: true,
            onPressed: () {
              Navigator.of(sheetCtx).pop();
              _deleteAssets([asset.id]);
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

  Widget _filterPill(String key, String label) {
    final active = _filter == key;
    return GestureDetector(
      onTap: () => setState(() => _filter = key),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: active ? IOSTheme.accentBlue : IOSTheme.bgElev,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: active ? IOSTheme.accentBlue : IOSTheme.border, width: 0.8),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: active ? FontWeight.w600 : FontWeight.w500,
            color: active ? CupertinoColors.white : IOSTheme.textDim,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.of(context).size.width;
    final sections = _buildSections(width);
    final totalCount = _filteredAssets.length;

    return CupertinoPageScaffold(
      backgroundColor: IOSTheme.bgBase,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: IOSTheme.barBackground,
        border: Border(bottom: BorderSide(color: IOSTheme.border, width: 0.6)),
        leading: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              IOSTheme.tr('图库', 'Photos'),
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
            ),
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: IOSTheme.bgActive,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text('$totalCount', style: TextStyle(fontSize: 11, color: IOSTheme.textDim)),
            ),
          ],
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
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
                _selectMode ? IOSTheme.tr('取消', 'Done') : IOSTheme.tr('选择', 'Select'),
                style: const TextStyle(fontSize: 14, color: IOSTheme.accentBlue),
              ),
            ),
            CupertinoButton(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              minSize: 28,
              onPressed: () async {
                final uploaded = await Navigator.of(context).push<int>(
                  CupertinoPageRoute(
                    builder: (_) => LocalPickerScreen(api: widget.api, userId: widget.userId),
                  ),
                );
                if (uploaded != null && uploaded > 0) _sync();
              },
              child: const Icon(CupertinoIcons.add_circled, size: 22),
            ),
            CupertinoButton(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              minSize: 28,
              onPressed: _loading ? null : _sync,
              child: const Icon(CupertinoIcons.refresh, size: 20),
            ),
          ],
        ),
      ),
      child: SafeArea(
        child: Column(
          children: [
            // iPhone-style filter & search bar
            Container(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              decoration: BoxDecoration(
                color: IOSTheme.bgPanel,
                border: Border(bottom: BorderSide(color: IOSTheme.border, width: 0.6)),
              ),
              child: Column(
                children: [
                  Row(
                    children: [
                      _filterPill('all', IOSTheme.tr('全部', 'All')),
                      const SizedBox(width: 6),
                      _filterPill('photo', IOSTheme.tr('照片', 'Photos')),
                      const SizedBox(width: 6),
                      _filterPill('video', IOSTheme.tr('视频', 'Videos')),
                      const SizedBox(width: 6),
                      _filterPill('screenshot', IOSTheme.tr('截屏', 'Screenshots')),
                    ],
                  ),
                  const SizedBox(height: 8),
                  CupertinoSearchTextField(
                    controller: _searchCtrl,
                    placeholder: IOSTheme.tr('搜索文件名', 'Search'),
                    style: TextStyle(fontSize: 13, color: IOSTheme.textPrimary),
                    backgroundColor: IOSTheme.bgBase,
                    onChanged: (_) => setState(() {}),
                  ),
                ],
              ),
            ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final railHeight = constraints.maxHeight;
                  return Stack(
                    children: [
                      CustomScrollView(
                        controller: _scrollCtrl,
                        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                        slivers: [
                          CupertinoSliverRefreshControl(onRefresh: _sync),
                          if (_error != null)
                            SliverToBoxAdapter(
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
                                child: Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: IOSTheme.dangerRed.withOpacity(0.12),
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: IOSTheme.dangerRed.withOpacity(0.4)),
                                  ),
                                  child: Text(_error!, style: const TextStyle(color: IOSTheme.dangerRed, fontSize: 12)),
                                ),
                              ),
                            ),
                          if (sections.isEmpty && !_loading)
                            SliverFillRemaining(
                              hasScrollBody: false,
                              child: Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(24),
                                  child: IOSTheme.card(
                                    padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
                                    color: IOSTheme.bgElev,
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(CupertinoIcons.photo_on_rectangle, size: 42, color: IOSTheme.accentBlue),
                                        const SizedBox(height: 12),
                                        Text(IOSTheme.tr('暂无备份', 'No Photos'), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: IOSTheme.textPrimary)),
                                        const SizedBox(height: 6),
                                        Text(IOSTheme.tr('下拉刷新或选择上传', 'Pull to refresh or upload'), style: TextStyle(fontSize: 12, color: IOSTheme.textDim)),
                                        const SizedBox(height: 16),
                                        CupertinoButton(
                                          color: IOSTheme.accentBlue,
                                          borderRadius: BorderRadius.circular(8),
                                          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                                          onPressed: () async {
                                            final uploaded = await Navigator.of(context).push<int>(
                                              CupertinoPageRoute(
                                                builder: (_) => LocalPickerScreen(api: widget.api, userId: widget.userId),
                                              ),
                                            );
                                            if (uploaded != null && uploaded > 0) _sync();
                                          },
                                          child: Text(IOSTheme.tr('上传', 'Upload'), style: const TextStyle(color: CupertinoColors.white, fontSize: 13, fontWeight: FontWeight.w600)),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            )
                          else
                            for (final sec in sections) ...[
                              SliverToBoxAdapter(
                                child: Container(
                                  height: _headerHeight,
                                  padding: const EdgeInsets.symmetric(horizontal: 12),
                                  alignment: Alignment.centerLeft,
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text(
                                        sec.label,
                                        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
                                      ),
                                      Text(
                                        '${sec.assets.length}',
                                        style: TextStyle(fontSize: 12, color: IOSTheme.textFaint),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              SliverPadding(
                                padding: const EdgeInsets.fromLTRB(_gridPadding, 0, _gridPadding + 14, 6),
                                sliver: SliverGrid(
                                  delegate: SliverChildBuilderDelegate(
                                    (context, index) {
                                      final asset = sec.assets[index];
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
                                          final changed = await Navigator.of(context).push<bool>(
                                            CupertinoPageRoute(
                                              builder: (_) => AssetViewerScreen(
                                                api: widget.api,
                                                userId: widget.userId,
                                                asset: asset,
                                              ),
                                            ),
                                          );
                                          if (changed == true) _sync();
                                        },
                                        child: ClipRRect(
                                          borderRadius: BorderRadius.circular(8),
                                          child: Container(
                                            decoration: BoxDecoration(
                                              color: IOSTheme.bgElev,
                                              border: Border.all(
                                                color: selected ? IOSTheme.accentBlue : IOSTheme.border,
                                                width: selected ? 2.0 : 0.6,
                                              ),
                                              borderRadius: BorderRadius.circular(8),
                                            ),
                                            child: Stack(
                                              fit: StackFit.expand,
                                              children: [
                                                Hero(
                                                  tag: 'asset-${asset.id}',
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
                                                        size: asset.mediaType.toLowerCase() == 'video' ? 30 : 22,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                                if (asset.mediaType.toLowerCase() == 'video')
                                                  Positioned(
                                                    left: 5,
                                                    bottom: 5,
                                                    child: IOSTheme.frostedPill(
                                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                                      child: const Text('VIDEO', style: TextStyle(color: CupertinoColors.white, fontSize: 9, fontWeight: FontWeight.w600)),
                                                    ),
                                                  ),
                                                if (asset.storageTier == 'ARCHIVE')
                                                  Positioned(
                                                    right: 5,
                                                    bottom: 5,
                                                    child: IOSTheme.frostedPill(
                                                      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
                                                      child: const Icon(CupertinoIcons.snow, color: IOSTheme.archiveAmber, size: 11),
                                                    ),
                                                  ),
                                                if (_selectMode)
                                                  Positioned(
                                                    top: 6,
                                                    right: 6,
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
                                          ),
                                        ),
                                      );
                                    },
                                    childCount: sec.assets.length,
                                  ),
                                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                                    crossAxisCount: 3,
                                    mainAxisSpacing: _gridSpacing,
                                    crossAxisSpacing: _gridSpacing,
                                  ),
                                ),
                              ),
                            ],
                          const SliverPadding(padding: EdgeInsets.only(bottom: 64)),
                        ],
                      ),

                      // Right-edge silky-smooth draggable timeline scrubber (iOS Photos style)
                      if (sections.isNotEmpty && railHeight > 40)
                        Positioned(
                          top: 4,
                          bottom: 4,
                          right: 0,
                          width: 34,
                          child: GestureDetector(
                            behavior: HitTestBehavior.translucent,
                            onVerticalDragStart: (d) {
                              _bubbleHideTimer?.cancel();
                              setState(() => _scrubbing = true);
                              _scrubToFraction(d.localPosition.dy / railHeight, railHeight, sections);
                            },
                            onVerticalDragUpdate: (d) {
                              _scrubToFraction(d.localPosition.dy / railHeight, railHeight, sections);
                            },
                            onVerticalDragEnd: (_) {
                              setState(() => _scrubbing = false);
                              _scheduleBubbleHide();
                            },
                            onTapDown: (d) {
                              _scrubToFraction(d.localPosition.dy / railHeight, railHeight, sections);
                              _scheduleBubbleHide();
                            },
                            child: Stack(
                              clipBehavior: Clip.none,
                              children: [
                                // Subtle timeline track & tick marks
                                Positioned(
                                  right: 5,
                                  top: 10,
                                  bottom: 10,
                                  width: 4,
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: IOSTheme.border.withOpacity(0.45),
                                      borderRadius: BorderRadius.circular(2),
                                    ),
                                  ),
                                ),
                                // Draggable handle thumb
                                Positioned(
                                  right: 2,
                                  top: ((railHeight - 44) * _scrubFraction).clamp(6.0, (railHeight - 44).clamp(6.0, 9999.0)),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 80),
                                    width: _scrubbing ? 14 : 10,
                                    height: 36,
                                    decoration: BoxDecoration(
                                      color: _scrubbing ? IOSTheme.accentBlue : IOSTheme.textDim.withOpacity(0.85),
                                      borderRadius: BorderRadius.circular(8),
                                      boxShadow: [
                                        BoxShadow(
                                          color: CupertinoColors.black.withOpacity(0.28),
                                          blurRadius: 6,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),

                      // Floating iOS frosted time bubble while scrubbing or scrolling
                      if (_showTimeBubble && _activeTimeLabel.isNotEmpty)
                        Positioned(
                          right: 36,
                          top: ((railHeight - 44) * _scrubFraction).clamp(8.0, (railHeight - 44).clamp(8.0, 9999.0)),
                          child: IgnorePointer(
                            child: IOSTheme.frostedPill(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                              child: Text(
                                _activeTimeLabel,
                                style: const TextStyle(color: CupertinoColors.white, fontSize: 12, fontWeight: FontWeight.w600),
                              ),
                            ),
                          ),
                        ),

                      // Bottom floating batch delete bar in select mode
                      if (_selectMode)
                        Positioned(
                          left: 16,
                          right: 16,
                          bottom: 12,
                          child: IOSTheme.card(
                            color: IOSTheme.bgElev,
                            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  '${IOSTheme.tr('已选', 'Selected')}: ${_selectedIds.length}',
                                  style: TextStyle(fontSize: 13, color: IOSTheme.textPrimary, fontWeight: FontWeight.w600),
                                ),
                                CupertinoButton(
                                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                                  minSize: 30,
                                  color: IOSTheme.dangerRed,
                                  borderRadius: BorderRadius.circular(8),
                                  onPressed: _selectedIds.isEmpty ? null : () => _deleteAssets(_selectedIds.toList()),
                                  child: Text(
                                    IOSTheme.tr('删除', 'Delete'),
                                    style: const TextStyle(color: CupertinoColors.white, fontSize: 13, fontWeight: FontWeight.w600),
                                  ),
                                ),
                              ],
                            ),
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
  }
}
