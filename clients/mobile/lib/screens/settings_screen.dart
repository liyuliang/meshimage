import 'package:flutter/cupertino.dart';
import '../services/api_client.dart';
import '../services/hot_update.dart';
import '../services/media_cache.dart';
import '../theme/ios_theme.dart';

class SettingsScreen extends StatefulWidget {
  final MeshImageApiClient api;
  final VoidCallback? onChangeServer;

  const SettingsScreen({
    super.key,
    required this.api,
    this.onChangeServer,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _checking = false;
  bool _downloadingApk = false;
  bool _clearingCache = false;
  int _downloadPct = 0;
  String _updateInfo = '';
  String _cacheInfo = '';

  @override
  void initState() {
    super.initState();
    _updateInfo = '${IOSTheme.tr('当前版本', 'Version')}: $kAppVersion';
    _cacheInfo = IOSTheme.tr('计算中...', 'Calculating...');
    MediaCacheService.instance.revision.addListener(_refreshCacheStats);
    _refreshCacheStats();
    _checkUpdate(silent: true);
  }

  @override
  void dispose() {
    MediaCacheService.instance.revision.removeListener(_refreshCacheStats);
    super.dispose();
  }

  Future<void> _refreshCacheStats() async {
    final s = await MediaCacheService.instance.stats();
    if (!mounted) return;
    setState(() {
      _cacheInfo = '${MediaCacheService.formatBytes(s.totalBytes)} (${s.fileCount} ${IOSTheme.tr('个文件', 'files')})';
    });
  }

  Future<void> _clearCache() async {
    if (_clearingCache) return;
    setState(() => _clearingCache = true);
    try {
      final freed = await MediaCacheService.instance.clearCache();
      final s = await MediaCacheService.instance.stats();
      if (!mounted) return;
      setState(() {
        _cacheInfo = '${IOSTheme.tr('已清理', 'Cleared')} ${MediaCacheService.formatBytes(freed)} · ${MediaCacheService.formatBytes(s.totalBytes)} (${s.fileCount} ${IOSTheme.tr('个文件', 'files')})';
      });
    } finally {
      if (mounted) setState(() => _clearingCache = false);
    }
  }

  Future<void> _checkUpdate({bool silent = false}) async {
    if (_checking || _downloadingApk) return;
    if (!silent) {
      setState(() {
        _checking = true;
        _updateInfo = IOSTheme.tr('正在检查更新...', 'Checking for updates...');
      });
    }
    try {
      final svc = HotUpdateService(baseUrl: widget.api.baseUrl);
      final res = await svc.checkAndApply();
      if (!mounted) return;
      setState(() {
        _updateInfo = res.hasApkUpdate
            ? '${IOSTheme.tr('发现新版本', 'Update available')} ${res.latestVersion}（${IOSTheme.tr('热配置', 'Config')} v${res.hotConfig.configVersion}）'
            : '${IOSTheme.tr('已是最新版', 'Up to date')} ${res.currentVersion}（${IOSTheme.tr('热配置', 'Config')} v${res.hotConfig.configVersion}）';
      });
      if (!silent && res.hasApkUpdate) {
        await _startSilentDownload(res.downloadUrl);
      }
    } catch (e) {
      if (!silent && mounted) {
        setState(() => _updateInfo = '${IOSTheme.tr('检查更新失败', 'Check failed')}: $e');
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _startSilentDownload(String url) async {
    if (_downloadingApk) return;
    setState(() {
      _downloadingApk = true;
      _downloadPct = 0;
      _updateInfo = IOSTheme.tr('发现新版本，正在后台静默下载 0%...', 'Downloading update 0%...');
    });
    try {
      await HotUpdateService.downloadAndInstallApk(
        url,
        onProgress: (pct) {
          if (mounted) {
            setState(() {
              _downloadPct = pct;
              _updateInfo = IOSTheme.tr('正在后台静默下载 $pct%...', 'Downloading update $pct%...');
            });
          }
        },
      );
      if (mounted) {
        setState(() => _updateInfo = IOSTheme.tr('下载完成，已拉起系统安装器', 'Downloaded, installer opened'));
      }
    } catch (e) {
      if (mounted) {
        setState(() => _updateInfo = '${IOSTheme.tr('静默更新失败', 'Update failed')}: $e');
      }
    } finally {
      if (mounted) setState(() => _downloadingApk = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return CupertinoPageScaffold(
      backgroundColor: IOSTheme.bgBase,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: IOSTheme.barBackground,
        border: Border(bottom: BorderSide(color: IOSTheme.border, width: 0.8)),
        middle: Text(IOSTheme.tr('设置', 'Settings'), style: TextStyle(color: IOSTheme.textPrimary)),
      ),
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            CupertinoListSection.insetGrouped(
              backgroundColor: IOSTheme.bgBase,
              header: Text(IOSTheme.tr('外观与语言', 'Appearance & Language'), style: TextStyle(color: IOSTheme.textDim)),
              children: [
                CupertinoListTile(
                  backgroundColor: IOSTheme.bgPanel,
                  leading: Icon(
                    IOSTheme.isDark ? CupertinoIcons.moon_fill : CupertinoIcons.sun_max_fill,
                    color: IOSTheme.accentBlue,
                  ),
                  title: Text(IOSTheme.tr('主题模式', 'Theme'), style: TextStyle(color: IOSTheme.textPrimary)),
                  additionalInfo: Text(
                    IOSTheme.isDark ? IOSTheme.tr('黑夜', 'Dark') : IOSTheme.tr('白天', 'Light'),
                    style: TextStyle(color: IOSTheme.textDim),
                  ),
                  trailing: CupertinoSwitch(
                    value: IOSTheme.isDark,
                    activeColor: IOSTheme.accentBlue,
                    onChanged: (_) => IOSTheme.toggleDarkMode(),
                  ),
                ),
                CupertinoListTile(
                  backgroundColor: IOSTheme.bgPanel,
                  leading: const Icon(CupertinoIcons.globe, color: IOSTheme.accentBlue),
                  title: Text(IOSTheme.tr('语言 / Language', 'Language / 语言'), style: TextStyle(color: IOSTheme.textPrimary)),
                  additionalInfo: Text(
                    IOSTheme.isEn ? 'English' : '简体中文',
                    style: TextStyle(color: IOSTheme.textDim),
                  ),
                  trailing: const CupertinoListTileChevron(),
                  onTap: IOSTheme.toggleLanguage,
                ),
              ],
            ),
            CupertinoListSection.insetGrouped(
              backgroundColor: IOSTheme.bgBase,
              header: Text(IOSTheme.tr('服务器连接', 'Server Connection'), style: TextStyle(color: IOSTheme.textDim)),
              children: [
                CupertinoListTile(
                  backgroundColor: IOSTheme.bgPanel,
                  leading: const Icon(CupertinoIcons.cloud, color: IOSTheme.accentBlue),
                  title: Text(IOSTheme.tr('当前控制面地址', 'Control Plane URL'), style: TextStyle(color: IOSTheme.textPrimary)),
                  subtitle: Text(widget.api.baseUrl, style: TextStyle(color: IOSTheme.textDim, fontSize: 12)),
                  trailing: const CupertinoListTileChevron(),
                  onTap: widget.onChangeServer,
                ),
                CupertinoListTile(
                  backgroundColor: IOSTheme.bgPanel,
                  leading: const Icon(CupertinoIcons.square_arrow_left, color: IOSTheme.dangerRed),
                  title: Text(
                    IOSTheme.tr('退出登录 / 切换服务器', 'Sign Out / Switch Server'),
                    style: const TextStyle(color: IOSTheme.dangerRed),
                  ),
                  onTap: widget.onChangeServer,
                ),
              ],
            ),
            CupertinoListSection.insetGrouped(
              backgroundColor: IOSTheme.bgBase,
              header: Text(IOSTheme.tr('图片缓存', 'Image Cache'), style: TextStyle(color: IOSTheme.textDim)),
              children: [
                CupertinoListTile(
                  backgroundColor: IOSTheme.bgPanel,
                  leading: const Icon(CupertinoIcons.tray_full, color: IOSTheme.accentBlue),
                  title: Text(IOSTheme.tr('已缓存图片与缩略图', 'Cached Photos & Thumbnails'), style: TextStyle(color: IOSTheme.textPrimary)),
                  subtitle: Text(_cacheInfo, style: TextStyle(color: IOSTheme.textDim, fontSize: 12)),
                  trailing: CupertinoButton(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    minSize: 28,
                    color: IOSTheme.dangerRed.withOpacity(0.14),
                    borderRadius: BorderRadius.circular(8),
                    onPressed: _clearingCache ? null : _clearCache,
                    child: _clearingCache
                        ? const CupertinoActivityIndicator(radius: 8)
                        : Text(
                            IOSTheme.tr('清除缓存', 'Clear Cache'),
                            style: const TextStyle(color: IOSTheme.dangerRed, fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                  ),
                ),
              ],
            ),
            CupertinoListSection.insetGrouped(
              backgroundColor: IOSTheme.bgBase,
              header: Text(IOSTheme.tr('应用更新', 'App Update'), style: TextStyle(color: IOSTheme.textDim)),
              children: [
                CupertinoListTile(
                  backgroundColor: IOSTheme.bgPanel,
                  leading: const Icon(CupertinoIcons.arrow_down_circle, color: IOSTheme.accentBlue),
                  title: Text(IOSTheme.tr('检查更新', 'Check Update'), style: TextStyle(color: IOSTheme.textPrimary)),
                  subtitle: Text(_updateInfo, style: TextStyle(color: IOSTheme.textDim, fontSize: 12)),
                  trailing: (_checking || _downloadingApk)
                      ? const CupertinoActivityIndicator()
                      : const CupertinoListTileChevron(),
                  onTap: (_checking || _downloadingApk) ? null : () => _checkUpdate(silent: false),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
