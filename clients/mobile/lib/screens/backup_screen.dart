import 'dart:typed_data';
import 'package:flutter/cupertino.dart';
import 'package:photo_manager/photo_manager.dart';
import '../services/api_client.dart';
import '../services/media_metadata.dart';
import '../services/transfer_manager.dart';
import '../theme/ios_theme.dart';
import 'local_picker_screen.dart';

class BackupScreen extends StatefulWidget {
  final MeshImageApiClient api;
  final int userId;

  const BackupScreen({
    super.key,
    required this.api,
    required this.userId,
  });

  @override
  State<BackupScreen> createState() => _BackupScreenState();
}

class _BackupScreenState extends State<BackupScreen> {
  String _status = '';
  bool _running = false;

  @override
  void initState() {
    super.initState();
    _status = IOSTheme.tr('准备就绪 · 支持分片断点续传', 'Ready · Resumable chunked transfer');
  }

  Future<void> _runIncrementalBackup() async {
    setState(() {
      _running = true;
      _status = IOSTheme.tr('正在请求相册与位置元信息权限...', 'Requesting permissions...');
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
        setState(() => _status = IOSTheme.tr('未获得相册权限，请去系统设置授权', 'Photo permission denied'));
        return;
      }

      final paths = await PhotoManager.getAssetPathList(
        type: RequestType.common,
        onlyAll: true,
        filterOption: FilterOptionGroup(
          orders: [const OrderOption(type: OrderOptionType.createDate, asc: false)],
        ),
      );
      if (paths.isEmpty) {
        setState(() => _status = IOSTheme.tr('本机相册为空', 'No local media found'));
        return;
      }

      final allAlbum = paths.first;
      final totalCount = await allAlbum.assetCountAsync;
      if (totalCount == 0) {
        setState(() => _status = IOSTheme.tr('本机相册为空', 'No local media found'));
        return;
      }

      const pageSize = 200;
      var queued = 0;
      for (var page = 0; page * pageSize < totalCount; page++) {
        final batch = await allAlbum.getAssetListPaged(page: page, size: pageSize);
        if (batch.isEmpty) break;
        for (final entity in batch) {
          final origFile = await entity.originFile;
          Uint8List? bytes = await entity.originBytes;
          if (bytes == null && origFile != null) {
            bytes = await origFile.readAsBytes();
          }
          if (bytes == null) continue;
          final filename = entity.title ?? (entity.type == AssetType.video ? 'video_${entity.id}.mp4' : 'asset_${entity.id}.jpg');
          final meta = await resolveAssetMetadata(entity, bytes);
          Uint8List? thumbBytes;
          try {
            thumbBytes = await entity.thumbnailDataWithSize(const ThumbnailSize.square(360), quality: 80);
          } catch (_) {}
          final isScreenshot = meta.albumGroup == 'screenshot' ||
              filename.toLowerCase().contains('screenshot') ||
              (entity.relativePath?.toLowerCase().contains('screenshot') ?? false);
          await TransferManager.instance.enqueueUpload(
            api: widget.api,
            userId: widget.userId,
            filename: filename,
            bytes: bytes,
            mediaType: entity.type == AssetType.video ? 'VIDEO' : 'IMAGE',
            isScreenshot: isScreenshot,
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
            localPath: origFile?.path ?? '',
            thumbBytes: thumbBytes,
          );
          queued++;
          if (mounted) {
            setState(() => _status = '${IOSTheme.tr('已加入传输队列', 'Queued')} $queued / $totalCount');
          }
        }
      }
      if (mounted) {
        setState(() => _status = '${IOSTheme.tr('已提交全部', 'Queued')} $queued ${IOSTheme.tr('项到「传输」队列', 'items to Transfers')}');
      }
    } catch (e) {
      if (mounted) setState(() => _status = '${IOSTheme.tr('备份异常', 'Backup failed')}: $e');
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      backgroundColor: IOSTheme.bgBase,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: IOSTheme.barBackground,
        border: Border(bottom: BorderSide(color: IOSTheme.border, width: 0.6)),
        leading: Text(
          IOSTheme.tr('备份', 'Backup'),
          style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
        ),
      ),
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            IOSTheme.card(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      IOSTheme.brandMark(size: 46, radius: 14),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              IOSTheme.tr('全量与增量备份', 'Cloud Backup'),
                              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: IOSTheme.textPrimary),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              IOSTheme.tr('自动解析原图时间 · 分辨率 · 地点 · 格式', 'Preserves EXIF time, resolution, GPS & format'),
                              style: TextStyle(fontSize: 12, color: IOSTheme.textDim),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                    decoration: BoxDecoration(
                      color: IOSTheme.bgBase,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: IOSTheme.border, width: 0.8),
                    ),
                    child: Text(_status, style: TextStyle(fontSize: 12, color: IOSTheme.textDim)),
                  ),
                  const SizedBox(height: 16),
                  IOSTheme.primaryGradientButton(
                    label: IOSTheme.tr('一键增量备份全部媒体', 'Start Auto Backup'),
                    icon: CupertinoIcons.cloud_upload,
                    busy: _running,
                    onPressed: _runIncrementalBackup,
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            GestureDetector(
              onTap: () {
                Navigator.of(context).push(
                  CupertinoPageRoute(
                    builder: (_) => LocalPickerScreen(api: widget.api, userId: widget.userId),
                  ),
                );
              },
              child: IOSTheme.card(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: IOSTheme.accentBlue.withOpacity(0.14),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: const Icon(CupertinoIcons.photo_fill_on_rectangle_fill, color: IOSTheme.accentBlue, size: 20),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            IOSTheme.tr('从设备相册选择上传', 'Pick Photos & Videos'),
                            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: IOSTheme.textPrimary),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            IOSTheme.tr('按拍摄时间倒序显示，支持放大预览后勾选', 'Newest first · Zoom preview before selecting'),
                            style: TextStyle(fontSize: 12, color: IOSTheme.textFaint),
                          ),
                        ],
                      ),
                    ),
                    const CupertinoListTileChevron(),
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
