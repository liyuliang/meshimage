import 'package:flutter/cupertino.dart';
import 'package:photo_manager/photo_manager.dart';
import '../services/api_client.dart';
import '../services/hot_update.dart';
import '../theme/ios_theme.dart';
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
  bool _downloadingApk = false;
  int _downloadPct = 0;
  String _updateInfo = '当前版本: $kAppVersion';
  UpdateCheckResult? _latestUpdate;

  @override
  void initState() {
    super.initState();
    _checkUpdate(silent: true);
  }

  Future<void> _checkUpdate({bool silent = false}) async {
    try {
      final svc = HotUpdateService(baseUrl: widget.api.baseUrl);
      final res = await svc.checkAndApply();
      if (!mounted) return;
      setState(() {
        _latestUpdate = res;
        _updateInfo = res.hasApkUpdate
            ? '发现新版本 ${res.latestVersion}（热配置 v${res.hotConfig.configVersion} 已同步）'
            : '已是最新版 ${res.currentVersion}（热配置 v${res.hotConfig.configVersion} 已同步）';
      });
      if (!silent && res.hasApkUpdate) {
        _showUpdateDialog(res);
      }
    } catch (e) {
      if (!silent && mounted) {
        setState(() => _updateInfo = '检查更新失败: $e');
      }
    }
  }

  void _showUpdateDialog(UpdateCheckResult res) {
    showCupertinoDialog(
      context: context,
      builder: (dialogCtx) => CupertinoAlertDialog(
        title: Text('发现新版本 ${res.latestVersion}'),
        content: Text('${res.hotConfig.announcement}\n\n构建时间: ${res.buildTime}\n将在后台静默下载最新 APK 并拉起系统安装器。'),
        actions: [
          CupertinoDialogAction(
            child: const Text('暂不更新'),
            onPressed: () => Navigator.of(dialogCtx).pop(),
          ),
          CupertinoDialogAction(
            isDefaultAction: true,
            child: const Text('后台下载并安装'),
            onPressed: () {
              Navigator.of(dialogCtx).pop();
              _startBackgroundUpdate(res.downloadUrl);
            },
          ),
        ],
      ),
    );
  }

  Future<void> _startBackgroundUpdate(String url) async {
    if (_downloadingApk) return;
    setState(() {
      _downloadingApk = true;
      _downloadPct = 0;
      _updateInfo = '正在后台下载安装包 0%...';
    });
    try {
      await HotUpdateService.downloadAndInstallApk(
        url,
        onProgress: (pct) {
          if (mounted) {
            setState(() {
              _downloadPct = pct;
              _updateInfo = '正在后台下载安装包 $pct%...';
            });
          }
        },
      );
      if (mounted) {
        setState(() => _updateInfo = '下载完成，已拉起系统安装器');
      }
    } catch (e) {
      if (mounted) {
        setState(() => _updateInfo = '后台下载失败: $e');
      }
    } finally {
      if (mounted) setState(() => _downloadingApk = false);
    }
  }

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
                CupertinoListTile(
                  title: const Text('退出登录 / 重新认证', style: TextStyle(color: CupertinoColors.systemRed)),
                  onTap: widget.onChangeServer,
                ),
              ],
            ),
            CupertinoListSection.insetGrouped(
              backgroundColor: IOSTheme.bgBase,
              header: Text(IOSTheme.tr('热更新与版本升级 (GitHub Release)', 'Updates (GitHub Release)'), style: TextStyle(color: IOSTheme.textDim)),
              children: [
                CupertinoListTile(
                  backgroundColor: IOSTheme.bgPanel,
                  title: Text(IOSTheme.tr('检查热更新与 APK 新版本', 'Check for Updates'), style: TextStyle(color: IOSTheme.textPrimary)),
                  subtitle: Text(_updateInfo, style: TextStyle(color: IOSTheme.textDim, fontSize: 12)),
                  trailing: const Icon(CupertinoIcons.arrow_down_circle, color: IOSTheme.accentBlue),
                  onTap: () => _checkUpdate(silent: false),
                ),
                CupertinoListTile(
                  backgroundColor: IOSTheme.bgPanel,
                  title: Text(IOSTheme.tr('后台静默下载并安装最新 APK', 'Background Download & Install APK'), style: TextStyle(color: IOSTheme.textPrimary)),
                  subtitle: Text(
                    _downloadingApk ? '${IOSTheme.tr('下载进度', 'Downloading')}: $_downloadPct%' : (_latestUpdate?.downloadUrl ?? 'https://github.com/liyuliang/meshimage/releases/latest'),
                    style: TextStyle(color: IOSTheme.textDim, fontSize: 12),
                  ),
                  trailing: _downloadingApk ? const CupertinoActivityIndicator() : const CupertinoListTileChevron(),
                  onTap: _downloadingApk
                      ? null
                      : () => _startBackgroundUpdate(
                            _latestUpdate?.downloadUrl ?? 'https://github.com/liyuliang/meshimage/releases/latest/download/meshimage-android.apk',
                          ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
