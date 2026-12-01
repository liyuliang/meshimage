import 'package:flutter/cupertino.dart';
import '../services/api_client.dart';
import '../theme/ios_theme.dart';
import '../widgets/cached_media_image.dart';
import 'asset_viewer_screen.dart';
import 'local_picker_screen.dart';

class GalleryScreen extends StatefulWidget {
  final MeshImageApiClient api;
  final int userId;

  const GalleryScreen({super.key, required this.api, required this.userId});

  @override
  State<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends State<GalleryScreen> {
  List<MediaAsset> _assets = [];
  bool _loading = false;
  bool _excludeScreenshots = false;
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
      final list = await widget.api.syncAlbums(
        userId: widget.userId,
        excludeScreenshots: _excludeScreenshots,
      );
      setState(() => _assets = list);
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      child: CustomScrollView(
        slivers: [
          CupertinoSliverNavigationBar(
            largeTitle: Text(IOSTheme.tr('图库', 'Photos')),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                CupertinoButton(
                  padding: EdgeInsets.zero,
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
                  padding: EdgeInsets.zero,
                  onPressed: () {
                    setState(() => _excludeScreenshots = !_excludeScreenshots);
                    _sync();
                  },
                  child: Icon(
                    _excludeScreenshots ? CupertinoIcons.eye_slash_fill : CupertinoIcons.eye,
                    size: 22,
                  ),
                ),
                CupertinoButton(
                  padding: EdgeInsets.zero,
                  onPressed: _loading ? null : _sync,
                  child: const Icon(CupertinoIcons.refresh, size: 22),
                ),
              ],
            ),
          ),
          CupertinoSliverRefreshControl(onRefresh: _sync),
          if (_error != null)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: IOSTheme.dangerRed.withOpacity(0.12),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: IOSTheme.dangerRed.withOpacity(0.4)),
                  ),
                  child: Text('同步失败: $_error', style: const TextStyle(color: IOSTheme.dangerRed, fontSize: 13)),
                ),
              ),
            ),
          if (_assets.isEmpty && !_loading)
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
                        Text(IOSTheme.tr('云端相册暂无备份', 'No Backed-up Photos Yet'), style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: IOSTheme.textPrimary)),
                        const SizedBox(height: 6),
                        Text(IOSTheme.tr('下拉刷新，或点击下方按钮选择本地照片上传', 'Pull to refresh or select local photos to upload'), style: TextStyle(fontSize: 12, color: IOSTheme.textDim)),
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
                          child: Text(IOSTheme.tr('选择照片 / 视频上传', 'Upload Photos / Videos'), style: const TextStyle(color: CupertinoColors.white, fontSize: 13, fontWeight: FontWeight.w600)),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.all(8),
              sliver: SliverGrid(
                delegate: SliverChildBuilderDelegate(
                  (context, index) {
                    final asset = _assets[index];
                    return GestureDetector(
                      onTap: () => Navigator.of(context).push(
                        CupertinoPageRoute(
                          builder: (_) => AssetViewerScreen(
                            api: widget.api,
                            userId: widget.userId,
                            asset: asset,
                          ),
                        ),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Container(
                          decoration: BoxDecoration(
                            color: IOSTheme.bgElev,
                            border: Border.all(color: IOSTheme.border, width: 0.8),
                            borderRadius: BorderRadius.circular(10),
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
                                      size: asset.mediaType.toLowerCase() == 'video' ? 32 : 24,
                                    ),
                                  ),
                                ),
                              ),
                              if (asset.mediaType.toLowerCase() == 'video')
                                Positioned(
                                  left: 6,
                                  bottom: 6,
                                  child: IOSTheme.frostedPill(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                    child: const Text('VIDEO', style: TextStyle(color: CupertinoColors.white, fontSize: 10, fontWeight: FontWeight.w600)),
                                  ),
                                ),
                              if (asset.storageTier == 'ARCHIVE')
                                Positioned(
                                  right: 6,
                                  bottom: 6,
                                  child: IOSTheme.frostedPill(
                                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                                    child: const Icon(CupertinoIcons.snow, color: IOSTheme.archiveAmber, size: 12),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                  childCount: _assets.length,
                ),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  mainAxisSpacing: 6,
                  crossAxisSpacing: 6,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
