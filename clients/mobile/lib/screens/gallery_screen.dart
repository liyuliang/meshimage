import 'dart:async';
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart';
import '../services/api_client.dart';
import '../services/media_cache.dart';
import '../services/transfer_manager.dart';
import '../services/video_thumb_service.dart';
import '../theme/ios_theme.dart';
import '../widgets/asset_metadata_sheet.dart';
import '../widgets/cached_media_image.dart';
import '../widgets/sync_error_view.dart';
import 'asset_viewer_screen.dart';
import 'local_picker_screen.dart';
import 'private_album_screen.dart';

class _TimelineSection {
  final String key;
  final String label;
  final String shortLabel;
  final String locationHint;
  final List<MediaAsset> assets;
  double startOffset = 0;

  _TimelineSection({
    required this.key,
    required this.label,
    required this.shortLabel,
    this.locationHint = '',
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

  List<MediaAsset> _assets = [];
  UserProfile? _profile;
  bool _loading = false;
  int _refreshRevision = 0;
  Object? _error;
  bool _selectMode = false;
  final Set<int> _selectedIds = {};

  // iOS 18 timeline scale ('year' | 'month' | 'day') & pill filter ('all' | 'photo' | 'video' | 'no_shot')
  String _scale = 'day';
  String _filter = 'all';

  double _scrubFraction = 0.0;
  bool _scrubbing = false;
  bool _showTimeBubble = false;
  String _activeTimeLabel = '';
  String _stickyLabel = '';
  bool _scrolled = false;
  Timer? _bubbleHideTimer;

  static const double _gridSpacing = 2.0;
  static const double _headerHeight = 42.0;

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
    MeshImageApiClient.albumsChangeRevision.addListener(_onAlbumsChanged);
    TransferManager.instance.onAnyUploadCompleted = () {
      if (mounted) _sync();
    };
    _sync();
  }

  void _onAlbumsChanged() {
    if (mounted) _sync();
  }

  @override
  void dispose() {
    MeshImageApiClient.albumsChangeRevision.removeListener(_onAlbumsChanged);
    _bubbleHideTimer?.cancel();
    _scrollCtrl.removeListener(_onScroll);
    _scrollCtrl.dispose();
    super.dispose();
  }

  List<MediaAsset> get _filteredAssets {
    final list = _assets.where((a) {
      final mt = a.mediaType.toLowerCase();
      if (_filter == 'photo' && mt == 'video') return false;
      if (_filter == 'video' && mt != 'video') return false;
      if (_filter == 'no_shot' && a.isScreenshot) return false;
      return true;
    }).toList();
    list.sort((a, b) {
      final cmp = b.displayTime.compareTo(a.displayTime);
      return cmp != 0 ? cmp : b.id.compareTo(a.id);
    });
    return list;
  }

  int get _crossAxisCount => _scale == 'month' ? 5 : 3;

  String _formatDateLabel(DateTime dt) {
    if (dt.millisecondsSinceEpoch == 0) {
      return IOSTheme.tr('更早', 'Earlier');
    }
    if (_scale == 'year') {
      return IOSTheme.tr('${dt.year}年', '${dt.year}');
    }
    if (_scale == 'month') {
      return IOSTheme.tr('${dt.year}年${dt.month}月', '${dt.year}-${dt.month.toString().padLeft(2, '0')}');
    }
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final d = DateTime(dt.year, dt.month, dt.day);
    final diff = today.difference(d).inDays;
    final ymd = IOSTheme.tr(
      '${dt.year}年${dt.month}月${dt.day}日',
      '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}',
    );
    if (diff == 0) return '$ymd · ${IOSTheme.tr('今天', 'Today')}';
    if (diff == 1) return '$ymd · ${IOSTheme.tr('昨天', 'Yesterday')}';
    return ymd;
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
      final String key;
      if (dt.millisecondsSinceEpoch == 0) {
        key = '0000-00-00';
      } else if (_scale == 'year') {
        key = '${dt.year}';
      } else if (_scale == 'month') {
        key = '${dt.year}-${dt.month.toString().padLeft(2, '0')}';
      } else {
        key = '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
      }
      final sec = map.putIfAbsent(
        key,
        () => _TimelineSection(
          key: key,
          label: _formatDateLabel(dt),
          shortLabel: _formatShortLabel(dt),
          assets: [],
        ),
      );
      sec.assets.add(a);
    }

    final sections = map.values.toList();
    final cols = _crossAxisCount;
    final tileW = (viewportWidth - _gridSpacing * (cols - 1)) / cols;
    double offset = 0;
    for (final s in sections) {
      s.startOffset = offset;
      final rows = _scale == 'year' ? 1 : (s.assets.length + cols - 1) ~/ cols;
      offset += _scale == 'year' ? 234.0 : (_headerHeight + rows * (tileW + _gridSpacing) + 4);
    }
    return sections;
  }

  _TimelineSection _resolveSectionForScroll({
    required double offset,
    required double maxExtent,
    required List<_TimelineSection> sections,
    double? fraction,
    double lead = 44,
  }) {
    if (sections.isEmpty) {
      return _TimelineSection(key: '', label: '', shortLabel: '', assets: const []);
    }
    if (maxExtent <= 0) {
      if (fraction != null && sections.length > 1) {
        final idx = (fraction.clamp(0.0, 1.0) * (sections.length - 1)).round();
        return sections[idx];
      }
      return sections.first;
    }
    final frac = (fraction ?? (offset / maxExtent)).clamp(0.0, 1.0);
    if (frac >= 0.995 || offset >= maxExtent - 2) {
      return sections.last;
    }
    final lastStart = sections.last.startOffset;
    final probe = (lastStart > maxExtent) ? frac * (lastStart + 16) : (offset + lead);
    var chosen = sections.first;
    for (final s in sections) {
      if (s.startOffset <= probe) {
        chosen = s;
      } else {
        break;
      }
    }
    return chosen;
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients || _scrubbing) return;
    final maxExt = _scrollCtrl.position.maxScrollExtent;
    final off = _scrollCtrl.offset.clamp(0.0, maxExt > 0 ? maxExt : 0.0);
    final width = MediaQuery.of(context).size.width;
    final sections = _buildSections(width);
    final sec = _resolveSectionForScroll(
      offset: off,
      maxExtent: maxExt,
      sections: sections,
    );
    final label = sec.label;
    setState(() {
      _scrolled = off > 28;
      if (label.isNotEmpty) {
        _stickyLabel = label;
        _activeTimeLabel = label;
      }
      if (maxExt > 0) {
        _scrubFraction = (off / maxExt).clamp(0.0, 1.0);
        _showTimeBubble = off > 12;
      }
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

  void _scrubToFraction(double frac, List<_TimelineSection> sections) {
    if (!_scrollCtrl.hasClients) return;
    final maxExt = _scrollCtrl.position.maxScrollExtent;
    final clamped = frac.clamp(0.0, 1.0);
    final targetOffset = clamped * maxExt;
    _scrollCtrl.jumpTo(targetOffset);

    final sec = _resolveSectionForScroll(
      offset: targetOffset,
      maxExtent: maxExt,
      sections: sections,
      fraction: clamped,
      lead: 80,
    );
    final label = sec.label.isEmpty
        ? _activeTimeLabel
        : (_scale == 'year' ? sec.label : '${sec.shortLabel} · ${sec.label}');
    if (label != _activeTimeLabel) {
      HapticFeedback.selectionClick();
    }
    setState(() {
      _scrubFraction = clamped;
      _activeTimeLabel = label;
      _stickyLabel = sec.label.isNotEmpty ? sec.label : label;
      _showTimeBubble = true;
    });
  }

  Future<void> _sync() async {
    if (_assets.isEmpty) {
      final cached = await widget.api.getCachedAlbums(widget.userId);
      if (cached.isNotEmpty && mounted) {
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
      final assets = await widget.api.syncAlbums(userId: widget.userId);
      UserProfile? me = MeshImageApiClient.sharedProfile.value;
      try {
        me = await widget.api.getMe();
      } catch (_) {}
      if (!mounted) return;
      setState(() {
        _assets = assets;
        _refreshRevision++;
        if (me != null) _profile = me;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _jumpToYear(String yearKey, double viewportWidth) {
    setState(() {
      _scale = 'month';
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollCtrl.hasClients) return;
      final monthSections = _buildSections(viewportWidth);
      final target = monthSections.where((s) => s.key == yearKey || s.key.startsWith('$yearKey-')).firstOrNull;
      if (target != null) {
        final maxExt = _scrollCtrl.position.maxScrollExtent;
        final off = target.startOffset.clamp(0.0, maxExt > 0 ? maxExt : 0.0);
        _scrollCtrl.jumpTo(off);
        setState(() {
          _scrolled = off > 28;
          _stickyLabel = target.label;
          _activeTimeLabel = target.label;
        });
      }
    });
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    var val = bytes.toDouble();
    var idx = 0;
    while (val >= 1024 && idx < units.length - 1) {
      val /= 1024;
      idx++;
    }
    return '${idx == 0 ? val.toStringAsFixed(0) : val.toStringAsFixed(1)} ${units[idx]}';
  }

  void _showAccountPopover() {
    widget.api.getMe().catchError((_) => MeshImageApiClient.sharedProfile.value ?? UserProfile(id: widget.userId, username: ''));
    showCupertinoModalPopup(
      context: context,
      builder: (sheetCtx) => ValueListenableBuilder<UserProfile?>(
        valueListenable: MeshImageApiClient.sharedProfile,
        builder: (_, shared, __) {
          final p = shared ?? _profile;
          final ratio = p?.usageRatio ?? 0.0;
          final activeTx = TransferManager.instance.activeCount;
          final uname = (p != null && p.username.isNotEmpty) ? p.username : 'MyPhoto User';
          final uInitial = uname.substring(0, 1).toUpperCase();
          return Container(
            decoration: BoxDecoration(
              color: IOSTheme.bgPanel,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
              border: Border(top: BorderSide(color: IOSTheme.border, width: 0.8)),
            ),
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Container(
                        width: 36,
                        height: 4,
                        margin: const EdgeInsets.only(bottom: 14),
                        decoration: BoxDecoration(color: IOSTheme.borderStrong, borderRadius: BorderRadius.circular(2)),
                      ),
                    ),
                    Row(
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: const BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: LinearGradient(colors: [IOSTheme.accentBlue, IOSTheme.accentPurple]),
                          ),
                          child: (p != null && p.avatarUrl.isNotEmpty)
                              ? ClipOval(
                                  child: Image.network(
                                    p.avatarUrl,
                                    width: 44,
                                    height: 44,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, __, ___) => Center(
                                      child: Text(uInitial, style: const TextStyle(color: CupertinoColors.white, fontSize: 18, fontWeight: FontWeight.w700)),
                                    ),
                                  ),
                                )
                              : Center(
                                  child: Text(uInitial, style: const TextStyle(color: CupertinoColors.white, fontSize: 18, fontWeight: FontWeight.w700)),
                                ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Text(uname, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary)),
                                  if (p != null) ...[
                                    const SizedBox(width: 6),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                                      decoration: BoxDecoration(color: IOSTheme.bgActive, borderRadius: BorderRadius.circular(8)),
                                      child: Text('${p.role} · ${p.tier}', style: TextStyle(fontSize: 10, color: IOSTheme.textDim, fontWeight: FontWeight.w600)),
                                    ),
                                  ],
                                ],
                              ),
                              Text(
                                [
                                  if (p?.email.isNotEmpty == true) p!.email,
                                  '${_assets.length} ${IOSTheme.tr('项', 'items')}',
                                  activeTx > 0 ? IOSTheme.tr('$activeTx 传输中', '$activeTx active') : IOSTheme.tr('已同步', 'Synced'),
                                ].join(' · '),
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, color: IOSTheme.textDim),
                              ),
                            ],
                          ),
                        ),
                        CupertinoButton(
                          padding: EdgeInsets.zero,
                          onPressed: () {
                            Navigator.of(sheetCtx).pop();
                            _sync();
                          },
                          child: const Icon(CupertinoIcons.refresh, size: 20),
                        ),
                      ],
                    ),
                    if (p != null) ...[
                      const SizedBox(height: 14),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(IOSTheme.tr('空间', 'Storage'), style: TextStyle(fontSize: 12, color: IOSTheme.textDim)),
                          Text('${_formatBytes(p.usedBytes)} / ${_formatBytes(p.quotaBytes)}', style: TextStyle(fontSize: 12, color: IOSTheme.textPrimary, fontWeight: FontWeight.w600)),
                        ],
                      ),
                      const SizedBox(height: 6),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(999),
                        child: Container(
                          height: 7,
                          color: IOSTheme.bgBase,
                          child: FractionallySizedBox(
                            alignment: Alignment.centerLeft,
                            widthFactor: ratio,
                            child: Container(
                              decoration: const BoxDecoration(
                                gradient: LinearGradient(colors: [IOSTheme.accentBlue, IOSTheme.accentPurple]),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  void _showFilterSheet() {
    showCupertinoModalPopup(
      context: context,
      builder: (sheetCtx) => CupertinoActionSheet(
        title: Text(IOSTheme.tr('筛选', 'Filter')),
        actions: [
          for (final item in [
            ('all', IOSTheme.tr('全部', 'All')),
            ('photo', IOSTheme.tr('照片', 'Photos')),
            ('video', IOSTheme.tr('视频', 'Videos')),
            ('no_shot', IOSTheme.tr('隐藏截图', 'No Screenshots')),
          ])
            CupertinoActionSheetAction(
              onPressed: () {
                Navigator.of(sheetCtx).pop();
                setState(() => _filter = item.$1);
              },
              child: Text(
                '${_filter == item.$1 ? '✓ ' : ''}${item.$2}',
                style: TextStyle(fontWeight: _filter == item.$1 ? FontWeight.w700 : FontWeight.w400),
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

  Future<void> _deleteAssets(List<int> ids) async {
    if (ids.isEmpty) return;
    final confirmed = await showCupertinoDialog<bool>(
      context: context,
      builder: (dlgCtx) => CupertinoAlertDialog(
        title: Text(IOSTheme.tr('删除', 'Delete')),
        content: Text(IOSTheme.tr('删除 ${ids.length} 项？', 'Delete ${ids.length} item(s)?')),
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
      if (mounted) setState(() => _error = e);
    }
  }

  Future<void> _downloadSection(_TimelineSection sec) async {
    if (sec.assets.isEmpty) return;
    final confirmed = await showCupertinoDialog<bool>(
      context: context,
      builder: (dlgCtx) => CupertinoAlertDialog(
        title: Text(IOSTheme.tr('下载 ${sec.label}', 'Download ${sec.label}')),
        content: Text(IOSTheme.tr('共 ${sec.assets.length} 项', '${sec.assets.length} item(s)')),
        actions: [
          CupertinoDialogAction(
            child: Text(IOSTheme.tr('取消', 'Cancel')),
            onPressed: () => Navigator.of(dlgCtx).pop(false),
          ),
          CupertinoDialogAction(
            isDefaultAction: true,
            child: Text(IOSTheme.tr('下载', 'Download')),
            onPressed: () => Navigator.of(dlgCtx).pop(true),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    for (final a in sec.assets) {
      await TransferManager.instance.enqueueDownload(api: widget.api, asset: a);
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

  void _toggleSelectAll() {
    final all = _filteredAssets;
    final allSelected = all.isNotEmpty && all.every((a) => _selectedIds.contains(a.id));
    setState(() {
      if (allSelected) {
        _selectedIds.clear();
      } else {
        _selectedIds.addAll(all.map((e) => e.id));
      }
    });
  }

  void _toggleSectionSelection(_TimelineSection sec) {
    final secIds = sec.assets.map((e) => e.id).toList();
    final allInSec = secIds.isNotEmpty && secIds.every(_selectedIds.contains);
    setState(() {
      if (allInSec) {
        _selectedIds.removeAll(secIds);
      } else {
        _selectedIds.addAll(secIds);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.of(context).size.width;
    final sections = _buildSections(width);
    final totalCount = _filteredAssets.length;
    final initialChar = (_profile?.username ?? 'M').isNotEmpty ? (_profile?.username ?? 'M')[0].toUpperCase() : 'M';

    return CupertinoPageScaffold(
      backgroundColor: IOSTheme.bgBase,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: IOSTheme.barBackground,
        border: Border(bottom: BorderSide(color: IOSTheme.border, width: 0.5)),
        leading: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              IOSTheme.tr('图片', 'Photos'),
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, letterSpacing: -0.3, color: IOSTheme.textPrimary),
            ),
            const SizedBox(width: 6),
            Text('$totalCount', style: TextStyle(fontSize: 12, color: IOSTheme.textFaint, fontWeight: FontWeight.w500)),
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
                _selectMode ? IOSTheme.tr('完成', 'Done') : IOSTheme.tr('选择', 'Select'),
                style: const TextStyle(fontSize: 14, color: IOSTheme.accentBlue, fontWeight: FontWeight.w600),
              ),
            ),
            CupertinoButton(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              minSize: 28,
              onPressed: () async {
                final uploaded = await Navigator.of(context, rootNavigator: true).push<int>(
                  CupertinoPageRoute(
                    builder: (_) => LocalPickerScreen(api: widget.api, userId: widget.userId),
                  ),
                );
                if (uploaded != null && uploaded > 0) _sync();
              },
              child: const Icon(CupertinoIcons.plus_circle_fill, size: 22),
            ),
            const SizedBox(width: 4),
            ValueListenableBuilder<UserProfile?>(
              valueListenable: MeshImageApiClient.sharedProfile,
              builder: (_, shared, __) {
                final p = shared ?? _profile;
                final uname = (p != null && p.username.isNotEmpty) ? p.username : '';
                final char = uname.isNotEmpty ? uname.substring(0, 1).toUpperCase() : initialChar;
                return GestureDetector(
                  onTap: _showAccountPopover,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: const LinearGradient(colors: [IOSTheme.accentBlue, IOSTheme.accentPurple]),
                          border: Border.all(color: IOSTheme.borderStrong, width: 1.2),
                        ),
                        child: (p != null && p.avatarUrl.isNotEmpty)
                            ? ClipOval(
                                child: Image.network(
                                  p.avatarUrl,
                                  width: 28,
                                  height: 28,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) => Center(
                                    child: Text(char, style: const TextStyle(color: CupertinoColors.white, fontSize: 12, fontWeight: FontWeight.w700)),
                                  ),
                                ),
                              )
                            : Center(
                                child: Text(char, style: const TextStyle(color: CupertinoColors.white, fontSize: 12, fontWeight: FontWeight.w700)),
                              ),
                      ),
                      ListenableBuilder(
                        listenable: TransferManager.instance,
                        builder: (_, __) {
                          if (TransferManager.instance.activeCount <= 0) return const SizedBox.shrink();
                          return Positioned(
                            right: -2,
                            top: -2,
                            child: Container(
                              width: 9,
                              height: 9,
                              decoration: const BoxDecoration(shape: BoxShape.circle, color: IOSTheme.okGreen),
                            ),
                          );
                        },
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
        ),
      ),
      child: SafeArea(
        child: Column(
          children: [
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
                          if (_error != null && sections.isNotEmpty)
                            SliverToBoxAdapter(
                              child: SyncErrorBanner(
                                error: _error!,
                                onRetry: _sync,
                                onRelogin: widget.api.onUnauthorized,
                              ),
                            ),
                          if (sections.isEmpty && !_loading && _error != null)
                            SliverFillRemaining(
                              hasScrollBody: false,
                              child: SyncErrorStateCard(
                                error: _error!,
                                onRetry: _sync,
                                onRelogin: widget.api.onUnauthorized,
                              ),
                            )
                          else if (sections.isEmpty && !_loading)
                            SliverFillRemaining(
                              hasScrollBody: false,
                              child: Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(24),
                                  child: IOSTheme.card(
                                    padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 30),
                                    color: IOSTheme.bgPanel,
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        IOSTheme.brandMark(size: 52, radius: 15),
                                        const SizedBox(height: 14),
                                        Text(
                                          IOSTheme.tr('暂无媒体', 'No Media'),
                                          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
                                        ),
                                        const SizedBox(height: 6),
                                        Text(
                                          IOSTheme.tr('上传照片或视频后显示', 'Tap below to upload'),
                                          style: TextStyle(fontSize: 12, color: IOSTheme.textDim),
                                        ),
                                        const SizedBox(height: 16),
                                        IOSTheme.primaryGradientButton(
                                          label: IOSTheme.tr('上传', 'Upload'),
                                          icon: CupertinoIcons.plus,
                                          onPressed: () async {
                                            final uploaded = await Navigator.of(context, rootNavigator: true).push<int>(
                                              CupertinoPageRoute(
                                                builder: (_) => LocalPickerScreen(api: widget.api, userId: widget.userId),
                                              ),
                                            );
                                            if (uploaded != null && uploaded > 0) _sync();
                                          },
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            )
                          else if (_scale == 'year')
                            SliverPadding(
                              padding: const EdgeInsets.fromLTRB(14, 10, 22, 84),
                              sliver: SliverList(
                                delegate: SliverChildBuilderDelegate(
                                  (context, index) {
                                    final sec = sections[index];
                                    final cover = sec.assets.first;
                                    return Padding(
                                      padding: const EdgeInsets.only(bottom: 14),
                                      child: GestureDetector(
                                        onTap: () => _jumpToYear(sec.key, width),
                                        child: ClipRRect(
                                          borderRadius: BorderRadius.circular(20),
                                          child: SizedBox(
                                            height: 220,
                                            child: Stack(
                                              fit: StackFit.expand,
                                              children: [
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
                                                  errorBuilder: (_) => Container(color: IOSTheme.bgElev),
                                                ),
                                                Container(
                                                  decoration: BoxDecoration(
                                                    gradient: LinearGradient(
                                                      begin: Alignment.topCenter,
                                                      end: Alignment.bottomCenter,
                                                      colors: [
                                                        CupertinoColors.black.withOpacity(0.15),
                                                        CupertinoColors.black.withOpacity(0.75),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                                Positioned(
                                                  left: 18,
                                                  bottom: 16,
                                                  right: 18,
                                                  child: Row(
                                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                                    crossAxisAlignment: CrossAxisAlignment.end,
                                                    children: [
                                                      Column(
                                                        crossAxisAlignment: CrossAxisAlignment.start,
                                                        children: [
                                                          Text(
                                                            sec.label,
                                                            style: const TextStyle(color: CupertinoColors.white, fontSize: 28, fontWeight: FontWeight.w800),
                                                          ),
                                                          Text(
                                                            '${sec.assets.length} ${IOSTheme.tr('项', 'items')}',
                                                            style: TextStyle(color: CupertinoColors.white.withOpacity(0.82), fontSize: 13),
                                                          ),
                                                        ],
                                                      ),
                                                      const Icon(CupertinoIcons.chevron_right_circle_fill, color: CupertinoColors.white, size: 26),
                                                    ],
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                  childCount: sections.length,
                                ),
                              ),
                            )
                          else
                            for (final sec in sections) ...[
                              SliverToBoxAdapter(
                                child: GestureDetector(
                                  behavior: HitTestBehavior.opaque,
                                  onTap: _selectMode ? () => _toggleSectionSelection(sec) : null,
                                  child: Container(
                                    height: _headerHeight,
                                    padding: const EdgeInsets.fromLTRB(12, 10, 22, 4),
                                    alignment: Alignment.centerLeft,
                                    child: Row(
                                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                      children: [
                                        Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            if (_selectMode) ...[
                                              Builder(builder: (_) {
                                                final allInSec = sec.assets.isNotEmpty &&
                                                    sec.assets.every((a) => _selectedIds.contains(a.id));
                                                return Container(
                                                  width: 20,
                                                  height: 20,
                                                  margin: const EdgeInsets.only(right: 8),
                                                  decoration: BoxDecoration(
                                                    shape: BoxShape.circle,
                                                    color: allInSec ? IOSTheme.accentBlue : CupertinoColors.transparent,
                                                    border: Border.all(
                                                      color: allInSec ? IOSTheme.accentBlue : IOSTheme.borderStrong,
                                                      width: 1.5,
                                                    ),
                                                  ),
                                                  child: allInSec
                                                      ? const Icon(CupertinoIcons.check_mark, size: 12, color: CupertinoColors.white)
                                                      : null,
                                                );
                                              }),
                                            ],
                                            Text(
                                              sec.label,
                                              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
                                            ),
                                          ],
                                        ),
                                        Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            if ((_scale == 'year' || _scale == 'month') && !_selectMode)
                                              CupertinoButton(
                                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                                minSize: 22,
                                                onPressed: () => _downloadSection(sec),
                                                child: Row(
                                                  mainAxisSize: MainAxisSize.min,
                                                  children: [
                                                    const Icon(CupertinoIcons.arrow_down_to_line, size: 13, color: IOSTheme.accentBlue),
                                                    const SizedBox(width: 3),
                                                    Text(
                                                      IOSTheme.tr('下载', 'Save'),
                                                      style: const TextStyle(fontSize: 12, color: IOSTheme.accentBlue, fontWeight: FontWeight.w600),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            Text(
                                              _selectMode
                                                  ? '${sec.assets.where((a) => _selectedIds.contains(a.id)).length}/${sec.assets.length}'
                                                  : '${sec.assets.length}',
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: _selectMode ? IOSTheme.accentBlue : IOSTheme.textFaint,
                                                fontWeight: _selectMode ? FontWeight.w600 : FontWeight.w400,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              SliverGrid(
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
                                        final filtered = _filteredAssets;
                                        final initIdx = filtered.indexWhere((x) => x.id == asset.id);
                                        final changed = await Navigator.of(context, rootNavigator: true).push<bool>(
                                          CupertinoPageRoute(
                                            builder: (_) => AssetViewerScreen(
                                              api: widget.api,
                                              userId: widget.userId,
                                              asset: asset,
                                              assets: filtered,
                                              initialIndex: initIdx >= 0 ? initIdx : 0,
                                            ),
                                          ),
                                        );
                                        if (changed == true) _sync();
                                      },
                                      child: Stack(
                                        fit: StackFit.expand,
                                        children: [
                                          Container(
                                            color: IOSTheme.bgElev,
                                            child: Hero(
                                              tag: 'asset-${asset.id}',
                                              child: CachedMediaImage(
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
                                                errorBuilder: (_) => Icon(
                                                  asset.mediaType.toLowerCase() == 'video'
                                                      ? CupertinoIcons.play_circle_fill
                                                      : CupertinoIcons.photo,
                                                  color: IOSTheme.textFaint,
                                                  size: _scale == 'month' ? 16 : 24,
                                                ),
                                              ),
                                            ),
                                          ),
                                          if (_scale == 'day' && asset.mediaType.toLowerCase() == 'video')
                                            Positioned(
                                              left: 4,
                                              bottom: 4,
                                              child: IOSTheme.frostedPill(
                                                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                                                child: const Icon(CupertinoIcons.play_fill, color: CupertinoColors.white, size: 10),
                                              ),
                                            )
                                          else if (_scale == 'day' && asset.isLivePhoto)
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
                                  childCount: sec.assets.length,
                                ),
                                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: _crossAxisCount,
                                  mainAxisSpacing: _gridSpacing,
                                  crossAxisSpacing: _gridSpacing,
                                ),
                              ),
                            ],
                          const SliverPadding(padding: EdgeInsets.only(bottom: 84)),
                        ],
                      ),

                      // Sticky date header pill when scrolling
                      if (_scrolled && _stickyLabel.isNotEmpty && _scale != 'year')
                        Positioned(
                          top: 8,
                          left: 12,
                          child: IOSTheme.frostedPill(
                            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                            child: Text(
                              _stickyLabel,
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
                            ),
                          ),
                        ),

                      // iOS 18 Floating Bottom Pill Bar (Years | Months | Days + Filter)
                      if (!_selectMode && sections.isNotEmpty)
                        Positioned(
                          bottom: 14,
                          left: 0,
                          right: 0,
                          child: Center(
                            child: IOSTheme.frostedPill(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  for (final item in [
                                    ('year', IOSTheme.tr('年', 'Years')),
                                    ('month', IOSTheme.tr('月', 'Months')),
                                    ('day', IOSTheme.tr('日', 'Days')),
                                  ])
                                    GestureDetector(
                                      onTap: () => setState(() => _scale = item.$1),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                                        decoration: BoxDecoration(
                                          color: _scale == item.$1 ? IOSTheme.accentBlue : CupertinoColors.transparent,
                                          borderRadius: BorderRadius.circular(16),
                                        ),
                                        child: Text(
                                          item.$2,
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: _scale == item.$1 ? FontWeight.w700 : FontWeight.w500,
                                            color: _scale == item.$1 ? CupertinoColors.white : IOSTheme.textPrimary,
                                          ),
                                        ),
                                      ),
                                    ),
                                  Container(width: 1, height: 14, margin: const EdgeInsets.symmetric(horizontal: 4), color: IOSTheme.borderStrong),
                                  GestureDetector(
                                    onTap: _showFilterSheet,
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                                      child: Icon(
                                        CupertinoIcons.line_horizontal_3_decrease,
                                        size: 16,
                                        color: _filter == 'all' ? IOSTheme.textPrimary : IOSTheme.accentBlue,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),

                      // Right-edge silky-smooth draggable timeline scrubber
                      if (sections.isNotEmpty && railHeight > 100)
                        Positioned(
                          top: 4,
                          bottom: 64,
                          right: 2,
                          width: 22,
                          child: LayoutBuilder(
                            builder: (_, railBox) {
                              final usable = (railBox.maxHeight - 38).clamp(1.0, double.infinity);
                              double dyToFrac(double dy) => ((dy - 19) / usable).clamp(0.0, 1.0);
                              return GestureDetector(
                                behavior: HitTestBehavior.translucent,
                                onVerticalDragStart: (d) {
                                  setState(() => _scrubbing = true);
                                  _bubbleHideTimer?.cancel();
                                  _scrubToFraction(dyToFrac(d.localPosition.dy), sections);
                                },
                                onVerticalDragUpdate: (d) {
                                  _scrubToFraction(dyToFrac(d.localPosition.dy), sections);
                                },
                                onVerticalDragEnd: (_) {
                                  setState(() => _scrubbing = false);
                                  _scheduleBubbleHide();
                                },
                                child: Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    Center(
                                      child: Container(
                                        width: 3.5,
                                        height: double.infinity,
                                        margin: const EdgeInsets.symmetric(vertical: 8),
                                        decoration: BoxDecoration(
                                          color: IOSTheme.borderStrong.withOpacity(_scrubbing ? 0.85 : 0.4),
                                          borderRadius: BorderRadius.circular(4),
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      top: 4 + _scrubFraction * usable,
                                      right: 3,
                                      child: Container(
                                        width: _scrubbing ? 10 : 7,
                                        height: 30,
                                        decoration: BoxDecoration(
                                          gradient: const LinearGradient(colors: [IOSTheme.accentBlue, IOSTheme.accentPurple]),
                                          borderRadius: BorderRadius.circular(999),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        ),

                      if (_showTimeBubble && _activeTimeLabel.isNotEmpty)
                        Positioned(
                          top: 8 + _scrubFraction * (railHeight - 106).clamp(1.0, double.infinity),
                          right: 30,
                          child: IgnorePointer(
                            child: IOSTheme.frostedPill(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                              child: Text(
                                _activeTimeLabel,
                                style: TextStyle(color: IOSTheme.textPrimary, fontSize: 12, fontWeight: FontWeight.w700),
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),

            // Multi-select batch action bar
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
                            (_filteredAssets.isNotEmpty &&
                                    _filteredAssets.every((a) => _selectedIds.contains(a.id)))
                                ? IOSTheme.tr('取消全选', 'Deselect All')
                                : IOSTheme.tr('全选', 'Select All'),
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
                                      _assets.removeWhere((x) => _selectedIds.contains(x.id));
                                      _selectedIds.clear();
                                      _selectMode = false;
                                    });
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
                                  final targets = _filteredAssets.where((a) => _selectedIds.contains(a.id)).toList();
                                  for (final a in targets) {
                                    await TransferManager.instance.enqueueDownload(api: widget.api, asset: a);
                                  }
                                  if (!mounted) return;
                                  setState(() {
                                    _selectMode = false;
                                    _selectedIds.clear();
                                  });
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
}
