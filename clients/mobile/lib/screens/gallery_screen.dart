import 'package:flutter/cupertino.dart';
import '../services/api_client.dart';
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
            largeTitle: const Text('图库'),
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
                padding: const EdgeInsets.all(16),
                child: Text('同步失败: $_error', style: const TextStyle(color: CupertinoColors.systemRed)),
              ),
            ),
          if (_assets.isEmpty && !_loading)
            const SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Text('暂无照片，请下拉刷新或前往“备份”页同步', style: TextStyle(color: CupertinoColors.secondaryLabel)),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.all(2),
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
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          Hero(
                            tag: 'asset-${asset.id}',
                            child: Image.network(
                              widget.api.mediaUrl(asset.id, variant: 'thumb_sm'),
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) => Container(
                                color: CupertinoColors.systemGrey5,
                                child: const Icon(CupertinoIcons.photo, color: CupertinoColors.systemGrey),
                              ),
                            ),
                          ),
                          if (asset.storageTier == 'ARCHIVE')
                            const Positioned(
                              right: 6,
                              bottom: 6,
                              child: Icon(CupertinoIcons.snow, color: CupertinoColors.white, size: 16),
                            ),
                        ],
                      ),
                    );
                  },
                  childCount: _assets.length,
                ),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  mainAxisSpacing: 2,
                  crossAxisSpacing: 2,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
