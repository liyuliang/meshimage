import 'package:flutter/cupertino.dart';
import 'package:photo_manager/photo_manager.dart';
import '../services/api_client.dart';
import 'local_picker_screen.dart';

class BackupScreen extends StatefulWidget {
  final MeshImageApiClient api;
  final int userId;
  final VoidCallback? onChangeServer;

  const BackupScreen({
    super.key,
    required this.api,
    required this.userId,
    this.onChangeServer,
  });

  @override
  State<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends State<BackupScreen> {
  String _status = '就绪';
  bool _running = false;

  Future<void> _runIncrementalBackup() async {
    setState(() {
      _running = true;
      _status = '请求系统相册权限...';
    });
    try {
      final perm = await PhotoManager.requestPermissionExtend();
      if (!perm.isAuth) {
        setState(() => _status = '未获得相册权限');
        return;
      }
      final albums = await PhotoManager.getAssetPathList(onlyAll: true);
      if (albums.isEmpty) {
        setState(() => _status = '相册为空');
        return;
      }
      final recent = await albums.first.getAssetListPaged(page: 0, size: 20);
      int count = 0;
      for (final item in recent) {
        final bytes = await item.originBytes;
        if (bytes == null) continue;
        await widget.api.uploadBytesAndCommit(
          userId: widget.userId,
          filename: item.title ?? 'photo_${item.id}.jpg',
          bytes: bytes,
          mediaType: item.type == AssetType.video ? 'VIDEO' : 'IMAGE',
        );
        count++;
      }
      setState(() => _status = '增量备份完成：共处理 $count 个媒体（自动秒传去重）');
    } catch (e) {
      setState(() => _status = '备份异常: $e');
    } finally {
      setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      navigationBar: const CupertinoNavigationBar(middle: Text('备份与存储')),
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            CupertinoListSection.insetGrouped(
              header: const Text('手机端原生增量同步（PhotoKit / MediaStore）'),
              children: [
                CupertinoListTile(
                  title: const Text('手动选择照片 / 视频上传'),
                  subtitle: const Text('浏览手机相册并多选指定照片上传'),
                  trailing: const CupertinoListTileChevron(),
                  onTap: () {
                    Navigator.of(context).push(
                      CupertinoPageRoute(
                        builder: (_) => LocalPickerScreen(api: widget.api, userId: widget.userId),
                      ),
                    );
                  },
                ),
                CupertinoListTile(
                  title: const Text('立即增量备份相册'),
                  subtitle: Text(_status),
                  trailing: _running
                      ? const CupertinoActivityIndicator()
                      : const Icon(CupertinoIcons.cloud_upload, color: CupertinoColors.activeBlue),
                  onTap: _running ? null : _runIncrementalBackup,
                ),
              ],
            ),
            CupertinoListSection.insetGrouped(
              header: const Text('服务器连接'),
              children: [
                CupertinoListTile(
                  title: const Text('当前控制面地址'),
                  subtitle: Text(widget.api.baseUrl),
                  trailing: const CupertinoListTileChevron(),
                  onTap: widget.onChangeServer,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
