import 'dart:typed_data';
import 'package:flutter/cupertino.dart';
import 'package:photo_manager/photo_manager.dart';
import '../services/api_client.dart';
import '../services/media_metadata.dart';

class LocalPickerScreen extends StatefulWidget {
  final MeshImageApiClient api;
  final int userId;

  const LocalPickerScreen({super.key, required this.api, required this.userId});

  @override
  State<LocalPickerScreen> createState() => _LocalPickerScreenState();
}

class _LocalPickerScreenState extends State<LocalPickerScreen> {
  List<AssetEntity> _items = [];
  final Set<String> _selectedIds = {};
  final Map<String, Uint8List?> _thumbCache = {};
  bool _loading = true;
  bool _uploading = false;
  String? _status;

  @override
  void initState() {
    super.initState();
    _loadLocalAssets();
  }

  Future<void> _loadLocalAssets() async {
    setState(() {
      _loading = true;
      _status = null;
    });
    try {
      final perm = await PhotoManager.requestPermissionExtend();
      if (!perm.isAuth) {
        setState(() => _status = '未获得系统相册权限，请在系统设置中授权');
        return;
      }
      final paths = await PhotoManager.getAssetPathList(onlyAll: true);
      if (paths.isEmpty) {
        setState(() => _items = []);
        return;
      }
      final assets = await paths.first.getAssetListPaged(page: 0, size: 120);
      setState(() => _items = assets);
    } catch (e) {
      setState(() => _status = '读取本地相册失败: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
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
      _status = '准备上传 ${chosen.length} 个文件...';
    });
    try {
      int done = 0;
      for (final item in chosen) {
        final bytes = await item.originBytes;
        if (bytes == null) continue;
        done++;
        setState(() => _status = '正在上传 $done / ${chosen.length}: ${item.title ?? item.id}');
        final createdAt = await resolveAssetCreationTime(item, bytes);
        final fname = item.title ?? 'photo_${item.id}.jpg';
        final isScreenshot = fname.toLowerCase().contains('screenshot') ||
            (item.relativePath?.toLowerCase().contains('screenshot') ?? false);
        await widget.api.uploadBytesAndCommit(
          userId: widget.userId,
          filename: fname,
          bytes: bytes,
          mediaType: item.type == AssetType.video ? 'video' : 'photo',
          isScreenshot: isScreenshot,
          capturedAt: createdAt,
          width: item.width,
          height: item.height,
          durationMs: item.type == AssetType.video ? item.duration * 1000 : 0,
        );
      }
      if (mounted) {
        Navigator.of(context).pop(done);
      }
    } catch (e) {
      setState(() => _status = '上传失败: $e');
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      navigationBar: CupertinoNavigationBar(
        middle: Text('选择照片 (${_selectedIds.length})'),
        trailing: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: (_uploading || _selectedIds.isEmpty) ? null : _uploadSelected,
          child: _uploading
              ? const CupertinoActivityIndicator()
              : Text('上传(${_selectedIds.length})', style: const TextStyle(fontWeight: FontWeight.w600)),
        ),
      ),
      child: SafeArea(
        child: Column(
          children: [
            if (_status != null)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                color: CupertinoColors.systemGrey6,
                child: Text(_status!, style: const TextStyle(fontSize: 12, color: CupertinoColors.secondaryLabel)),
              ),
            Expanded(
              child: _loading
                  ? const Center(child: CupertinoActivityIndicator())
                  : _items.isEmpty
                      ? const Center(child: Text('本机相册暂无照片或视频'))
                      : GridView.builder(
                          padding: const EdgeInsets.all(2),
                          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: 3,
                            mainAxisSpacing: 2,
                            crossAxisSpacing: 2,
                          ),
                          itemCount: _items.length,
                          itemBuilder: (context, index) {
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
                                      return Container(color: CupertinoColors.systemGrey5);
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
                                        color: selected ? CupertinoColors.activeBlue : CupertinoColors.black.withOpacity(0.35),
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
